# OneAgent for Windows — Third-Party Notices

This client is a native .NET 8 / WinUI 3 application. Application code contains no WebView / WebView2 control or API usage and opens **no TCP ports**. The `Microsoft.WindowsAppSDK` package transitively ships WebView2 loader/Core projection assemblies in the publish output; they are not loaded or used by OneAgent.

## Microsoft Windows App SDK

- Component: `Microsoft.WindowsAppSDK` (WinUI 3, MRT Core, App Lifecycle, DWM/Mica integration).
- License: MIT License — Copyright (c) Microsoft Corporation.
- Source/notice: https://github.com/microsoft/WindowsAppSDK

## Microsoft .NET 8

- Component: .NET runtime and class libraries (`System.IO.Pipes`, `System.Text.Json`, `System.Diagnostics.Tracing.EventSource`).
- License: MIT License — Copyright (c) .NET Foundation and Contributors.
- Source/notice: https://github.com/dotnet/runtime

## Windows SDK Build Tools

- Component: `Microsoft.Windows.SDK.BuildTools` (resource/PRI compilation and MSIX tooling references).
- License: Microsoft Software License Terms for the Windows SDK.
- Used at build time for MSIX packaging (`MakeAppx.exe`, `signtool.exe`).

## OneAgent Go daemon

- Component: `oneagent.exe` built from this repository (`CGO_ENABLED=0`).
- License: same as the repository root.
- Uses pure-Go `golang.org/x/sys/windows` (BSD-3-Clause) for Windows Named Pipe APIs and SID resolution.

## Brand assets

- `Assets/OneAgent.ico`, logo tiles, and splash images are derived from `docs/designs/brand/kit/` in this repository.
- The tray icon uses `Assets/OneAgent.ico` via native `Shell_NotifyIconW`.

## Windows platform APIs

- Windows Hello approval uses `Windows.Security.Credentials.UI.UserConsentVerifier` (system-provided consent prompt; no credential material is accessed or stored by OneAgent).
- ConPTY terminal uses `CreatePseudoConsole`, `ResizePseudoConsole`, and `ClosePseudoConsole` from Windows 10 1809+.
- Mica backdrop uses WinUI `MicaBackdrop` and documented DWM window attributes.

## Qt / LGPL

The Qt 6 / QTermWidget stack is used only by the Linux client (`clients/linux`) and is not part of the Windows deliverable.
