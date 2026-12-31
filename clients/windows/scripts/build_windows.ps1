#requires -Version 5.1
<#
.SYNOPSIS
Builds the Go Windows daemon and the .NET 8 / WinUI 3 OneAgent client, then stages and packs an MSIX.

.DESCRIPTION
The daemon is built with CGO_ENABLED=0 and must stay below 18 MiB. The client is published
unpackaged (self-contained Windows App SDK) and copied into an MSIX staging directory together
with oneagent.exe and the brand Assets. MakeAppx from the Windows SDK is used to pack the MSIX;
signtool is optional unless -CertThumbprint is supplied.

.PARAMETER Configuration
Debug or Release (default Release).

.PARAMETER Platform
x64 or ARM64 (default x64).

.PARAMETER CertThumbprint
Optional SHA-1 thumbprint of a code-signing certificate for signtool.

.PARAMETER RequireMakeAppx
Fail if MakeAppx.exe is not found instead of leaving the staged directory for later packaging.
#>
[CmdletBinding()]
param(
    [ValidateSet('Debug', 'Release')]
    [string]$Configuration = 'Release',

    [ValidateSet('x64', 'ARM64')]
    [string]$Platform = 'x64',

    [switch]$SkipDaemon,
    [switch]$SkipApp,
    [switch]$NoMsix,
    [switch]$RequireMakeAppx,
    [string]$CertThumbprint = ''
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$WindowsDir = Split-Path -Parent $ScriptDir
$RepoRoot = (Resolve-Path (Join-Path $WindowsDir '..\..')).Path
$ProjectPath = Join-Path $WindowsDir 'src\OneAgent.Windows\OneAgent.Windows.csproj'
$ManifestPath = Join-Path $WindowsDir 'src\OneAgent.Windows\Package.appxmanifest'
$DistDir = Join-Path $WindowsDir 'dist'
$PublishDir = Join-Path $DistDir "publish\$Platform"
$StageDir = Join-Path $DistDir "msix-stage\$Platform"
$DaemonPath = Join-Path $RepoRoot 'bin\windows\oneagent.exe'
$MsixPath = Join-Path $DistDir "OneAgent.Windows_0.1.0.0_$Platform.msix"
$MaxDaemonBytes = 18 * 1024 * 1024

if ($Platform -eq 'ARM64') {
    $Runtime = 'win-arm64'
    $GoArch = 'arm64'
} else {
    $Runtime = 'win-x64'
    $GoArch = 'amd64'
}

function Find-WindowsSdkTool {
    param([Parameter(Mandatory = $true)][string]$Name)
    $cmd = Get-Command $Name -ErrorAction SilentlyContinue
    if ($cmd) {
        return $cmd.Source
    }
    $kitsRoot = Join-Path ${env:ProgramFiles(x86)} 'Windows Kits\10\bin'
    if (Test-Path $kitsRoot) {
        $archDir = if ($Platform -eq 'ARM64') { 'arm64' } else { 'x64' }
        $found = Get-ChildItem -Path $kitsRoot -Directory -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending |
            ForEach-Object { Join-Path $_.FullName "$archDir\$Name" } |
            Where-Object { Test-Path $_ } |
            Select-Object -First 1
        if ($found) {
            return $found
        }
    }
    return ''
}

New-Item -ItemType Directory -Force -Path $DistDir | Out-Null

# ---- 1. Go daemon (pure Go, CGO_ENABLED=0) ----
if (-not $SkipDaemon) {
    if (-not (Get-Command go -ErrorAction SilentlyContinue)) {
        throw 'Go toolchain not found. Install Go 1.26+ or pass -SkipDaemon with a prebuilt bin\windows\oneagent.exe.'
    }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $DaemonPath) | Out-Null
    $oldCgo = $env:CGO_ENABLED
    $oldGoos = $env:GOOS
    $oldGoarch = $env:GOARCH
    try {
        $env:CGO_ENABLED = '0'
        $env:GOOS = 'windows'
        $env:GOARCH = $GoArch
        Push-Location $RepoRoot
        try {
            & go build -trimpath -ldflags '-s -w -X oneagent/internal/cli.Version=0.1.0-dev' -o $DaemonPath ./cmd/oneagent
            if ($LASTEXITCODE -ne 0) {
                throw "go build failed with exit code $LASTEXITCODE"
            }
        } finally {
            Pop-Location
        }
    } finally {
        if ($null -eq $oldCgo) { Remove-Item Env:CGO_ENABLED -ErrorAction SilentlyContinue } else { $env:CGO_ENABLED = $oldCgo }
        if ($null -eq $oldGoos) { Remove-Item Env:GOOS -ErrorAction SilentlyContinue } else { $env:GOOS = $oldGoos }
        if ($null -eq $oldGoarch) { Remove-Item Env:GOARCH -ErrorAction SilentlyContinue } else { $env:GOARCH = $oldGoarch }
    }
}

