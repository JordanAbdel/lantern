import AppKit
import HubCore
import SwiftUI

@main
enum Main {
    static func main() {
        let app = NSApplication.shared, delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(SelfTest.asked ? .accessory : .regular)
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    let model = TaskModel()
    private(set) var window: HubWindow!

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = menu()
        window = HubWindow(model)
        model.start()
        if SelfTest.asked { SelfTest.run(self) } else {
            window.setFrameAutosaveName("main")
            window.makeKeyAndOrderFront(nil)
            NSApp.activate()
            Lantern.openLauncher()
        }
    }
    /// Whatever was typed in the last second is saved before Hub goes.
    func applicationShouldTerminate(_ app: NSApplication) -> NSApplication.TerminateReply {
        guard model.hasLoose || model.composer != nil else { return .terminateNow }
        Task {
            var go = await model.saveEverything()
            if !go, !SelfTest.asked {
                let a = NSAlert()
                (a.messageText, a.informativeText) = ("Some of your writing isn’t saved", "\(model.looseReason) If you quit now, what you typed last is lost.")
                a.addButton(withTitle: "Keep Lantern open"); a.addButton(withTitle: "Quit anyway")
                go = a.runModal() == .alertSecondButtonReturn
            } else { go = true }
            app.reply(toApplicationShouldTerminate: go)
        }
        return .terminateLater
    }
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool { window.makeKeyAndOrderFront(nil); return true }

