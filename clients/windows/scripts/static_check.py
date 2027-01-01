#!/usr/bin/env python3
"""Static verification for the OneAgent Windows WinUI 3 client and Go Named Pipe transport.

This runs on any host without the Windows SDK/dotnet toolchain. It validates XML/XAML well-formedness,
bilingual resw parity and x:Uid coverage, localization key coverage, security constraints (no WebView,
no TCP), required native feature seams (Named Pipe, Mica, Windows Hello, ConPTY, ETW/JSONL, tray icon),
MSIX manifest assets, and basic brace balance for C#/PowerShell sources.
"""

from __future__ import annotations

import pathlib
import re
import sys
import xml.etree.ElementTree as ET

ROOT = pathlib.Path(__file__).resolve().parents[3]
WIN_ROOT = ROOT / "clients" / "windows"
SRC = WIN_ROOT / "src" / "OneAgent.Windows"
STRINGS = SRC / "Strings"
ERRORS: list[str] = []


def fail(message: str) -> None:
    ERRORS.append(message)


def check(condition: bool, message: str) -> None:
    if not condition:
        fail(message)


def read(path: pathlib.Path) -> str:
    return path.read_text(encoding="utf-8")


def load_resw(path: pathlib.Path) -> dict[str, str]:
    try:
        root = ET.parse(path).getroot()
    except ET.ParseError as exc:
        fail(f"invalid XML in {path}: {exc}")
        return {}
    values: dict[str, str] = {}
    for data in root.findall("data"):
        name = data.attrib.get("name", "")
        value_node = data.find("value")
        value = (value_node.text or "") if value_node is not None else ""
        if name in values:
            fail(f"duplicate resw key {name} in {path}")
        values[name] = value
    return values


def strip_code(text: str) -> str:
    """Remove C#/PowerShell strings and comments for brace balancing."""
    out: list[str] = []
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if ch == "/" and nxt == "/":
            while i < n and text[i] != "\n":
                i += 1
            continue
        if ch == "/" and nxt == "*":
            i += 2
            while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                i += 1
            i += 2
            continue
        if ch == "<" and nxt == "#":
            end = text.find("#>", i + 2)
            i = n if end < 0 else end + 2
            continue
        if ch in ('"', "'"):
            quote = ch
            # Handle C# verbatim strings @"..." and interpolated prefix $"..."
            verbatim = i > 0 and text[i - 1] == "@"
            i += 1
            while i < n:
                if verbatim and text[i] == '"' and i + 1 < n and text[i + 1] == '"':
                    i += 2
                    continue
                if not verbatim and text[i] == "\\":
                    i += 2
                    continue
                if text[i] == quote:
                    i += 1
                    break
                i += 1
            continue
        out.append(ch)
        i += 1
    return "".join(out)


def balance(text: str, label: str) -> None:
    cleaned = strip_code(text)
    pairs = {"{": "}", "(": ")", "[": "]"}
    stack: list[str] = []
    for ch in cleaned:
        if ch in pairs:
            stack.append(pairs[ch])
        elif ch in pairs.values():
            if not stack or stack[-1] != ch:
                fail(f"{label}: unbalanced delimiter {ch!r}")
                return
            stack.pop()
    if stack:
        fail(f"{label}: unclosed delimiters {''.join(stack)}")


