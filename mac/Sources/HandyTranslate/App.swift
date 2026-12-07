import AppKit
import SwiftUI

@main
struct HandyTranslate {
    @MainActor
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        let application = NSApplication.shared
        // An update starts the new version with --updated, and --background to stay in the menu bar.
        let relaunched = !arguments.isEmpty && arguments.allSatisfy { $0 == "--updated" || $0 == "--background" }
        if !arguments.isEmpty && !relaunched {
            application.setActivationPolicy(.prohibited)
            Task { @MainActor in
                do {
                    switch arguments.first {
                    case "--self-test": try await Checks.selfTest()
                    case "--interaction-test": try await Checks.interactionTest()
                    // Extra arguments are allowed for AppKit defaults, e.g. -AppleShowScrollBars Always.
                    case "--render-ui" where arguments.count >= 2:
                        try await UIRenders.render(URL(fileURLWithPath: arguments[1], isDirectory: true))
                    case "--smoke": try await Checks.smoke()
                    case "--bench-stream": try await Checks.benchStream(arguments.dropFirst().first)
                    case "--bench-sse-server": try await Checks.benchSSEServer()
                    case "--invariant-test": try await Checks.invariantTest()
                    default: throw MessageError("用法：HandyTranslate [--self-test | --interaction-test | --render-ui <目录> | --smoke | --invariant-test | --bench-stream [URL]]")
                    }
                    exit(EXIT_SUCCESS)
                } catch {
                    FileHandle.standardError.write(Data(("失败：" + error.localizedDescription + "\n").utf8))
                    exit(EXIT_FAILURE)
                }
            }
            application.run()
        } else {
            application.setActivationPolicy(.accessory)
            let delegate = DesktopApp(updated: arguments.contains("--updated"), background: arguments.contains("--background"))
            application.delegate = delegate
            withExtendedLifetime(delegate) { application.run() }
        }
    }
}

@MainActor
final class DesktopApp: NSObject, NSApplicationDelegate {
    let model: Workspace
    private(set) var mainWindow: NSWindow?
    private var settingsWindow: NSWindow?
    private var historyWindow: NSWindow?
    private var statusItem: NSStatusItem?
    private var hotkeys: Hotkeys?
    private var keyMonitor: Any?
    private let integrate: Bool
    private let startupError: String
    private let updated: Bool
    private let background: Bool
    private var updateTimer: Timer?
    static let updateInterval: TimeInterval = 6 * 3600
    /// Installs the downloaded disk image and starts the new version (in the menu bar when background is set).
    /// Checks replace it.
    var launchInstaller: (_ image: URL, _ version: [Int], _ background: Bool) throws -> Void = { image, version, background in
        try Updater.install(image: image, version: version)
        try Updater.relaunch(background: background)
        NSApp.terminate(nil)
    }

    init(store: DataStore? = .standard, integrate: Bool = true, updated: Bool = false, background: Bool = false,
         updates: UpdateState? = nil) {
        let settings: Settings
        let error: String
        do {
            settings = try store?.read("settings.json", fallback: Settings()) ?? Settings()
            error = ""
        } catch let failure {
            settings = Settings()
            error = "读取设置失败：" + failure.localizedDescription
        }
        model = Workspace(settings: settings, store: store, updates: updates)
        self.integrate = integrate
        self.updated = updated
        self.background = background
        startupError = error
        super.init()
        model.status = error
    }

    func applicationDidFinishLaunching(_ notification: Notification) { start() }