    private func menu() -> NSMenu {
        let bar = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) { let m = NSMenu(title: title), i = NSMenuItem(); m.items = items; i.submenu = m; bar.addItem(i) }
        func item(_ title: String, _ action: Selector, _ key: String = "", _ flags: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            (i.keyEquivalentModifierMask, i.target) = (flags, target)
            return i
        }
        add("Lantern", [item("About Lantern", #selector(NSApplication.orderFrontStandardAboutPanel(_:))), .separator(), { let i = item("Settings…", #selector(run(_:)), ",", target: self); i.representedObject = Command.settings.rawValue; return i }(), .separator(), item("Hide Hub", #selector(NSApplication.hide(_:)), "h"),
                    item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]), item("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(), item("Quit Lantern", #selector(NSApplication.terminate(_:)), "q")])
        add("Edit", [item("Undo", #selector(undo), "z", target: self), item("Redo", #selector(redo), "z", [.command, .shift], target: self), .separator(),
                     item("Cut", #selector(NSText.cut(_:)), "x"), item("Copy", #selector(NSText.copy(_:)), "c"), item("Paste", #selector(NSText.paste(_:)), "v"), item("Select All", #selector(NSText.selectAll(_:)), "a")])
        add("File", [Command.newIssue, .newFromTemplate, .saveArticle].map { c in let i = item(c.title, #selector(run(_:)), target: self); i.representedObject = c.rawValue; return i })
        add("Issue", Command.allCases.filter(\.needsIssue).map { c in let i = item(c.title, #selector(run(_:)), target: self); i.representedObject = c.rawValue; return i })
        add("View", Command.allCases.filter { $0.group == .view }.map { c in let i = item(c.title, #selector(run(_:)), target: self); i.representedObject = c.rawValue; return i })
        add("Project", Command.allCases.filter { $0.group == .project }.map { c in let i = item(c.title, #selector(run(_:)), target: self); i.representedObject = c.rawValue; return i })
        add("Go", Command.allCases.filter { $0.group == .go }.map { c in let i = item(c.title, #selector(run(_:)), target: self); i.representedObject = c.rawValue; return i })
        let windows = [item("Minimise", #selector(NSWindow.performMiniaturize(_:)), "m"), item("Zoom", #selector(NSWindow.performZoom(_:))), item("Close", #selector(NSWindow.performClose(_:)), "w")]
        add("Window", windows)
        add("Help", [{ let i = item("Shortcuts", #selector(run(_:)), target: self); i.representedObject = Command.help.rawValue; return i }()])
        return bar
    }
    @objc private func run(_ item: NSMenuItem) { if let c = (item.representedObject as? String).flatMap(Command.init) { window.makeKeyAndOrderFront(nil); model.perform(c) } }
    /// While typing, undo belongs to the text.
    @objc private func undo() { if window.isTyping { (window.firstResponder as? NSText)?.undoManager?.undo() } else { model.perform(.undo) } }
    @objc private func redo() { if window.isTyping { (window.firstResponder as? NSText)?.undoManager?.redo() } else { model.perform(.redo) } }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let c = (item.representedObject as? String).flatMap(Command.init) else { return true }
        if model.shell.space != .tasks, model.composer == nil, !c.worksAnywhere { return false }
        guard c.needsIssue else { return true }
        return !model.targets.isEmpty && model.palette == nil
    }
}

/// Sees every key before anything else does.
final class HubWindow: NSWindow {
    private let model: TaskModel
    private var keys = Command.map

    init(_ model: TaskModel) {
        self.model = model
        super.init(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        title = "Lantern"
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isReleasedWhenClosed = false
        backgroundColor = Theme.backdrop
        contentMinSize = NSSize(width: 820, height: 480)
        let host = NSHostingController(rootView: RootView(shell: model.shell, model: model))
        // Only the user sizes the window. A long page once stretched it.
        host.sizingOptions = []
        contentViewController = host
        setContentSize(NSSize(width: 1180, height: 760))
        center()
        // The next key belongs to the list at once, not to a text box that's on its way out.
        model.focusList = { [weak self] in self?.focusList() }
        model.blur = { [weak self] in self?.makeFirstResponder(nil) }
        model.paletteOpens = { [weak self] in self?.before = self?.firstResponder as? EditorText }
        model.paletteClosed = { [weak self] in
            guard let self else { return }
            // Back to the text that was being written, if a picker was opened from it.
            if let text = before, text.window === self { let at = text.selectedRange(); makeFirstResponder(text); text.setSelectedRange(at) } else { focusList() }
            before = nil
        }
        model.placeCaret = { [weak self] in self?.placeCaret() }
    }

    private weak var before: EditorText?
    private func focusList() {
        if model.composer != nil { model.focus = "title" } else if model.shell.space != .tasks { makeFirstResponder(model.shell.space == .reading && model.reading.open != nil ? model.reading.reader : nil) } else { makeFirstResponder(model.doc == nil && model.page.isIssues ? model.board == nil ? IssueListController.shared?.table : BoardController.shared?.canvas : nil) }
    }

    private func placeCaret() {
        guard let p = model.palette, !p.caretPlaced, let text = firstResponder as? NSTextView else { return }
        p.caretPlaced = true
        text.setSelectedRange(NSRange(location: (text.string as NSString).length, length: 0))
    }

    /// An article on screen is text, but not for typing in.
    var isTyping: Bool { firstResponder is NSText && !(firstResponder is ReaderText) }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handle(event) { return }
        // A quick press leaves the preview open. Holding it shows it only for as long.
        if event.type == .keyUp, event.hubKey == "space", let since = model.peeksSince, event.timestamp - since > 0.3 { model.peeksSince = nil }
        super.sendEvent(event)
    }
    /// Keys held with Command come here first, so Cmd+. never reaches the system as Cancel.
    override func performKeyEquivalent(with event: NSEvent) -> Bool { event.type == .keyDown && handle(event) || super.performKeyEquivalent(with: event) }

    private func handle(_ event: NSEvent) -> Bool {
        guard attachedSheet == nil, let key = event.hubKey else { return false }
        // Typing Japanese and similar uses Return and the arrows for itself.
        if (firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        if let p = model.palette {
            switch key {
            case "down", "ctrl+n": p.move(1)
            case "up", "ctrl+p": p.move(-1)
            case "return": model.choose()
            case "shift+return": model.toggleChoice()
            case "esc", "cmd+k": model.palette = nil
            case "cmd+.": model.perform(.copyID)
            default:
                placeCaret()
                // Letters typed before the text box is ready.
                guard !isTyping, event.modifierFlags.isDisjoint(with: [.command, .control]), let c = event.characters, let u = c.unicodeScalars.first, u.value >= 32, u.value != 127, !(0xF700...0xF8FF).contains(u.value) else { return false }
                p.query += c
            }
            return true
        }
        if key == "esc", model.cancelDrag?() == true { return true }
        if model.showsHelp { if key == "esc" || key == "?" { model.showsHelp = false; return true }; return !key.contains("cmd+") }
        if let c = model.composer {
            if c.asks {
                switch key {
                case "return", "cmd+return": model.saveAsDraft()
                case "esc": c.asks = false; model.focus = "title"
                case "cmd+delete": model.discardComposer()
                default: return !key.contains("cmd+")
                }
                return true
            }
            if key == "esc" { model.leaveComposer(); return true }
        }
        if model.showsDisplay, model.shell.space == .tasks, model.doc == nil, model.composer == nil {
            switch key {
            case "down", "j": model.displayRow = min(model.displayRow + 1, DisplayRow.all.count - 1); return true
            case "up", "k": model.displayRow = max(model.displayRow - 1, 0); return true
            case "left": model.turn(-1); return true
            case "right", "return", "space": model.turn(1); return true
            case "esc", "shift+v": model.showsDisplay = false; return true
            default: if !key.contains("cmd+") { return true }
            }
        }
        let editor = firstResponder as? EditorText
        if let editor {
            if key == "esc" { makeFirstResponder(nil); return true }
            if key == "cmd+return" { editor.submit(); return true }
            if key == "shift+cmd+return", model.composer != nil { model.perform(.submitMore); return true }
            if !event.isARepeat, editor.format(key) { return true }
        } else if model.focus != nil, !isTyping, event.modifierFlags.isDisjoint(with: [.command, .control]), let c = event.characters, let u = c.unicodeScalars.first, u.value >= 32, u.value != 127, !(0xF700...0xF8FF).contains(u.value) {
            // Typed before the text box was ready.
            model.early += c
            return true
        }
        // From the box that finds titles, back to the list. Words stay until Esc.
        if isTyping, editor == nil, model.shell.space == .tasks, model.find != nil, model.doc == nil {
            if key == "esc" { model.closeFind(); return true }
            if ["return", "down"].contains(key) { focusList(); return true }
        }
        // The box that finds words in an article looks after its own keys.
        if model.shell.space == .reading, model.composer == nil, isTyping, editor == nil { return false }
        if model.shell.space != .tasks, model.composer == nil, !isTyping, !keys.isWaiting(at: event.timestamp), model.reading.press(key, isRepeat: event.isARepeat) { return true }
        switch keys.press(key, at: event.timestamp, typing: isTyping) {
        case .none: return false
        case .wait: return true
        case .run(let c):
            // A text box keeps its own Cmd+A, Cmd+Z and arrows.
            if isTyping, !c.worksWhileTyping { return false }
            if event.isARepeat, ![.down, .up, .extendDown, .extendUp, .left, .right].contains(c) { return true }
            model.perform(c)
            return true
        }
    }
}
