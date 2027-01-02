import AppKit
import Foundation
import OneAgentCore
import SwiftUI

struct AppLaunchOptions {
    var screenshotPath: String?
    var theme: AppThemeMode = .system
    var locale: AppLocaleMode = .system
    var daemonBinPath: String?
    var dataDirPath: String?
    var debug: Bool = Diagnostics.envEnabled()

    static func parse(_ args: [String]) -> AppLaunchOptions {
        var opts = AppLaunchOptions()
        var i = 1
        while i < args.count {
            switch args[i] {
            case "--debug":
                opts.debug = true
            case "--screenshot":
                if i + 1 < args.count {
                    opts.screenshotPath = args[i + 1]
                    i += 1
                }
            case "--theme":
                if i + 1 < args.count {
                    let v = args[i + 1].lowercased()
                    opts.theme = AppThemeMode(rawValue: v) ?? .system
                    i += 1
                }
            case "--lang":
                if i + 1 < args.count {
                    opts.locale = AppLocaleMode.fromDaemonValue(args[i + 1])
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
final class PureNativeAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let options: AppLaunchOptions
    private let launchStartNanos: UInt64
    private var launcher: DaemonLauncher!
    private var store: WorkbenchStore?
    private var mainWindow: NSWindow?
    private var statusItem: NSStatusItem?

    init(options: AppLaunchOptions, launchStartNanos: UInt64) {
        self.options = options
        self.launchStartNanos = launchStartNanos
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.appearance = options.theme.nsAppearance

        let resolvedPaths: RuntimePaths
        if let explicit = options.dataDirPath {
            resolvedPaths = RuntimePaths(
                dataDir: URL(fileURLWithPath: explicit, isDirectory: true)
            )
        } else if options.screenshotPath != nil {
            resolvedPaths = RuntimePaths(
                dataDir: URL(
                    fileURLWithPath: "/tmp/oa-native-shot-\(UUID().uuidString.prefix(8))",
                    isDirectory: true
                )
            )
        } else {
            resolvedPaths = RuntimePaths.defaultMacOSPaths()
        }
        let dataDirURL = resolvedPaths.dataDir

        Diagnostics.configure(enabled: options.debug, dataDir: dataDirURL)

        if options.screenshotPath == nil {
            // A session-scoped data dir must not re-run the legacy prototype migration
            // when the legacy per-user directory already holds a migrated control.db.
            let legacyDB = RuntimePaths.legacyDataDir()
                .appendingPathComponent("control.db")
            let skipLegacyMigration = !resolvedPaths.sessionScope.isEmpty
                && FileManager.default.fileExists(atPath: legacyDB.path)
            if !skipLegacyMigration {
                let migrator = LegacyStateMigrator(defaults: .standard, dataDir: dataDirURL)
                _ = try? migrator.migrateIfNeeded()
            }
        }

        self.launcher = DaemonLauncher(
            paths: resolvedPaths,
            daemonBinaryPath: options.daemonBinPath,
            autoRestart: options.screenshotPath == nil,
            debugEnabled: options.debug
        )

        setupMainMenu(locale: options.locale == .system ? nil : options.locale.rawValue)
        if options.screenshotPath == nil {
            setupStatusBarItem(locale: options.locale == .system ? nil : options.locale.rawValue)
            DistributedNotificationCenter.default().addObserver(
                self,
                selector: #selector(handlePeerActivationNotification(_:)),
                name: SingleInstanceGuard.activationNotificationName,
                object: nil
            )
        }

        openOrFocusMainWindow()

        if Diagnostics.isEnabled {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let startupMs = Diagnostics.roundMS(nanoseconds: DispatchTime.now().uptimeNanoseconds &- self.launchStartNanos)
                Diagnostics.recordEvent(
                    layer: "macos.ui",
                    op: "app.first_frame",
                    traceID: Diagnostics.newTraceID(),
                    durMs: startupMs,
                    rssMB: Diagnostics.currentProcessRSSMB()
                )
            }
        }

        if let shotPath = options.screenshotPath {
            // Wait for daemon UDS handshake, SwiftUI layout, and SwiftTerm paint to stabilize.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
                self?.captureWindowScreenshot(to: shotPath)
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.stop()
        launcher?.stop()
        Diagnostics.close()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openOrFocusMainWindow()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Closing main window releases the SwiftUI view hierarchy while keeping tray + Go daemon alive.
        options.screenshotPath != nil
    }

    @objc private func handlePeerActivationNotification(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.openOrFocusMainWindow()
        }
    }

    @objc private func quitCompletely() {
        launcher?.stop(forceShutdown: true)
        NSApp.terminate(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if options.screenshotPath == nil {
            store?.stop()
            store = nil
            mainWindow?.contentViewController = nil
            mainWindow = nil
        }
    }

    // MARK: - Window Lifecycle (Lazy Create / Release on Close)

    @objc private func openOrFocusMainWindow() {
        if let existing = mainWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let wbStore = WorkbenchStore(
            launcher: launcher,
            initialTheme: options.theme,
            initialLocale: options.locale,
            isScreenshotMode: options.screenshotPath != nil
        )
        wbStore.onAppearanceChanged = { [weak self] mode in
            NSApp.appearance = mode.nsAppearance
            self?.mainWindow?.appearance = mode.nsAppearance
        }
        wbStore.onLocaleChanged = { [weak self] mode in
            let loc = mode == .system ? nil : mode.rawValue
            self?.setupMainMenu(locale: loc)
            self?.rebuildStatusMenu(locale: loc)
        }
        self.store = wbStore
        wbStore.start()

        let hosting = NSHostingController(rootView: WorkbenchView(store: wbStore))
        let frame = NSRect(x: 0, y: 0, width: 1360, height: 860)
        let style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        let win = NSWindow(contentRect: frame, styleMask: style, backing: .buffered, defer: false)
        win.title = "OneAgent"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = false
        win.backgroundColor = NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            return match == .darkAqua ? OneAgentColors.hex(0x0B1222) : OneAgentColors.hex(0xF8FAFC)
        }
        win.appearance = options.theme.nsAppearance
        win.isReleasedWhenClosed = false
        win.delegate = self
        win.contentViewController = hosting
        win.setContentSize(frame.size)
        win.center()

        if options.screenshotPath != nil {
            win.orderFrontRegardless()
        } else {
            win.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        }
        self.mainWindow = win
        alignTrafficLights(in: win)
        DispatchQueue.main.async { [weak self, weak win] in
            if let win { self?.alignTrafficLights(in: win) }
        }
    }

    /// Centers the standard window buttons vertically in the custom 44pt unified
    /// title bar. AppKit keeps them centered in the stock 28pt title bar, which
    /// leaves them sitting ~7pt above the brand/nav controls in the full-size
    /// content layout.
    private func alignTrafficLights(in window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen) else { return }
        let buttons = [
            window.standardWindowButton(.closeButton),
            window.standardWindowButton(.miniaturizeButton),
            window.standardWindowButton(.zoomButton),
        ]
        let targetMidFromTop = OneAgentMetrics.topBarHeight / 2
        for case let button? in buttons {
            guard let container = button.superview else { continue }
            let midFromTop = container.bounds.height - button.frame.midY
            let delta = targetMidFromTop - midFromTop
            if abs(delta) > 0.01 {
                var frame = button.frame
                frame.origin.y -= delta
                button.frame = frame
            }
        }
    }

    func windowDidResize(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        alignTrafficLights(in: win)
        DispatchQueue.main.async { [weak self, weak win] in
            if let win { self?.alignTrafficLights(in: win) }
        }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        alignTrafficLights(in: win)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        DispatchQueue.main.async { [weak self, weak win] in
            if let win { self?.alignTrafficLights(in: win) }
        }
    }

    @objc private func toggleMainWindow() {
        if let win = mainWindow, win.isVisible {
            win.close() // Triggers windowWillClose -> releases main view hierarchy cleanly
        } else {
            openOrFocusMainWindow()
        }
    }

    @objc private func openSettings() {
        openOrFocusMainWindow()
        store?.showSettingsSheet = true
    }

    // MARK: - Native Menu & Optical-Tuned Status Bar Tray

    private func setupMainMenu(locale: String?) {
        let mainMenu = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: "OneAgent")
        let toggle = NSMenuItem(
            title: OneAgentL10n.string("menu.app.toggle_window", localeIdentifier: locale),
            action: #selector(toggleMainWindow),
            keyEquivalent: "o"
        )
        toggle.keyEquivalentModifierMask = [.command, .shift]
        appMenu.addItem(toggle)
        appMenu.addItem(
            withTitle: OneAgentL10n.string("menu.app.settings", localeIdentifier: locale),
            action: #selector(openSettings),
            keyEquivalent: ","
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: OneAgentL10n.string("menu.app.quit", localeIdentifier: locale),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        let quitComplete = NSMenuItem(
            title: OneAgentL10n.string("menu.app.quit_complete", localeIdentifier: locale),
            action: #selector(quitCompletely),
            keyEquivalent: "Q"
        )
        quitComplete.target = self
        appMenu.addItem(quitComplete)
        appItem.submenu = appMenu
        mainMenu.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: OneAgentL10n.string("menu.edit.title", localeIdentifier: locale))
        editMenu.addItem(withTitle: OneAgentL10n.string("menu.edit.copy", localeIdentifier: locale), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: OneAgentL10n.string("menu.edit.paste", localeIdentifier: locale), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: OneAgentL10n.string("menu.edit.select_all", localeIdentifier: locale), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        mainMenu.addItem(editItem)

        NSApp.mainMenu = mainMenu
    }

    private func setupStatusBarItem(locale: String?) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            if let iconURL = OneAgentL10n.trayTemplateImageURL(), let img = NSImage(contentsOf: iconURL) {
                img.size = NSSize(width: 18, height: 18)
                img.isTemplate = true
                button.image = img
            } else {
                button.title = "OA"
            }
            button.toolTip = OneAgentL10n.string("tray.tooltip", localeIdentifier: locale)
        }
        self.statusItem = item
        rebuildStatusMenu(locale: locale)
    }