    func start() {
        if !startupError.isEmpty {
            let alert = NSAlert()
            alert.messageText = "启动失败"
            alert.informativeText = startupError
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        NSApp.mainMenu = makeMainMenu()
        model.showMain = { [weak self] in self?.showMain() }
        model.hideMain = { [weak self] in self?.mainWindow?.orderOut(nil) }
        model.showHistory = { [weak self] in self?.showHistory() }
        model.showSettings = { [weak self] in self?.showSettings() }
        model.pinWindow = { [weak self] pinned in self?.mainWindow?.level = pinned ? .floating : .normal }
        model.applyShortcuts = { [weak self] in self?.registerShortcuts(report: true) }
        model.installUpdate = { [weak self] in self?.installUpdate(background: false) }
        model.pauseShortcuts = { [weak self] paused in
            guard let self else { return }
            if paused { self.hotkeys?.stop(); self.hotkeys = nil } else { self.registerShortcuts(report: false) }
        }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem?.button?.image = MenuBarIcon.make()
        statusItem?.button?.toolTip = "随手译"
        statusItem?.menu = makeStatusMenu()

        registerShortcuts(report: model.status.isEmpty)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            if event.keyCode == 53 {
                if event.window === self.mainWindow { self.model.cancelOrHide(); return nil }
                if event.window === self.historyWindow || event.window === self.settingsWindow {
                    event.window?.close()
                    return nil
                }
            }
            if event.window === self.mainWindow, (event.keyCode == 36 || event.keyCode == 76),
               event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command) {
                self.model.translate()
                return nil
            }
            return event
        }
        if updated && model.status.isEmpty { model.status = "已更新到 " + Updater.text(model.updates.current) }
        if integrate {
            model.updates.updater.removeOld(current: model.updates.current)
            updateTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateTick() }
            }
        }
        if !background { showMain() }
    }

    /// With automatic updates on, checks GitHub every few hours, and installs a downloaded update once no window is
    /// open and nothing is running; the new version starts in the menu bar.
    func updateTick(now: Date = Date()) {
        let updates = model.updates
        guard model.settings.AutoUpdate else { return }
        if updates.phase == .ready {
            if canInstallQuietly { installUpdate(background: true) }
        } else if !updates.busy, updates.lastChecked.map({ now.timeIntervalSince($0) >= Self.updateInterval }) ?? true {
            updates.check()
        }
    }

    var canInstallQuietly: Bool {
        ![mainWindow, settingsWindow, historyWindow].contains { $0?.isVisible == true } && !model.busy && model.speaking == nil
    }

    func installUpdate(background: Bool) {
        let updates = model.updates
        guard updates.phase == .ready, let image = updates.image, let release = updates.release else { return }
        do { try launchInstaller(image, release.version, background) }
        catch { updates.installFailed(error.localizedDescription) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        model.cancelForQuit()
        model.releaseUnusedKeys()
        finish()
    }

    func finish() {
        updateTimer?.invalidate()
        updateTimer = nil
        hotkeys?.stop()
        model.stopSpeaking()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
        for window in [mainWindow, settingsWindow, historyWindow] { window?.orderOut(nil) }
    }

    @objc func showMain() {
        if mainWindow == nil {
            mainWindow = window("随手译", size: CGSize(width: 820, height: 660),
                                minimum: CGSize(width: 520, height: 460), root: MainView(app: model))
            mainWindow?.level = model.pinned ? .floating : .normal
        }
        show(mainWindow)
        model.focusRequest = UUID()
    }

    @objc func showHistory() {
        model.loadHistory()
        let created = historyWindow?.isVisible != true
        if created {
            historyWindow = window("历史与收藏 · 随手译", size: CGSize(width: 920, height: 620),
                                   minimum: CGSize(width: 640, height: 420),
                                   root: HistoryView(app: model, fixture: false, close: { [weak self] in
                                       self?.historyWindow?.close()
                                   }))
        }
        show(historyWindow, clearFocus: created)
    }

    @objc func showSettings() {
        let created = settingsWindow?.isVisible != true
        if created {
            settingsWindow = window("设置 · 随手译", size: CGSize(width: 860, height: 720),
                                    minimum: CGSize(width: 660, height: 480),
                                    root: SettingsView(app: model, close: { [weak self] in
                                        self?.settingsWindow?.close()
                                    }))
        }
        show(settingsWindow, clearFocus: created)
    }

    private func window<Content: View>(_ title: String, size: CGSize, minimum: CGSize, root: Content) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        // An empty compact toolbar gives the native unified title bar, with the
        // window buttons centered in a row tall enough for the app's own controls.
        window.toolbar = NSToolbar(identifier: "HandyTranslate.TitleBar")
        window.toolbarStyle = .unifiedCompact
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.contentMinSize = minimum
        let chrome = WindowChrome(window)
        window.contentView = NSHostingView(rootView: root.environment(\.windowChrome, chrome).ignoresSafeArea())
        window.center()
        return window
    }

    /// With keyboard navigation turned on, a new window would open with its first button focused and
    /// ringed; clearFocus leaves nothing focused until the user presses Tab.
    private func show(_ window: NSWindow?, clearFocus: Bool = false) {
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        if clearFocus { DispatchQueue.main.async { [weak window] in window?.makeFirstResponder(nil) } }
    }

    /// Registers the shortcuts in the current settings, replacing any registered before.
    private func registerShortcuts(report: Bool) {
        statusItem?.menu = makeStatusMenu()
        guard integrate else { return }
        hotkeys?.stop()
        hotkeys = Hotkeys(model.settings.Shortcuts) { [weak self] key in self?.handle(key) }
        model.conflicts = hotkeys?.conflicts ?? []
        if report, !model.conflicts.isEmpty {
            let keys = Shortcut.allCases.filter { model.conflicts.contains($0) }
            model.status = "快捷键被占用：" + keys.map { model.settings.Shortcuts.label($0) }.joined(separator: "、")
        }
    }

    private func handle(_ key: Shortcut) {
        guard !model.busy else { model.status = "请等待当前任务完成"; return }
        switch key {
        case .selection: model.selection()
        case .capture: model.capture(translate: true)
        case .input: showMain(); model.clear()
        case .captureOCR: model.capture(translate: false)
        case .clipboard: showMain(); model.clipboard()
        }
    }

    @objc private func menuShortcut(_ sender: NSMenuItem) {
        if let key = Shortcut(rawValue: UInt32(sender.tag)) { handle(key) }
    }

    private func makeStatusMenu() -> NSMenu {
        let menu = NSMenu()
        for key in Shortcut.allCases {
            let item = NSMenuItem(title: key.title, action: #selector(menuShortcut(_:)), keyEquivalent: "")
            let label = model.settings.Shortcuts.label(key)
            item.attributedTitle = NSAttributedString(string: label.isEmpty ? key.title : key.title + "    " + label)
            item.tag = Int(key.rawValue)
            item.target = self
            menu.addItem(item)
        }
        menu.addItem(.separator())
        append("显示随手译", #selector(showMain), to: menu)
        append("历史与收藏", #selector(showHistory), to: menu)
        append("设置…", #selector(showSettings), to: menu)
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出随手译", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        return menu
    }

    private func makeMainMenu() -> NSMenu {
        let menu = NSMenu()
        let app = NSMenuItem()
        let appMenu = NSMenu()
        append("设置…", #selector(showSettings), to: appMenu, key: ",")
        appMenu.addItem(withTitle: "退出随手译", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        app.submenu = appMenu
        menu.addItem(app)
        let edit = NSMenuItem()
        let edits = NSMenu(title: "编辑")
        for (title, selector, key) in [
            ("撤销", "undo:", "z"), ("剪切", "cut:", "x"), ("复制", "copy:", "c"),
            ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")
        ] {
            edits.addItem(withTitle: title, action: Selector(selector), keyEquivalent: key)
        }
        edit.submenu = edits
        menu.addItem(edit)
        return menu
    }

    private func append(_ title: String, _ action: Selector, to menu: NSMenu, key: String = "") {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        menu.addItem(item)
    }
}
