import AppKit
import HubCore

@main
enum Main {
    static func main() {
        let app = NSApplication.shared, delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let store = Store()
    let hotKey = HotKey()
    lazy var panel = PanelController(store: store, app: self)
    lazy var settings = SettingsWindow(app: self)
    private(set) var clips: ClipWatcher!
    private var item: NSStatusItem!

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Lantern.mark()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        // Text shortcuts such as Cmd+C only work in windows if a menu holds them.
        NSApp.mainMenu = Self.editMenu()

        hotKey.pressed = { [weak self] at in self?.panel.toggle(pressed: at) }
        hotKey.set(Preferences.shortcut)
        clips = ClipWatcher(excluded: Set(Preferences.excludedApps), front: NSWorkspace.shared.frontmostApplication?.bundleIdentifier) { [store] text, app in store.keepClip(text, app) }
        // A self-test never reads the real clipboard.
        if Preferences.keepsClipboard, !SelfTest.asked { clips.start() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let id = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated { if Preferences.keepsClipboard, !SelfTest.asked { self?.clips.cameToFront(id) } }
        }
        store.start()
        panel.warmUp()
        if let clash = hotKey.clash { HUD.show(clash, symbol: "exclamationmark.triangle", seconds: 5) }
        SelfTest.runIfAsked(self)
    }

    /// From the bookmark in a browser.
    func application(_ application: NSApplication, open urls: [URL]) {
        for link in urls.prefix(1) { if let url = PageFetcher.asked(link) { save(url) } else { HUD.show("That link doesn’t name a web page to save", symbol: "exclamationmark.triangle", seconds: 4) } }
    }
    private var saving: Set<String> = []
    func save(_ url: URL) {
        let key = Article.key(url.absoluteString)
        guard saving.insert(key).inserted else { return }
        HUD.show("Saving \(url.host() ?? "the page")…", symbol: "arrow.down.circle", seconds: 20)
        Task {
            defer { saving.remove(key) }
            do {
                guard case .article(let a) = try await store.ask(.saveArticle(url: url.absoluteString, by: "me"), timeout: 60) else { return }
                if let why = a.incomplete, a.isNew { HUD.show("Saved the link only. \(why)", symbol: "exclamationmark.triangle", seconds: 5) } else { HUD.show(a.isNew ? "Saved to Reading" : "Already in Reading", symbol: "checkmark.circle") }
            } catch { HUD.show("\(error)", symbol: "exclamationmark.triangle", seconds: 4) }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector, _ key: String = "") { menu.addItem(withTitle: title, action: action, keyEquivalent: key).target = self }
        add("Open Launcher (\(hotKey.shortcut.text))", #selector(openPanel))
        add("Open Window", #selector(openWindow))
        add("Settings…", #selector(openSettings), ",")
        menu.addItem(.separator())
        let state = menu.addItem(withTitle: store.helperIsUp ? "Background helper is running" : "Background helper is stopped. Search still works.", action: nil, keyEquivalent: "")
        state.isEnabled = false
        if let clash = hotKey.clash { menu.addItem(withTitle: clash, action: nil, keyEquivalent: "").isEnabled = false }
        menu.addItem(.separator())
        add("Quit Lantern", #selector(quit), "q")
    }
    @objc func openPanel() { panel.show() }
    @objc func openSettings() { settings.show() }
    @objc func openWindow() { if let home = Lantern.home { NSWorkspace.shared.openApplication(at: home, configuration: .init()) } }
    /// Both halves go. The window still saves what was typed, or asks.
    @objc func quit() { NSRunningApplication.runningApplications(withBundleIdentifier: Lantern.window).forEach { $0.terminate() }; NSApp.terminate(nil) }

    private static func editMenu() -> NSMenu {
        let bar = NSMenu(), holder = NSMenuItem(), edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        holder.submenu = edit
        bar.addItem(holder)
        return bar
    }
}

enum Preferences {
    private static var d: UserDefaults { .standard }
    static var shortcut: Shortcut {
        get { d.data(forKey: "shortcut").flatMap { try? JSONDecoder().decode(Shortcut.self, from: $0) } ?? .standard }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "shortcut") }
    }
    static var folders: [URL] {
        get {
            let home = FileManager.default.homeDirectoryForCurrentUser
            return (d.stringArray(forKey: "folders") ?? ["Documents", "Downloads", "Desktop"].map { home.appending(path: $0).path }).map { URL(filePath: $0) }
        }
        set { d.set(newValue.map(\.path), forKey: "folders") }
    }
    static var excludedApps: [String] {
        get { d.stringArray(forKey: "excludedApps") ?? ClipRules.passwordApps }
        set { d.set(newValue, forKey: "excludedApps") }
    }
    static var keepsClipboard: Bool {
        get { d.object(forKey: "keepsClipboard") as? Bool ?? true }
        set { d.set(newValue, forKey: "keepsClipboard") }
    }
}
