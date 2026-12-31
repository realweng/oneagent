import AppKit
import OneAgentCore
import SwiftTerm
import SwiftUI

/// Native macOS PTY terminal drawer backed directly by SwiftTerm's `LocalProcessTerminalView`.
/// Uses `translucentCellBackgrounds = true` with `alpha = 0.999` so SwiftTerm's CoreGraphics
/// draw path fills the exact Dark/Light background color both on screen and in bitmap snapshots.
struct NativeTerminalDrawerView: NSViewRepresentable {
    let workingDirectory: String
    let isDark: Bool
    let isScreenshotMode: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        let termView = LocalProcessTerminalView(
            frame: NSRect(x: 0, y: 0, width: 372, height: 164),
            font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular),
            options: TerminalOptions(cols: 52, rows: 9, scrollback: 1000)
        )
        termView.translucentCellBackgrounds = true
        applyPalette(to: termView, isDark: isDark)

        if isScreenshotMode {
            context.coordinator.started = true
            seedDeterministicOutput(in: termView, isDark: isDark)
        } else {
            startShell(in: termView, coordinator: context.coordinator)
        }
        return termView
    }

    func updateNSView(_ termView: LocalProcessTerminalView, context: Context) {
        applyPalette(to: termView, isDark: isDark)
        if isScreenshotMode && context.coordinator.lastIsDark != isDark {
            context.coordinator.lastIsDark = isDark
            seedDeterministicOutput(in: termView, isDark: isDark)
        }
        termView.setNeedsDisplay(termView.bounds)
    }

    private func applyPalette(to termView: LocalProcessTerminalView, isDark: Bool) {
        let bgOpaque = isDark ? OneAgentColors.hex(0x070D1A) : OneAgentColors.hex(0xF8FAFC)
        let bgFill = isDark ? OneAgentColors.hex(0x070D1A, alpha: 0.999) : OneAgentColors.hex(0xF8FAFC, alpha: 0.999)
        let fg = isDark ? OneAgentColors.hex(0xCBD5E1) : OneAgentColors.hex(0x0F172A)
        let caret = isDark ? OneAgentColors.hex(0x6366F1) : OneAgentColors.hex(0x4F46E5)

        termView.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        termView.translucentCellBackgrounds = true
        termView.nativeBackgroundColor = bgFill
        termView.nativeForegroundColor = fg
        termView.caretColor = caret
        termView.layer?.backgroundColor = bgOpaque.cgColor
    }

    private func seedDeterministicOutput(in termView: LocalProcessTerminalView, isDark: Bool) {
        let accentAnsi = isDark ? "\u{1b}[38;2;129;140;248m" : "\u{1b}[38;2;79;70;229m"
        let mutedAnsi = isDark ? "\u{1b}[38;2;138;151;176m" : "\u{1b}[38;2;100;116;139m"
        let okAnsi = isDark ? "\u{1b}[38;2;52;211;153m" : "\u{1b}[38;2;5;150;105m"
        let warnAnsi = isDark ? "\u{1b}[38;2;251;191;36m" : "\u{1b}[38;2;180;83;9m"
        let reset = "\u{1b}[0m"

        let script = [
            "\u{1b}[2J\u{1b}[H",
            "\(accentAnsi)OneAgent\(reset) native PTY · SwiftTerm\r\n",
            "\(mutedAnsi)22:18:01\(reset) \(okAnsi)INFO\(reset) UDS ok: oneagentd.sock\r\n",
            "\(mutedAnsi)22:18:04\(reset) \(accentAnsi)EXEC\(reset) claude: fs.write approval.go\r\n",
            "\(mutedAnsi)22:18:06\(reset) \(warnAnsi)WAIT\(reset) apr_demo_01 ttl=45s\r\n",
            "\(accentAnsi)$\(reset) ",
        ].joined()

        termView.feed(text: script)
        termView.setNeedsDisplay(termView.bounds)
    }

    private func startShell(in termView: LocalProcessTerminalView, coordinator: Coordinator) {
        guard !coordinator.started else { return }
        coordinator.started = true

        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["ONEAGENT_NATIVE_PTY"] = "1"
        let envArray = env.map { "\($0.key)=\($0.value)" }
        let execName = "-" + URL(fileURLWithPath: shell).lastPathComponent

        let dir = FileManager.default.fileExists(atPath: workingDirectory)
            ? workingDirectory
            : FileManager.default.homeDirectoryForCurrentUser.path
        termView.startProcess(
            executable: shell,
            args: [],
            environment: envArray,
            execName: execName,
            currentDirectory: dir
        )
    }

    final class Coordinator {
        var started = false
        var lastIsDark: Bool?
    }
}