if (-not (Test-Path $DaemonPath)) {
    throw "Windows daemon not found at $DaemonPath. Run without -SkipDaemon or build with: make build-windows"
}
$daemonSize = (Get-Item $DaemonPath).Length
if ($daemonSize -ge $MaxDaemonBytes) {
    throw "oneagent.exe is $daemonSize bytes, exceeding the 18 MiB limit ($MaxDaemonBytes bytes)"
}
Write-Host ("Daemon: {0} ({1:N2} MiB)" -f $DaemonPath, ($daemonSize / 1MB))

# ---- 2. WinUI 3 client ----
if (-not $SkipApp) {
    if (-not (Get-Command dotnet -ErrorAction SilentlyContinue)) {
        throw 'dotnet SDK 8 not found. Install .NET 8 SDK and Windows App SDK workload, or pass -SkipApp.'
    }
    & dotnet restore $ProjectPath
    if ($LASTEXITCODE -ne 0) {
        throw "dotnet restore failed with exit code $LASTEXITCODE"
    }
    if (Test-Path $PublishDir) {
        Remove-Item -Recurse -Force $PublishDir
    }
    New-Item -ItemType Directory -Force -Path $PublishDir | Out-Null
    & dotnet publish $ProjectPath `
        -c $Configuration `
        -r $Runtime `
        --self-contained false `
        -p:Platform=$Platform `
        -p:WindowsPackageType=None `
        -p:PublishReadyToRun=false `
        -o $PublishDir
    if ($LASTEXITCODE -ne 0) {
        throw "dotnet publish failed with exit code $LASTEXITCODE"
    }
    Copy-Item -Force $DaemonPath (Join-Path $PublishDir 'oneagent.exe')
    Write-Host "Client published: $PublishDir"
}

if ($NoMsix) {
    Write-Host 'MSIX packing skipped (-NoMsix).'
    exit 0
}

$clientExe = Join-Path $PublishDir 'OneAgent.Windows.exe'
if (-not (Test-Path $clientExe)) {
    throw "Published client executable not found at $clientExe"
}
if (Test-Path $StageDir) {
    Remove-Item -Recurse -Force $StageDir
}
New-Item -ItemType Directory -Force -Path $StageDir | Out-Null
Copy-Item -Recurse -Force (Join-Path $PublishDir '*') $StageDir
Copy-Item -Force $ManifestPath (Join-Path $StageDir 'AppxManifest.xml')
if (-not (Test-Path (Join-Path $StageDir 'oneagent.exe'))) {
    Copy-Item -Force $DaemonPath (Join-Path $StageDir 'oneagent.exe')
}
if (-not (Test-Path (Join-Path $StageDir 'Assets\OneAgent.ico'))) {
    throw 'Assets\OneAgent.ico is missing from the staged MSIX payload.'
}
$clientSize = (Get-Item (Join-Path $StageDir 'OneAgent.Windows.exe')).Length
Write-Host ("Client: {0} ({1:N2} MiB)" -f (Join-Path $StageDir 'OneAgent.Windows.exe'), ($clientSize / 1MB))

# ---- 3. MSIX pack ----
$makeAppx = Find-WindowsSdkTool -Name 'MakeAppx.exe'
if (-not $makeAppx) {
    $message = 'MakeAppx.exe not found. Install the Windows 10/11 SDK or pass -RequireMakeAppx on CI.'
    if ($RequireMakeAppx) {
        throw $message
    }
    Write-Warning "$message Staged payload remains at $StageDir"
    exit 0
}
if (Test-Path $MsixPath) {
    Remove-Item -Force $MsixPath
}
& $makeAppx pack /d $StageDir /p $MsixPath /o
if ($LASTEXITCODE -ne 0) {
    throw "MakeAppx failed with exit code $LASTEXITCODE"
}
Write-Host ("MSIX: {0} ({1:N2} MiB)" -f $MsixPath, ((Get-Item $MsixPath).Length / 1MB))

if (-not [string]::IsNullOrWhiteSpace($CertThumbprint)) {
    $signtool = Find-WindowsSdkTool -Name 'signtool.exe'
    if (-not $signtool) {
        throw 'CertThumbprint supplied but signtool.exe was not found in the Windows SDK.'
    }
    & $signtool sign /fd SHA256 /sha1 $CertThumbprint $MsixPath
    if ($LASTEXITCODE -ne 0) {
        throw "signtool failed with exit code $LASTEXITCODE"
    }
    Write-Host "Signed MSIX: $MsixPath"
} else {
    Write-Warning 'MSIX is unsigned. Pass -CertThumbprint <sha1> to sign it with signtool.'
}

Write-Host 'Windows build complete.'