    private func rebuildStatusMenu(locale: String?) {
        guard let item = statusItem else { return }
        let menu = NSMenu()
        let show = NSMenuItem(
            title: OneAgentL10n.string("tray.show_workbench", localeIdentifier: locale),
            action: #selector(openOrFocusMainWindow),
            keyEquivalent: "o"
        )
        show.keyEquivalentModifierMask = [.command, .shift]
        show.target = self
        menu.addItem(show)

        let settings = NSMenuItem(
            title: OneAgentL10n.string("menu.app.settings", localeIdentifier: locale),
            action: #selector(openSettings),
            keyEquivalent: ","
        )
        settings.target = self
        menu.addItem(settings)

        menu.addItem(.separator())
        let quit = NSMenuItem(
            title: OneAgentL10n.string("menu.app.quit", localeIdentifier: locale),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        menu.addItem(quit)
        let quitComplete = NSMenuItem(
            title: OneAgentL10n.string("menu.app.quit_complete", localeIdentifier: locale),
            action: #selector(quitCompletely),
            keyEquivalent: ""
        )
        quitComplete.target = self
        menu.addItem(quitComplete)
        item.menu = menu
    }

    // MARK: - Automated Screenshot Capture + Live RSS Measurement

    private func captureWindowScreenshot(to outputPath: String) {
        guard let win = mainWindow, let rootView = win.contentView?.superview ?? win.contentView else {
            exitCleanly(code: 1)
            return
        }
        rootView.layoutSubtreeIfNeeded()
        win.displayIfNeeded()

        let bounds = rootView.bounds
        guard let rep = rootView.bitmapImageRepForCachingDisplay(in: bounds) else {
            fputs("[oneagent-native] failed to allocate bitmap rep\n", stderr)
            exitCleanly(code: 1)
            return
        }
        rootView.cacheDisplay(in: bounds, to: rep)

        // SwiftTerm's CoreGraphics glyph alignment uses the local CGContext CTM; when captured
        // indirectly via ancestor `rootView.cacheDisplay`, offset descendants can shift or clip.
        // Re-composite each visible LocalProcessTerminalView from its own (0,0) bounds into `rep`.
        compositeTerminalSubviews(from: rootView, rootBounds: bounds, into: rep)

        guard let png = rep.representation(using: .png, properties: [:]) else {
            fputs("[oneagent-native] PNG encoding failed\n", stderr)
            exitCleanly(code: 1)
            return
        }

        let rssKB = currentProcessRSSKilobytes()
        let conn = store?.connectionState.rawValue ?? "unknown"
        do {
            let outURL = URL(fileURLWithPath: outputPath)
            try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try png.write(to: outURL, options: .atomic)
            fputs(
                "[oneagent-native] screenshot saved: \(outputPath) (\(png.count) bytes, \(rep.pixelsWide)x\(rep.pixelsHigh), conn=\(conn), rss=\(rssKB) KB)\n",
                stderr
            )
            exitCleanly(code: 0)
        } catch {
            fputs("[oneagent-native] write screenshot failed: \(error.localizedDescription)\n", stderr)
            exitCleanly(code: 1)
        }
    }

    private func compositeTerminalSubviews(from rootView: NSView, rootBounds: NSRect, into targetRep: NSBitmapImageRep) {
        var terminals: [NSView] = []
        func collect(_ v: NSView) {
            if !v.isHidden && v.alphaValue > 0 && String(describing: type(of: v)) == "LocalProcessTerminalView" {
                terminals.append(v)
                return
            }
            for sub in v.subviews {
                collect(sub)
            }
        }
        collect(rootView)
        guard !terminals.isEmpty, let ctx = NSGraphicsContext(bitmapImageRep: targetRep) else { return }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        for tv in terminals {
            guard tv.bounds.width > 1 && tv.bounds.height > 1,
                  let subRep = tv.bitmapImageRepForCachingDisplay(in: tv.bounds)
            else { continue }
            tv.cacheDisplay(in: tv.bounds, to: subRep)
            let destRect = tv.convert(tv.bounds, to: rootView)
            subRep.draw(in: destRect, from: .zero, operation: .sourceOver, fraction: 1.0, respectFlipped: true, hints: nil)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func currentProcessRSSKilobytes() -> Int {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-o", "rss=", "-p", "\(getpid())"]
        let pipe = Pipe()
        p.standardOutput = pipe
        do {
            try p.run()
            p.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "0"
            return Int(str) ?? 0
        } catch {
            return 0
        }
    }

    private func exitCleanly(code: Int32) {
        store?.stop()
        launcher?.stop()
        exit(code)
    }
}

@main
struct OneAgentNativeEntry {
    static func main() {
        let launchStart = DispatchTime.now().uptimeNanoseconds
        let opts = AppLaunchOptions.parse(CommandLine.arguments)

        // Single-instance guard (normal launches only; --screenshot uses isolated data dirs).
        var instanceGuard: SingleInstanceGuard?
        if opts.screenshotPath == nil {
            let dataDirURL: URL
            if let explicit = opts.dataDirPath, !explicit.isEmpty {
                dataDirURL = URL(fileURLWithPath: explicit, isDirectory: true)
            } else {
                dataDirURL = RuntimePaths.defaultMacOSPaths().dataDir
            }
            let paths = RuntimePaths(dataDir: dataDirURL)
            let lockURL = paths.runDir.appendingPathComponent("oneagent-gui.lock")
            let guardObj = SingleInstanceGuard(lockURL: lockURL)
            let bundleID = Bundle.main.bundleIdentifier ?? "ai.oneagent.client"
            let peer = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first(where: { $0.processIdentifier != getpid() && !$0.isTerminated })
            // The per-session lock file is authoritative. A peer in another login
            // session has a different lock path and must not block this session.
            if guardObj == nil {
                DistributedNotificationCenter.default().postNotificationName(
                    SingleInstanceGuard.activationNotificationName,
                    object: nil,
                    userInfo: nil,
                    deliverImmediately: true
                )
                peer?.unhide()
                peer?.activate(options: [.activateAllWindows])
                exit(0)
            }
            instanceGuard = guardObj
        }

        let app = NSApplication.shared
        app.setActivationPolicy(opts.screenshotPath != nil ? .accessory : .regular)
        let delegate = PureNativeAppDelegate(options: opts, launchStartNanos: launchStart)
        app.delegate = delegate
        if let instanceGuard {
            withExtendedLifetime(instanceGuard) {
                app.run()
            }
        } else {
            app.run()
        }
    }
}
