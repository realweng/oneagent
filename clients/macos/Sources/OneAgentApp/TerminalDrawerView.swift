import AppKit
import SwiftTerm
import SwiftUI

/// Native macOS PTY terminal drawer backed by SwiftTerm's `LocalProcessTerminalView`,
/// capped to 1,000 scrollback lines for predictable low-memory operation.
struct NativeTerminalDrawerView: NSViewRepresentable {
    let workingDirectory: String
    let isDark: Bool
    let isScreenshotMode: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> LocalProcessTerminalView {
        let termView = LocalProcessTerminalView(
            frame: NSRect(x: 0, y: 0, width: 380, height: 185),
            font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular),
            options: TerminalOptions(cols: 54, rows: 10, scrollback: 1000)
        )
        termView.wantsLayer = true
        termView.autoresizingMask = [.width, .height]
        applyPalette(to: termView, isDark: isDark)

        if isScreenshotMode {
            // Deterministic native SwiftTerm output for automated visual capture.
            termView.feed(text: "\u{1b}[38;5;63mOneAgent\u{1b}[0m native PTY · SwiftTerm\r\n")
            termView.feed(text: "\u{1b}[90m22:18:01\u{1b}[0m \u{1b}[32mINFO\u{1b}[0m UDS connected: oneagentd.sock\r\n")
            termView.feed(text: "\u{1b}[90m22:18:04\u{1b}[0m \u{1b}[36mEXEC\u{1b}[0m claude: fs.write approval.go\r\n")
            termView.feed(text: "\u{1b}[90m22:18:06\u{1b}[0m \u{1b}[33mWAIT\u{1b}[0m approval_id=apr_demo_01 ttl=45s\r\n")
            termView.feed(text: "$ ")
            termView.needsDisplay = true
            context.coordinator.started = true
        } else {
            startShell(in: termView, coordinator: context.coordinator)
        }
        return termView
    }

    func updateNSView(_ termView: LocalProcessTerminalView, context: Context) {
        applyPalette(to: termView, isDark: isDark)
        termView.needsDisplay = true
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

    private func applyPalette(to termView: LocalProcessTerminalView, isDark: Bool) {
        let bg = isDark ? OneAgentColors.hex(0x060E20) : OneAgentColors.hex(0xFFFFFF)
        let fg = isDark ? OneAgentColors.hex(0xDAE2FD) : OneAgentColors.hex(0x0F172A)
        let caret = isDark ? OneAgentColors.hex(0x6366F1) : OneAgentColors.hex(0x4F46E5)
        termView.nativeBackgroundColor = bg
        termView.nativeForegroundColor = fg
        termView.caretColor = caret
        termView.layer?.backgroundColor = bg.cgColor
    }

    final class Coordinator {
        var started = false
    }
}
