import AppKit
import Foundation
import OneAgentCore
import WebKit

struct LaunchOptions {
    var screenshotPath: String?
    var theme: String?
    var distPath: String?
    var daemonBinPath: String?
    var dataDirPath: String?

    static func parse(_ args: [String]) -> LaunchOptions {
        var opts = LaunchOptions()
        var i = 1
        while i < args.count {
            switch args[i] {
            case "--screenshot":
                if i + 1 < args.count {
                    opts.screenshotPath = args[i + 1]
                    i += 1
                }
            case "--theme":
                if i + 1 < args.count {
                    opts.theme = args[i + 1].lowercased()
                    i += 1
                }
            case "--dist":
                if i + 1 < args.count {
                    opts.distPath = args[i + 1]
                    i += 1
                }
            case "--daemon-bin":
                if i + 1 < args.count {
                    opts.daemonBinPath = args[i + 1]
                    i += 1
                }
            case "--data-dir":
                if i + 1 < args.count {
                    opts.dataDirPath = args[i + 1]
                    i += 1
                }
            default:
                break
            }
            i += 1
        }
        return opts
    }
}

@MainActor
final class OneAgentShellDelegate: NSObject, NSApplicationDelegate, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
    private let options: LaunchOptions
    private var window: NSWindow?
    private var webView: WKWebView?
    private var statusItem: NSStatusItem?
    private var daemonLauncher: DaemonLauncher?
    private var bridgeServer: LoopbackBridgeServer?
    private var screenshotCaptured = false

    init(options: LaunchOptions) {
        self.options = options
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        applyNativeAppearance(theme: options.theme)
        setupMainMenu()

        let dataDirURL: URL
        if let override = options.dataDirPath {
            dataDirURL = URL(fileURLWithPath: override, isDirectory: true)
        } else if options.screenshotPath != nil {
            // Use isolated temp data dir for deterministic screenshot runs.
            let tmp = FileManager.default.temporaryDirectory
                .appendingPathComponent("oneagent-shot-\(UUID().uuidString.prefix(8))", isDirectory: true)
            dataDirURL = tmp
        } else {
            dataDirURL = RuntimePaths.defaultMacOSPaths().dataDir
        }

        // Non-destructive CUJ 4 legacy migration (skip in isolated screenshot temp dir).
        if options.screenshotPath == nil {
            let migrator = LegacyStateMigrator(defaults: .standard, dataDir: dataDirURL)
            do {
                let outcome = try migrator.migrateIfNeeded()
                if case let .migrated(threads, mcp, settings, _) = outcome {
                    fputs("[oneagent-macos] migrated legacy state: threads=\(threads) mcp=\(mcp) settings=\(settings)\n", stderr)
                }
            } catch {
                fputs("[oneagent-macos] legacy migration warning: \(error.localizedDescription)\n", stderr)
            }
        }

        let launcher = DaemonLauncher(
            paths: RuntimePaths(dataDir: dataDirURL),
            daemonBinaryPath: options.daemonBinPath
        )
        self.daemonLauncher = launcher
        do {
            let status = try launcher.ensureRunning(timeoutSeconds: 4.0)
            fputs("[oneagent-macos] daemon ready version=\(status.version) socket=\(status.socketPath)\n", stderr)
        } catch {
            fputs("[oneagent-macos] daemon launch skipped/fallback: \(error.localizedDescription)\n", stderr)
        }

        guard let distURL = resolveDistURL() else {
            fputs("[oneagent-macos] error: could not locate webview-ui/dist\n", stderr)
            NSApp.terminate(nil)
            return
        }

        let server = LoopbackBridgeServer(distDir: distURL, daemonLauncher: launcher)
        do {
            let port = try server.start()
            self.bridgeServer = server
            fputs("[oneagent-macos] loopback bridge listening on http://127.0.0.1:\(port)/\n", stderr)
        } catch {
            fputs("[oneagent-macos] loopback bridge failed: \(error.localizedDescription)\n", stderr)
            NSApp.terminate(nil)
            return
        }

        if options.screenshotPath == nil {
            setupStatusBarItem()
        }
        setupMainWindow()
        loadWorkbench()
    }

    func applicationWillTerminate(_ notification: Notification) {
        bridgeServer?.stop()
        daemonLauncher?.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        options.screenshotPath != nil
    }

    private func applyNativeAppearance(theme: String?) {
        switch theme {
        case "dark":
            NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light":
            NSApp.appearance = NSAppearance(named: .aqua)
        default:
            NSApp.appearance = nil
        }
    }

    private func resolveDistURL() -> URL? {
        let fm = FileManager.default
        if let explicit = options.distPath {
            let u = URL(fileURLWithPath: explicit, isDirectory: true)
            if fm.fileExists(atPath: u.appendingPathComponent("index.html").path) {
                return u
            }
        }
        if let res = Bundle.main.resourceURL {
            let bundled = res.appendingPathComponent("webview-ui/dist", isDirectory: true)
            if fm.fileExists(atPath: bundled.appendingPathComponent("index.html").path) {
                return bundled
            }
        }
        let cwd = URL(fileURLWithPath: fm.currentDirectoryPath, isDirectory: true)
        let devCandidates = [
            cwd.appendingPathComponent("webview-ui/dist", isDirectory: true),
            cwd.appendingPathComponent("../../webview-ui/dist", isDirectory: true).standardizedFileURL,
        ]
        for c in devCandidates where fm.fileExists(atPath: c.appendingPathComponent("index.html").path) {
            return c
        }
        return nil
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "OneAgent")
        appMenu.addItem(withTitle: OneAgentL10n.string("menu.app.toggle_window"), action: #selector(toggleMainWindow), keyEquivalent: "o")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: OneAgentL10n.string("menu.app.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: OneAgentL10n.string("menu.edit.title"))
        editMenu.addItem(withTitle: OneAgentL10n.string("menu.edit.copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: OneAgentL10n.string("menu.edit.paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: OneAgentL10n.string("menu.edit.select_all"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            button.title = "OA"
            button.toolTip = OneAgentL10n.string("tray.tooltip")
        }
        let menu = NSMenu()
        let openItem = NSMenuItem(title: OneAgentL10n.string("tray.show_workbench"), action: #selector(toggleMainWindow), keyEquivalent: "o")
        openItem.keyEquivalentModifierMask = [.command, .shift]
        openItem.target = self
        menu.addItem(openItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: OneAgentL10n.string("menu.app.quit"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)
        item.menu = menu
        self.statusItem = item
    }

    @objc private func toggleMainWindow() {
        guard let window else { return }
        if window.isVisible {
            window.orderOut(nil)
        } else {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func setupMainWindow() {
        let frame = NSRect(x: 0, y: 0, width: 1360, height: 880)
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        let win = NSWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
        win.title = "OneAgent"
        win.titlebarAppearsTransparent = false
        win.isReleasedWhenClosed = false
        win.center()
        if let theme = options.theme {
            win.appearance = theme == "dark" ? NSAppearance(named: .darkAqua) : NSAppearance(named: .aqua)
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let userContent = WKUserContentController()
        userContent.addScriptMessageHandler(self, contentWorld: .page, name: "oneagent")

        if let theme = options.theme, theme == "light" || theme == "dark" {
            let script = """
            try { localStorage.setItem('oneagent.theme.v1', '\(theme)'); } catch (e) {}
            document.documentElement.dataset.theme = '\(theme)';
            """
            userContent.addUserScript(WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        config.userContentController = userContent

        let wv = WKWebView(frame: win.contentView?.bounds ?? frame, configuration: config)
        wv.autoresizingMask = [.width, .height]
        wv.appearance = win.appearance
        wv.navigationDelegate = self
        win.contentView = wv

        if options.screenshotPath != nil {
            win.backgroundColor = options.theme == "dark"
                ? NSColor(red: 0.043, green: 0.075, blue: 0.149, alpha: 1.0)
                : NSColor(red: 0.965, green: 0.980, blue: 0.996, alpha: 1.0)
            win.orderFrontRegardless()
        } else {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }

        self.window = win
        self.webView = wv
    }

    private func loadWorkbench() {
        guard let webView, let bridgeServer else { return }
        let url = bridgeServer.baseURL.appendingPathComponent("index.html")
        webView.load(URLRequest(url: url))
    }

    // MARK: - WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let outputPath = options.screenshotPath, !screenshotCaptured else {
            return
        }
        screenshotCaptured = true
        // Wait for xterm.js, CSS layout, and loopback WS connect to stabilize before snapshot.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.captureScreenshot(to: outputPath)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        fputs("[oneagent-macos] webview navigation error: \(error.localizedDescription)\n", stderr)
        if options.screenshotPath != nil {
            exitWithCleanup(code: 1)
        }
    }

    private func captureScreenshot(to outputPath: String) {
        guard let webView else {
            exitWithCleanup(code: 1)
            return
        }
        // Force a clean style/layout flush before snapshot so buttons and xterm rows render consistently.
        let flushJS = """
        (() => {
          document.body.style.transform = 'translateZ(0)';
          void document.body.offsetHeight;
          document.body.style.transform = '';
          window.dispatchEvent(new Event('resize'));
          const theme = document.documentElement.dataset.theme || '';
          const conn = document.querySelector('.oa-conn-pill')?.getAttribute('data-state') || '';
          const xterm = (document.querySelector('.xterm-rows')?.textContent || '').trim().length;
          return JSON.stringify({ theme, conn, xterm });
        })()
        """
        webView.evaluateJavaScript(flushJS) { [weak self] val, _ in
            if let summary = val as? String {
                fputs("[oneagent-macos] dom ready: \(summary)\n", stderr)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                guard let self, let webView = self.webView else { return }
                let cfg = WKSnapshotConfiguration()
                cfg.rect = webView.bounds
                webView.takeSnapshot(with: cfg) { [weak self] image, error in
                    guard let self else { return }
                    if let error {
                        fputs("[oneagent-macos] screenshot failed: \(error.localizedDescription)\n", stderr)
                        self.exitWithCleanup(code: 1)
                        return
                    }
                    guard let image,
                          let tiff = image.tiffRepresentation,
                          let rep = NSBitmapImageRep(data: tiff),
                          let png = rep.representation(using: .png, properties: [:])
                    else {
                        fputs("[oneagent-macos] screenshot PNG encoding failed\n", stderr)
                        self.exitWithCleanup(code: 1)
                        return
                    }
                    do {
                        let outURL = URL(fileURLWithPath: outputPath)
                        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try png.write(to: outURL, options: .atomic)
                        fputs("[oneagent-macos] screenshot saved: \(outputPath) (\(png.count) bytes, \(rep.pixelsWide)x\(rep.pixelsHigh))\n", stderr)
                        self.exitWithCleanup(code: 0)
                    } catch {
                        fputs("[oneagent-macos] write screenshot error: \(error.localizedDescription)\n", stderr)
                        self.exitWithCleanup(code: 1)
                    }
                }
            }
        }
    }

    private func exitWithCleanup(code: Int32) {
        bridgeServer?.stop()
        daemonLauncher?.stop()
        exit(code)
    }

    // MARK: - WKScriptMessageHandlerWithReply (v3.0 §7 JS <-> Shell Bridge)

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) async -> (Any?, String?) {
        guard let body = message.body as? [String: Any],
              let method = body["method"] as? String
        else {
            return (nil, "invalid bridge payload")
        }
        let params = body["params"] as? [String: Any] ?? [:]

        switch method {
        case "requestWsSession":
            guard let server = bridgeServer else {
                return (nil, "loopback bridge not started")
            }
            let session = server.mintSession(clientInstanceID: "macos-wkwebview")
            return ([
                "rpc_ws_path": session.rpcWSPath,
                "pty_ws_base_path": session.ptyWSBasePath,
                "ws_token": session.wsToken,
                "expires_at_ms": session.expiresAtMs,
            ], nil)

        case "openPath":
            guard let path = params["path"] as? String, !path.isEmpty else {
                return (["ok": false, "error": "empty path"], nil)
            }
            // Reveal only — never execute .app / .command / scripts directly.
            let url = URL(fileURLWithPath: path)
            NSWorkspace.shared.activateFileViewerSelecting([url])
            return (["ok": true], nil)

        case "clipboard":
            let op = params["op"] as? String ?? "write"
            if op == "read" {
                let text = NSPasteboard.general.string(forType: .string) ?? ""
                return (["ok": true, "text": text], nil)
            }
            if let text = params["text"] as? String {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                return (["ok": true], nil)
            }
            return (["ok": false], nil)

        case "showNotification":
            let title = (params["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? OneAgentL10n.string("notification.approval_title")
            let body = (params["body"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? OneAgentL10n.string("notification.approval_body")
            return (["ok": true, "title": title, "body": body], nil)

        default:
            return (nil, "unknown bridge method \(method)")
        }
    }
}

let launchOpts = LaunchOptions.parse(CommandLine.arguments)
let app = NSApplication.shared
app.setActivationPolicy(launchOpts.screenshotPath != nil ? .accessory : .regular)
let delegate = OneAgentShellDelegate(options: launchOpts)
app.delegate = delegate
app.run()