def main() -> int:
    required = [
        WIN_ROOT / "README.md",
        WIN_ROOT / "NOTICE.md",
        WIN_ROOT / "OneAgent.Windows.sln",
        WIN_ROOT / "scripts" / "build_windows.ps1",
        SRC / "OneAgent.Windows.csproj",
        SRC / "app.manifest",
        SRC / "Package.appxmanifest",
        SRC / "App.xaml",
        SRC / "App.xaml.cs",
        SRC / "MainWindow.xaml",
        SRC / "MainWindow.xaml.cs",
        SRC / "Themes" / "ThemeTokens.xaml",
        SRC / "Models" / "WorkbenchModels.cs",
        SRC / "Services" / "NamedPipeIpcClient.cs",
        SRC / "Services" / "DaemonLauncher.cs",
        SRC / "Services" / "Diagnostics.cs",
        SRC / "Services" / "MicaHelper.cs",
        SRC / "Services" / "WindowsHelloApprover.cs",
        SRC / "Services" / "Localization.cs",
        SRC / "Services" / "SettingsStore.cs",
        SRC / "Services" / "TrayIcon.cs",
        SRC / "Terminal" / "ConPtySession.cs",
        SRC / "Terminal" / "TerminalView.xaml",
        SRC / "Terminal" / "TerminalView.xaml.cs",
        SRC / "Strings" / "en-US" / "Resources.resw",
        SRC / "Strings" / "zh-CN" / "Resources.resw",
        SRC / "Assets" / "OneAgent.ico",
        SRC / "Assets" / "Square44x44Logo.png",
        SRC / "Assets" / "Square150x150Logo.png",
        SRC / "Assets" / "StoreLogo.png",
        SRC / "Assets" / "Wide310x150Logo.png",
        SRC / "Assets" / "Square310x310Logo.png",
        SRC / "Assets" / "SplashScreen.png",
    ]
    for path in required:
        check(path.is_file(), f"missing required file: {path.relative_to(ROOT)}")
    if ERRORS:
        print("\n".join(ERRORS))
        return 1

    # Go transport requirements (pure Go Windows Named Pipe with current-user DACL).
    go_pipe = ROOT / "internal" / "transport" / "ipc_windows.go"
    go_platform = ROOT / "internal" / "platform" / "pipe_windows.go"
    check(go_pipe.is_file(), "missing Go internal/transport/ipc_windows.go")
    check(go_platform.is_file(), "missing Go internal/platform/pipe_windows.go")
    if go_pipe.is_file():
        text = read(go_pipe)
        for needle in [
            "//go:build windows",
            "PIPE_REJECT_REMOTE_CLIENTS",
            "PIPE_ACCESS_DUPLEX",
            "FILE_FLAG_OVERLAPPED",
            "SecurityDescriptorFromString",
            "D:P(A;;GA;;;",
            "ListenLocal",
            "DialLocal",
            "newAuthenticatedIPCClient",
        ]:
            check(needle in text, f"ipc_windows.go missing marker: {needle}")
        auth_server = read(ROOT / "internal" / "transport" / "ipc_server.go")
        check("auth.hello" in auth_server and "newAuthenticatedIPCClient" in auth_server,
              "ipc_server.go missing shared auth.hello helper for Named Pipe connections")
    if go_platform.is_file():
        text = read(go_platform)
        for needle in ["//go:build windows", "CurrentUserSID", "oneagentd-", "TokenUser"]:
            check(needle in text, f"pipe_windows.go missing marker: {needle}")

    # XML well-formedness.
    xml_files = [
        SRC / "OneAgent.Windows.csproj",
        SRC / "app.manifest",
        SRC / "Package.appxmanifest",
        SRC / "App.xaml",
        SRC / "MainWindow.xaml",
        SRC / "Themes" / "ThemeTokens.xaml",
        SRC / "Terminal" / "TerminalView.xaml",
        STRINGS / "en-US" / "Resources.resw",
        STRINGS / "zh-CN" / "Resources.resw",
    ]
    parsed: dict[pathlib.Path, ET.Element] = {}
    for path in xml_files:
        try:
            parsed[path] = ET.parse(path).getroot()
        except ET.ParseError as exc:
            fail(f"invalid XML in {path.relative_to(ROOT)}: {exc}")

    # Project / manifest constraints.
    csproj_text = read(SRC / "OneAgent.Windows.csproj")
    for needle in [
        'TargetFramework>net8.0-windows10.0.19041.0',
        "<UseWinUI>true</UseWinUI>",
        "Microsoft.WindowsAppSDK",
        "Microsoft.Windows.SDK.BuildTools",
        "<Platforms>x64;ARM64</Platforms>",
        "<RuntimeIdentifiers>win-x64;win-arm64</RuntimeIdentifiers>",
        "Assets\\OneAgent.ico",
        "Resources.resw",
    ]:
        check(needle in csproj_text, f"csproj missing marker: {needle}")
    check("WebView" not in csproj_text, "csproj must not reference WebView/WebView2")

    manifest = parsed.get(SRC / "Package.appxmanifest")
    if manifest is not None:
        manifest_text = read(SRC / "Package.appxmanifest")
        for needle in ["runFullTrust", "OneAgent.Windows.exe", "en-us", "zh-cn", "Square150x150Logo", "Square44x44Logo"]:
            check(needle in manifest_text, f"Package.appxmanifest missing marker: {needle}")
        for asset in [
            "Assets\\StoreLogo.png",
            "Assets\\Square150x150Logo.png",
            "Assets\\Square44x44Logo.png",
            "Assets\\Wide310x150Logo.png",
            "Assets\\Square310x310Logo.png",
            "Assets\\SplashScreen.png",
        ]:
            check((SRC / asset.replace("\\", "/")).is_file(), f"manifest asset missing: {asset}")

    # Icon file signatures.
    ico = (SRC / "Assets" / "OneAgent.ico").read_bytes()
    check(ico[:4] == b"\x00\x00\x01\x00", "Assets/OneAgent.ico is not a valid ICO container")
    for png in ["Square44x44Logo.png", "Square150x150Logo.png", "StoreLogo.png", "Wide310x150Logo.png", "Square310x310Logo.png", "SplashScreen.png"]:
        data = (SRC / "Assets" / png).read_bytes()
        check(data[:8] == b"\x89PNG\r\n\x1a\n", f"Assets/{png} is not a PNG")

    # Theme tokens Light/Dark parity.
    theme_root = parsed.get(SRC / "Themes" / "ThemeTokens.xaml")
    if theme_root is not None:
        ns = {"x": "http://schemas.microsoft.com/winfx/2006/xaml"}
        theme_dicts = next((child for child in theme_root if child.tag.rsplit("}", 1)[-1] == "ResourceDictionary.ThemeDictionaries"), None)
        check(theme_dicts is not None, "ThemeTokens.xaml missing ResourceDictionary.ThemeDictionaries")
        keysets: dict[str, set[str]] = {}
        if theme_dicts is not None:
            for rd in theme_dicts:
                key = rd.attrib.get("{http://schemas.microsoft.com/winfx/2006/xaml}Key", "")
                brush_keys = {
                    el.attrib.get("{http://schemas.microsoft.com/winfx/2006/xaml}Key", "")
                    for el in rd
                    if el.tag.endswith("SolidColorBrush")
                }
                keysets[key] = brush_keys
        check("Default" in keysets and "Light" in keysets, "ThemeTokens.xaml must define Default and Light theme dictionaries")
        if "Default" in keysets and "Light" in keysets:
            check(keysets["Default"] == keysets["Light"], "Light/Dark theme brush keys differ")
            required_brushes = {
                "WindowBgBrush", "SidebarTintBrush", "ChromeBgBrush", "CardBgBrush", "WellBgBrush",
                "ElevatedHoverBgBrush", "SelectedBgBrush", "HairlineBrush", "HairlineStrongBrush",
                "AccentBrush", "AccentHoverBrush", "AccentSoftBrush", "FocusGlowBrush",
                "SuccessBrush", "SuccessSoftBrush", "WarningBrush", "WarningSoftBrush",
                "DangerBrush", "DangerSoftBrush", "TextPrimaryBrush", "TextSecondaryBrush",
                "TextMutedBrush", "TerminalBgBrush", "TerminalFgBrush", "OnAccentBrush",
            }
            missing = sorted(required_brushes - keysets["Default"])
            check(not missing, f"ThemeTokens.xaml missing brushes: {missing}")
        theme_text = read(SRC / "Themes" / "ThemeTokens.xaml")
        for token in ["#0B1222", "#F8FAFC", "#6366F1", "#4F46E5", "RadiusCard\">12", "TopBarHeight\">44", "SidebarWidth\">256", "InspectorWidth\">392", "TerminalHeight\">216"]:
            check(token in theme_text, f"ThemeTokens.xaml missing design token: {token}")

    # Localization parity and x:Uid coverage.
    en = load_resw(STRINGS / "en-US" / "Resources.resw")
    zh = load_resw(STRINGS / "zh-CN" / "Resources.resw")
    check(set(en) == set(zh), f"resw key parity mismatch: en-only={sorted(set(en) - set(zh))[:8]} zh-only={sorted(set(zh) - set(en))[:8]}")
    for key, value in en.items():
        check(bool(value.strip()), f"empty en-US value for {key}")
    for key, value in zh.items():
        check(bool(value.strip()), f"empty zh-CN value for {key}")

    xaml_uid_expected: dict[str, list[str]] = {}
    xaml_files = [SRC / "MainWindow.xaml", SRC / "Terminal" / "TerminalView.xaml", SRC / "App.xaml"]
    for path in xaml_files:
        text = read(path)
        for match in re.finditer(r"<([A-Za-z0-9_:.]+)([^>]*?)\bx:Uid=\"([^\"]+)\"([^>]*?)/?>", text, re.S):
            tag = match.group(1).split(":")[-1]
            uid = match.group(3)
            if tag == "TextBlock":
                suffixes = ["Text"]
            elif tag == "Button":
                suffixes = ["Content"]
            elif tag == "TextBox":
                suffixes = ["PlaceholderText"]
            elif tag == "ContentDialog":
                suffixes = ["Title", "CloseButtonText"]
            elif tag == "ToggleSwitch":
                suffixes = ["Header"]
            else:
                fail(f"unexpected x:Uid tag {tag} in {path.name}")
                suffixes = []
            for suffix in suffixes:
                key = f"{uid}.{suffix}"
                xaml_uid_expected[key] = [path.name, tag]
                check(key in en and key in zh, f"x:Uid={uid} on <{tag}> requires resw key {key} in both languages")
        # Reject hard-coded visible literals on localizable XAML attributes.
        for match in re.finditer(r"<([A-Za-z0-9_:.]+)\b([^>]*?)/?>", text, re.S):
            tag = match.group(1).split(":")[-1]
            attrs = match.group(2)
            if tag in ("Window", "Application", "UserControl", "DataTemplate", "ResourceDictionary", "Grid", "Border", "StackPanel", "ScrollViewer", "ItemsControl", "ListView"):
                continue
            for attr in ("Text", "Content", "PlaceholderText", "Header", "Title", "CloseButtonText", "PrimaryButtonText", "SecondaryButtonText"):
                m = re.search(rf'(?<![\w:]){attr}="([^"]*)"', attrs)
                if m:
                    value = m.group(1).strip()
                    if value and not value.startswith("{") and 'x:Uid=' not in attrs:
                        fail(f"hard-coded visible attribute {attr}={value!r} on <{tag}> in {path.name} without x:Uid")

    code_keys: set[str] = set()
    cs_files = sorted(SRC.rglob("*.cs"))
    for path in cs_files:
        text = read(path)
        for match in re.finditer(r"Localization\.(?:Get|Format)\(([^\n]*)", text):
            arg = match.group(1)
            for literal in re.findall(r'"([^"]+)"', arg):
                # Only treat arguments that look like resource keys (PascalCase-ish, no spaces).
                if re.fullmatch(r"[A-Za-z][A-Za-z0-9_.]*", literal):
                    code_keys.add(literal)
        for match in re.finditer(r'SetStatusKey\("([^"]+)"\)', text):
            code_keys.add(match.group(1))
    explicit_keys = {
        "HelloCanceled", "HelloDenied", "HelloUnavailable", "HelloFailed",
        "SkillStateLockedValid", "SkillStateDrifted",
        "DiagnosticsDebugEnable", "DiagnosticsDebugDisable",
        "StatusConnecting", "StatusConnected", "StatusOffline",
    }
    code_keys |= explicit_keys
    for key in sorted(code_keys):
        check(key in en and key in zh, f"code localization key missing from resw: {key}")

    # Forbidden runtime mechanisms across client source.
    forbidden = [
        "WebView", "WebView2", "CoreWebView2", "TcpListener", "TcpClient", "HttpListener",
        "System.Net.Sockets", "localhost", "127.0.0.1", "0.0.0.0",
    ]
    def strip_comments(source: str, is_xaml: bool) -> str:
        if is_xaml:
            return re.sub(r"<!--.*?-->", "", source, flags=re.S)
        source = re.sub(r"/\*.*?\*/", "", source, flags=re.S)
        source = re.sub(r"//[^\n]*", "", source)
        return source

    for path in cs_files + [p for p in SRC.glob("*.xaml") if p.is_file()]:
        text = strip_comments(read(path), path.suffix == ".xaml")
        for token in forbidden:
            check(token not in text, f"forbidden token {token!r} in {path.relative_to(ROOT)}")

    # Native feature seams.
    named_pipe = read(SRC / "Services" / "NamedPipeIpcClient.cs")
    for needle in [
        "NamedPipeClientStream",
        "BinaryPrimitives.WriteUInt32BigEndian",
        "BinaryPrimitives.ReadUInt32BigEndian",
        "MaxFrameBytes = 16 * 1024 * 1024",
        '"auth.hello"',
        '"ipc_boot_token"',
        "events.push",
        "ConnectionChanged",
        "ProtocolError",
        "CleanWindowsPath",
        "trimmed.Contains(':')",
        "Fnv1a32(trimmed)",
    ]:
        check(needle in named_pipe, f"NamedPipeIpcClient.cs missing marker: {needle}")

    launcher = read(SRC / "Services" / "DaemonLauncher.cs")
    for needle in [
        "oneagentd-",
        "ipc_boot_token",
        "oneagentd.lock",
        "ONEAGENT_DATA_DIR",
        "ONEAGENT_BIN",
        "daemon --debug",
        "PipeReachableAsync",
        "WindowsIdentity.GetCurrent",
        "NamedPipeIpcClient.ToPipeName(endpoint)",
        "string.IsNullOrEmpty(overrideDir)",
        "JoinWindowsPath",
    ]:
        check(needle in launcher, f"DaemonLauncher.cs missing marker: {needle}")

    diagnostics = read(SRC / "Services" / "Diagnostics.cs")
    for needle in [
        "[EventSource(Name = \"OneAgent-Windows\")]",
        "windows-debug.jsonl",
        "\"trace_id\"",
        "\"dur_ms\"",
        "\"bytes_in\"",
        "\"bytes_out\"",
        "\"err_code\"",
        "\"rss_mb\"",
        "GetProcessMemoryInfo",
        "if (!_enabled)",
    ]:
        check(needle in diagnostics, f"Diagnostics.cs missing marker: {needle}")
    check("bootToken" not in diagnostics, "Diagnostics.cs must never handle boot tokens")
    check("ONEAGENT_DEBUG" in read(SRC / "Services" / "SettingsStore.cs"), "SettingsStore must honor ONEAGENT_DEBUG=1")
    check("ONEAGENT_DEBUG" not in read(SRC / "Services" / "NamedPipeIpcClient.cs"), "NamedPipeIpcClient must not read debug env directly")
    diagnostics_configure = read(SRC / "App.xaml.cs") + read(SRC / "MainWindow.xaml.cs")
    check("Diagnostics.Instance.Configure" in diagnostics_configure, "Diagnostics must be configured at startup")
    check("Diagnostics.Instance" in named_pipe and "diag.Enabled" in named_pipe, "NamedPipeIpcClient must gate diagnostics on Enabled")

    mica = read(SRC / "Services" / "MicaHelper.cs")
    for needle in ["MicaBackdrop", "MicaKind.Base", "DwmSetWindowAttribute", "DwmwaUseImmersiveDarkMode", "DwmwaSystemBackdropType"]:
        check(needle in mica, f"MicaHelper.cs missing marker: {needle}")
    check("MicaHelper.Apply" in read(SRC / "MainWindow.xaml.cs"), "MainWindow must apply MicaHelper")

    hello = read(SRC / "Services" / "WindowsHelloApprover.cs")
    for needle in ["UserConsentVerifier", "CheckAvailabilityAsync", "RequestVerificationAsync", "UserConsentVerificationResult.Verified"]:
        check(needle in hello, f"WindowsHelloApprover.cs missing marker: {needle}")
    main_cs = read(SRC / "MainWindow.xaml.cs")
    for needle in ["IsHighRisk", "WindowsHelloApprover.VerifyAsync", "HelloOutcome.Verified"]:
        check(needle in main_cs, f"MainWindow must gate high-risk approvals through Windows Hello ({needle})")

    conpty = read(SRC / "Terminal" / "ConPtySession.cs")
    for needle in [
        "CreatePseudoConsole",
        "ResizePseudoConsole",
        "ClosePseudoConsole",
        "ProcThreadAttributePseudoConsole",
        "ExtendedStartupInfoPresent",
        "CreateProcessW",
        "UpdateProcThreadAttribute",
        "InitializeProcThreadAttributeList",
        "CreatePipe",
    ]:
        check(needle in conpty, f"ConPtySession.cs missing marker: {needle}")

    tray = read(SRC / "Services" / "TrayIcon.cs")
    for needle in ["Shell_NotifyIconW", "CreateWindowExW", "HwndMessage", "TrayShow", "TrayExit"]:
        check(needle in tray, f"TrayIcon.cs missing marker: {needle}")
    check("OneAgent.ico" in main_cs, "MainWindow must pass Assets/OneAgent.ico to the tray icon")

    # Main UI feature structure.
    main_xaml = read(SRC / "MainWindow.xaml")
    for needle in [
        "AppTitleBar", "WorkspacesList", "ThreadsList", "ApprovalsItems", "TimelineList",
        "PromptBox", "DiffPanel", "SkillsPanel", "DiagnosticsPanel", "TerminalHost",
        "TerminalView", "Mica", "SettingsButton", "ContextSearchBox",
        "ApprovalFilterAllButton", "ApprovalFilterLocalButton", "ApprovalFilterRemoteButton",
        "ApprovalHighItems", "ApprovalRightItems", "DagApprovalItems", "DagSandboxTitle",
        "WorktreesItems", "WorktreeBranchChip", "WorktreeErrorBanner", "WorktreeNoticeBanner",
        "SidebarStatusText", "WorkbenchEmptyState", "ComposerInput",
        "SettingsShell", "SettingsSidebarTitle", "SettingsStatusText",
        "SettingsPanelGeneral", "SettingsPanelAppearance", "SettingsPanelDrivers",
        "SettingsPanelOutbound", "SettingsPanelSsh", "SettingsPanelDiagnostics",
        "SettingsLightCard", "SettingsDarkCard", "SettingsEnglishButton", "SettingsChineseButton",
        "SettingsNavGeneralButton", "SettingsNavAppearanceButton", "SettingsNavDriversButton",
        "SettingsNavOutboundButton", "SettingsNavSshButton", "SettingsNavDiagnosticsButton",
        "DebugToggle", "DriversItems", "CapabilitiesItems", "LeasesItems", "LeaseThreadIdBox", "LeaseTtlBox",
        "NewThreadDialogOverlay", "NewThreadWorktreeCheckBox", "NewThreadBranchBox",
        "RemoveWorktreeOverlay", "ForceRemoveCheckBox",
    ]:
        if needle == "Mica":
            continue
        check(needle in main_xaml, f"MainWindow.xaml missing UI element: {needle}")
    check("ContentDialog" not in main_xaml, "MainWindow.xaml must not use a modal ContentDialog settings dialog")
    check("SettingsDialog" not in main_xaml, "MainWindow.xaml must not reference the removed SettingsDialog")
    for needle in [
        "PromptBox_KeyDown", "ApprovalDeny_Click", "ApprovalApprove_Click", "SettingsButton_Click",
        "TerminalButton_Click", "ContextSearchBox_TextChanged", "NewThreadCreateButton_Click",
        "SettingsEnglishButton_Click", "SettingsChineseButton_Click", "SettingsLightCard_Click",
        "SettingsDarkCard_Click", "SettingsNavDriversButton_Click", "SettingsNavSshButton_Click",
        "WorktreeMerge_Click", "WorktreeRemove_Click", "RemoveWorktreeConfirm_Click",
        "LeaseRevoke_Click", "IssueLease_Click", "ApprovalFilterAllButton_Click",
    ]:
        check(f'"{needle}"' in main_xaml, f"MainWindow.xaml missing handler wiring: {needle}")
    terminal_xaml = read(SRC / "Terminal" / "TerminalView.xaml")
    for needle in ["PtyActiveChip", "PtyActiveText", "OutputBox", "InputBox", "CloseButton"]:
        check(needle in terminal_xaml, f"TerminalView.xaml missing marker: {needle}")

    # Static checks for C# and PowerShell syntax structure.
    for path in cs_files:
        balance(read(path), str(path.relative_to(ROOT)))
    ps1 = read(WIN_ROOT / "scripts" / "build_windows.ps1")
    balance(ps1, "clients/windows/scripts/build_windows.ps1")
    for needle in [
        "CGO_ENABLED", "GOOS", "GOARCH", "go build", "18 * 1024 * 1024",
        "dotnet restore", "dotnet publish", "MakeAppx.exe", "signtool.exe", "Package.appxmanifest",
        "oneagent.exe", "RequireMakeAppx", "CertThumbprint",
        "ConvertTo-MsixVersion", "MsixVersion", "Identity\\b",
    ]:
        check(needle in ps1, f"build_windows.ps1 missing marker: {needle}")
    check("WebView" not in ps1, "build_windows.ps1 must not mention WebView")

    # Documentation markers.
    readme = read(WIN_ROOT / "README.md")
    for needle in ["Named Pipe", "Mica", "Windows Hello", "ConPTY", "EventSource", "windows-debug.jsonl", "MSIX", "zh-CN"]:
        check(needle in readme, f"clients/windows/README.md missing marker: {needle}")
    notice = read(WIN_ROOT / "NOTICE.md")
    for needle in ["Windows App SDK", ".NET", "OneAgent.ico", "UserConsentVerifier", "ConPTY"]:
        check(needle in notice, f"clients/windows/NOTICE.md missing marker: {needle}")
    check("no WebView" in notice.lower() or "no WebView" in notice, "NOTICE.md should state that the deliverable contains no WebView")

    if ERRORS:
        print("Windows static check FAILED:")
        for err in ERRORS:
            print(" -", err)
        return 1
    print(
        f"Windows static check PASS: {len(en)} resw keys matched across en-US/zh-CN, "
        f"{len(xaml_uid_expected)} x:Uid bindings verified, {len(code_keys)} code localization keys verified, "
        f"{len(cs_files)} C# files balanced, MSIX assets present."
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
