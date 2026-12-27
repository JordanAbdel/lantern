import AppKit
import Carbon.HIToolbox
import HubCore
import QuartzCore

/// Takes typing without bringing the launcher forward, so the app behind stays active and can be pasted into.
final class FloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    var keys: (NSEvent) -> Bool = { _ in false }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { keys(event) || super.performKeyEquivalent(with: event) }
}

/// One line in the list, whichever mode it's in.
struct Row: Identifiable, Equatable {
    enum Content: Equatable { case item(LauncherItem), add(NewIssue), save(URL), answer(Calculator.Answer), clip(Clip), snippet(Snippet), action(Int) }
    var id: String, content: Content, title: String, detail = "", trailing = "", symbol: String?, tint = NSColor.secondaryLabelColor, section: String?
}

struct Action { var title: String, symbol: String, keys = "", danger = false, run: () -> Void }

final class PanelController: NSObject, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    enum Mode: Equatable { case search, clipboard, snippets }

    private let store: Store
    private unowned let app: AppDelegate
    let window: FloatingPanel
    let field = NSTextField()
    let table = NSTableView()
    private let scroll = NSScrollView(), modeLabel = NSTextField(labelWithString: ""), status = NSTextField(labelWithString: ""), primary = NSTextField(labelWithString: ""), actionsHint = NSTextField(labelWithString: "Actions  ⌘K")
    private let empty = NSTextField(wrappingLabelWithString: "")
    private(set) var rows: [Row] = []
    private var mode = Mode.search { didSet { modeChanged() } }
    /// Set while the Cmd+K list covers the results.
    private var actions: [Action]?, actionTarget: Row?, savedText = "", savedRow = ""
    private let queue = DispatchQueue(label: "launcher.search", qos: .userInteractive)
    /// What to do once the results for the latest letter are showing.
    private var whenReady: (() -> Void)?
    /// The row to go back to after the actions close.
    private var restore: (generation: Int, id: String)?
    private var adding = false, showings = 0, problem: String?
    private var generation = 0, shownGeneration = 0, textTask: Task<Void, Never>?
    private(set) var lastTimings: [Double] = [], searchTimings: [Double] = [], lastShow = 0.0

    init(store: Store, app: AppDelegate) {
        (self.store, self.app) = (store, app)
        window = FloatingPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 468), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init()
        build()
    }

    // MARK: Layout

    private func build() {
        window.level = .modalPanel
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.animationBehavior = .none
        window.isMovableByWindowBackground = true
        window.delegate = self
        window.keys = { [weak self] in self?.handleKey($0) ?? false }
        window.title = "Lantern"

        let back = NSVisualEffectView()
        back.material = .popover
        back.blendingMode = .behindWindow
        // Blur alone is too pale to read against. Drawn, not a fixed colour, so it follows light and dark.
        let tint = Tint(frame: back.bounds)
        tint.autoresizingMask = [.width, .height]
        back.addSubview(tint)
        back.state = .active
        back.maskImage = Self.rounded(16)
        window.contentView = back

        let glass = NSImageView(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: 17, weight: .medium))!)
        glass.contentTintColor = .secondaryLabelColor
        field.font = .systemFont(ofSize: 21, weight: .regular)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel("Search")
        modeLabel.font = .systemFont(ofSize: 12, weight: .medium)
        modeLabel.textColor = .secondaryLabelColor
        modeLabel.setContentHuggingPriority(.required, for: .horizontal)
        modeLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        let top = NSStackView(views: [glass, field, modeLabel])
        top.spacing = 12
        top.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 20)

        let column = NSTableColumn(identifier: .init("row"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.backgroundColor = .clear
        table.style = .plain
        table.intercellSpacing = .zero
        table.selectionHighlightStyle = .regular
        table.allowsEmptySelection = true
        table.refusesFirstResponder = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(clicked)
        table.setAccessibilityLabel("Results")
        scroll.documentView = table
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: 6, left: 0, bottom: 6, right: 0)

        for label in [status, primary, actionsHint] { label.font = .systemFont(ofSize: 12); label.textColor = .secondaryLabelColor; label.lineBreakMode = .byTruncatingTail }
        primary.font = .systemFont(ofSize: 12, weight: .medium)
        primary.textColor = .labelColor
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let foot = NSStackView(views: [status, NSView(), primary, actionsHint])
        foot.spacing = 18
        foot.edgeInsets = NSEdgeInsets(top: 0, left: 20, bottom: 0, right: 20)

        empty.alignment = .center
        empty.textColor = .secondaryLabelColor
        empty.font = .systemFont(ofSize: 14)

        let (line1, line2) = (NSBox(), NSBox())
        for line in [line1, line2] { line.boxType = .separator }
        for v in [top, line1, scroll, line2, foot, empty] as [NSView] { v.translatesAutoresizingMaskIntoConstraints = false; back.addSubview(v) }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: back.topAnchor), top.leadingAnchor.constraint(equalTo: back.leadingAnchor), top.trailingAnchor.constraint(equalTo: back.trailingAnchor), top.heightAnchor.constraint(equalToConstant: 60),
            line1.topAnchor.constraint(equalTo: top.bottomAnchor), line1.leadingAnchor.constraint(equalTo: back.leadingAnchor), line1.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: line1.bottomAnchor), scroll.leadingAnchor.constraint(equalTo: back.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            line2.topAnchor.constraint(equalTo: scroll.bottomAnchor), line2.leadingAnchor.constraint(equalTo: back.leadingAnchor), line2.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            foot.topAnchor.constraint(equalTo: line2.bottomAnchor), foot.leadingAnchor.constraint(equalTo: back.leadingAnchor), foot.trailingAnchor.constraint(equalTo: back.trailingAnchor),
            foot.bottomAnchor.constraint(equalTo: back.bottomAnchor), foot.heightAnchor.constraint(equalToConstant: 38),
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor), empty.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
        ])
        modeChanged()
        back.layoutSubtreeIfNeeded()
    }

    /// Draws the panel once, unseen, so that the first press is as quick as the rest.
    func warmUp() {
        refresh(now: true)
        window.alphaValue = 0
        window.orderFrontRegardless()
        window.displayIfNeeded()
        CATransaction.flush()
        window.orderOut(nil)
        window.alphaValue = 1
    }

    static func rounded(_ r: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: r * 2 + 1, height: r * 2 + 1), flipped: false) { NSColor.black.set(); NSBezierPath(roundedRect: $0, xRadius: r, yRadius: r).fill(); return true }
        image.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
        image.resizingMode = .stretch
        return image
    }

    // MARK: Showing

    func toggle(pressed: TimeInterval) { window.isVisible ? hide() : show(pressed: pressed) }

    func show(pressed: TimeInterval = GetCurrentEventTime(), mode: Mode = .search) {
        store.refreshFiles()
        showings += 1
        actions = nil
        field.stringValue = ""
        self.mode = mode
        // The screen with the pointer, a little above the middle.
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        if let area = screen?.visibleFrame { window.setFrameOrigin(NSPoint(x: (area.midX - window.frame.width / 2).rounded(), y: (area.minY + area.height * 0.58 - window.frame.height / 2).rounded())) }
        refresh(now: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(field)
        window.displayIfNeeded()
        CATransaction.flush()
        lastShow = (GetCurrentEventTime() - pressed) * 1000
    }

    func hide() {
        textTask?.cancel()
        window.orderOut(nil)
        generation += 1
        // Drawn rows hold pictures, so let them go until next time.
        rows = []
        table.reloadData()
        let index = store.index
        Task.detached { index?.releaseMemory() }
        Store.tidy()
    }
    func windowDidResignKey(_ notification: Notification) { if !SelfTest.running { hide() } }

    private func modeChanged() {
        actions = nil
        modeLabel.stringValue = ["", "Clipboard History", "Snippets"][mode == .search ? 0 : mode == .clipboard ? 1 : 2]
        field.placeholderString = mode == .search ? "Search or type “task” to add one" : mode == .clipboard ? "Search what you’ve copied" : "Search snippets"
    }

    // MARK: Searching

    func controlTextDidChange(_ obj: Notification) { refresh() }

    /// `now` fills the list before returning, for when the panel opens.
    private func refresh(now: Bool = false) {
        generation += 1
        let mine = generation, text = field.stringValue, started = CACurrentMediaTime()
        textTask?.cancel()
        whenReady = nil
        problem = nil
        if let actions {
            let words = text.lowercased()
            show(actions.enumerated().filter { words.isEmpty || $0.element.title.lowercased().contains(words) }.map { n, a in
                Row(id: "action\(n)", content: .action(n), title: a.title, trailing: a.keys, symbol: a.symbol, tint: a.danger ? .systemRed : .secondaryLabelColor, section: nil)
            }, mine)
            return
        }
        switch mode {
        case .clipboard:
            show(read("Clipboard history") { try $0.clips(text) }.map { c in
                Row(id: "clip\(c.id)", content: .clip(c), title: c.text.prefix(300).split(whereSeparator: \.isWhitespace).joined(separator: " "), trailing: Self.ago(c.copied), symbol: "doc.on.clipboard", section: nil)
            }, mine)
        case .snippets:
            show(read("Your snippets") { try $0.snippets() }.filter { text.isEmpty || $0.name.localizedCaseInsensitiveContains(text) || $0.text.localizedCaseInsensitiveContains(text) }.map {
                Row(id: "snippet\($0.id)", content: .snippet($0), title: $0.name, detail: $0.text.prefix(200).split(whereSeparator: \.isWhitespace).joined(separator: " "), symbol: "text.quote", section: nil)
            }, mine)
        case .search:
            let search = store.search
            guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { show(suggestions(), mine); return }
            var lead: [Row] = []
            if let answer = Calculator.answer(text) { lead.append(Row(id: "answer", content: .answer(answer), title: answer.text, detail: text.trimmingCharacters(in: .whitespaces), trailing: "Answer", symbol: "equal.circle.fill", tint: .systemOrange, section: nil)) }
            if let money = Currency.question(text) {
                if let rates = store.rates {
                    let asked = Currency.show(money.amount, money.from)
                    lead += Currency.answers(money, rates).enumerated().map { n, a in Row(id: "money\(n)", content: .answer(a), title: a.text, detail: n == 0 ? asked : "", trailing: n == 0 ? rates.note() : "", symbol: "dollarsign.circle", tint: .systemGreen, section: nil) }
                } else {
                    store.refreshRates(now: true)
                    lead.append(Row(id: "money", content: .answer(.init(text: "", copy: "")), title: "Exchange rates haven’t loaded yet", detail: "Check the internet connection, then type it again", symbol: "wifi.exclamationmark", tint: .systemOrange, section: nil))
                }
                if money.isPlain { show(lead, mine); return }
            }
            if let new = QuickAdd.parse(text) { lead.append(Row(id: "add", content: .add(new), title: new.title, detail: Self.summary(new), trailing: "New task", symbol: "plus.circle.fill", tint: .systemGreen, section: nil)) }
            if let url = PageFetcher.typed(text) { lead.insert(Row(id: "save", content: .save(url), title: "Save \(url.host() ?? "this page") to Reading", detail: url.path == "/" ? "" : url.path, trailing: "Article", symbol: "book.fill", tint: .systemIndigo, section: nil), at: 0) }
            let first = lead
            // A sum has one answer. Files whose names share its digits would only be noise.
            if lead.first?.id == "answer", !text.contains(where: \.isLetter) { show(lead, mine); return }
            queue.async {
                let began = CACurrentMediaTime()
                let found = search.ranked(text, limit: 40)
                let took = (CACurrentMediaTime() - began) * 1000
                DispatchQueue.main.async {
                    self.searchTimings.append(took)
                    guard mine == self.generation else { return }
                    self.show(first + found.map(self.row), mine)
                    // A test counts the time until the rows are really drawn.
                    if SelfTest.running { self.window.displayIfNeeded(); CATransaction.flush() }
                    self.lastTimings.append((CACurrentMediaTime() - started) * 1000)
                    if let next = self.whenReady { self.whenReady = nil; next() }
                    self.searchInText(text, mine)
                }
            }
        }
    }

    /// Matches inside notes come later and only ever go at the end, so nothing the user is looking at moves.
    private func searchInText(_ text: String, _ mine: Int) {
        guard let index = store.index, text.count >= 3 else { return }
        let shown = Set(rows.compactMap { if case .item(let i) = $0.content { i.id } else { nil } })
        textTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let more = await Task.detached { (try? LauncherSearch.inText(text, index: index, not: shown)) ?? [] }.value
            guard let self, mine == self.generation, !more.isEmpty, self.actions == nil else { return }
            let selected = self.table.selectedRow, start = self.rows.count
            self.rows += more.map { var r = self.row($0); r.id = "text:" + r.id; r.section = "In notes"; return r }
            self.table.insertRows(at: IndexSet(start..<self.rows.count))
            if selected < 0 { self.select(0) }
            if selected <= 0, let r = self.restore, r.generation == mine, let n = self.rows.firstIndex(where: { $0.id == r.id }) { self.select(n) }
            self.empty.isHidden = true
        }
    }

    /// An unreadable list must not look like an empty one.
    private func read<T>(_ what: String, _ body: (LocalStore) throws -> [T]) -> [T] {
        do { if let local = store.local { return try body(local) } } catch {}
        problem = "\(what) couldn’t be read. Check that Lantern’s helper is running."
        return []
    }

    private func suggestions() -> [Row] {
        let known = Dictionary(store.search.catalogue.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let often = store.search.usage.favourites.lazy.compactMap { id -> LauncherItem? in
            if let item = known[id] { return item }
            guard id.hasPrefix("file:"), FileManager.default.fileExists(atPath: String(id.dropFirst(5))) else { return nil }
            let path = String(id.dropFirst(5))
            return LauncherItem(id: id, kind: .file, title: (path as NSString).lastPathComponent, detail: ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath, path: path)
        }.prefix(6)
        let commands = LauncherCommand.allCases.compactMap { known["command:" + $0.rawValue] }.filter { c in !often.contains { $0.id == c.id } }
        return often.map { var r = row($0); r.section = "Often used"; return r } + commands.map { var r = row($0); r.section = "Commands"; r.trailing = ""; return r }
    }

    private func row(_ i: LauncherItem) -> Row {
        let looks: (String?, NSColor) = switch i.kind {
        case .command: (Self.commandSymbols[String(i.id.dropFirst(8))] ?? "command", Lantern.amber)
        case .issue: ("circle.dotted", .systemIndigo)
        case .project: ("cube", .systemPurple)
        case .note: ("doc.text", .secondaryLabelColor)
        default: (nil, .secondaryLabelColor)
        }
        let kinds: [LauncherItem.Kind: String] = [.app: "App", .command: "Command", .project: "Project", .issue: "Task", .note: "Note", .file: "File", .folder: "Folder"]
        return Row(id: i.id, content: .item(i), title: i.title, detail: i.kind == .app || i.kind == .command ? "" : i.detail, trailing: kinds[i.kind] ?? "", symbol: looks.0, tint: looks.1, section: nil)
    }
    private static let commandSymbols = ["newTask": "plus.circle", "clipboard": "doc.on.clipboard", "clearClipboard": "trash", "snippets": "text.quote", "newSnippet": "text.badge.plus", "left": "rectangle.lefthalf.filled",
                                         "right": "rectangle.righthalf.filled", "maximise": "rectangle.fill", "centre": "rectangle.center.inset.filled", "openHub": "square.grid.2x2", "reindex": "arrow.clockwise", "settings": "gearshape", "quit": "power"]

    private static func summary(_ n: NewIssue) -> String {
        var parts: [String] = []
        if n.priority != .none { parts.append(n.priority.key.capitalized) }
        parts += n.labels.map { "#" + $0 }
        if let due = n.due.flatMap(Day.init) { parts.append("due " + Self.spoken(due)) }
        if let who = n.assignee { parts.append("@" + who) }
        return parts.isEmpty ? "Press Return to add. You can include !high, #label and a date." : parts.joined(separator: "  ·  ")
    }
    private static func spoken(_ day: Day) -> String {
        day.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).locale(.init(identifier: "en_AU")))
    }
    private static func ago(_ date: Date) -> String { -date.timeIntervalSinceNow < 60 ? "just now" : date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated)) }

    private func show(_ new: [Row], _ mine: Int) {
        rows = new
        shownGeneration = mine
        table.reloadData()
        select(restore.flatMap { r in r.generation == mine ? new.firstIndex { $0.id == r.id } : nil } ?? 0)
        if table.selectedRow <= 0 { table.scroll(NSPoint(x: 0, y: -scroll.contentInsets.top)) }
        empty.isHidden = !new.isEmpty
        empty.stringValue = switch mode {
        case _ where actions != nil: "No matching action"
        case _ where problem != nil: problem!
        case .clipboard: !Preferences.keepsClipboard ? "Clipboard history is turned off in Settings." : ClipWatcher.isBlocked ? "macOS is stopping Lantern from reading the clipboard. Allow it in System Settings, under Privacy & Security." : field.stringValue.isEmpty ? "Nothing copied yet. Text you copy will appear here for 30 days." : "Nothing you’ve copied matches."
        case .snippets: field.stringValue.isEmpty ? "No snippets yet. Add text you use often with the New Snippet command." : "No matching snippets."
        case .search: "No results for “\(field.stringValue)”"
        }
        updateFoot()
    }

    private func select(_ n: Int) {
        guard rows.indices.contains(n) else { table.deselectAll(nil); return }
        table.selectRowIndexes([n], byExtendingSelection: false)
        table.scrollRowToVisible(n)
    }
    private var selected: Row? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil }

    private func updateFoot() {
        status.stringValue = store.helperIsUp ? (store.filesReady ? "" : "Reading file names…") : "Helper stopped: search works, saving doesn’t"
        primary.stringValue = actions != nil ? "Run  ↩" : selected.flatMap { available(for: $0).first }.map { $0.title + "  ↩" } ?? ""
        actionsHint.stringValue = actions == nil ? "Actions  ⌘K" : "Back  esc"
        actionsHint.isHidden = selected == nil && actions == nil
    }

    // MARK: Keys

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let last = rows.count - 1
        switch selector {
        case #selector(NSResponder.moveDown(_:)): select(table.selectedRow >= last ? 0 : table.selectedRow + 1)
        case #selector(NSResponder.moveUp(_:)): select(table.selectedRow <= 0 ? last : table.selectedRow - 1)
        case #selector(NSResponder.scrollPageDown(_:)), #selector(NSResponder.pageDown(_:)): select(min(last, table.selectedRow + 8))
        case #selector(NSResponder.scrollPageUp(_:)), #selector(NSResponder.pageUp(_:)): select(max(0, table.selectedRow - 8))
        case #selector(NSResponder.insertNewline(_:)):
            // Results for the last letter may be a few milliseconds away. Wait for them, so Return never opens something the user hasn't seen.
            if shownGeneration != generation { whenReady = { [weak self] in self?.openSelected() } } else { openSelected() }
        case #selector(NSResponder.cancelOperation(_:)): back()
        case #selector(NSResponder.deleteBackward(_:)) where field.stringValue.isEmpty && (mode != .search || actions != nil): back()
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)): break
        default: return false
        }
        return true
    }

    private func back() {
        if actions != nil { closeActions() } else if !field.stringValue.isEmpty { field.stringValue = ""; refresh() } else if mode != .search { mode = .search; refresh() } else { hide() }
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard window.isVisible, event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock]).contains(.command) else { return false }
        let shift = event.modifierFlags.contains(.shift), key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if key == "k", !shift { actions == nil ? openActions() : closeActions(); return true }
        if key == ",", !shift { hide(); app.settings.show(); return true }
        guard actions == nil else { return false }
        if shownGeneration != generation, !["a", "v", "x", "z"].contains(key), (field.currentEditor()?.selectedRange.length ?? 0) == 0 {
            whenReady = { [weak self] in _ = self?.handleKey(event) }
            return true
        }
        guard let row = selected else { return false }
        let pressed = (shift ? "⇧" : "") + "⌘" + (event.keyCode == 36 ? "↩" : event.keyCode == 51 ? "⌫" : key.uppercased())
        // Cmd+C still copies when some of the search text is selected.
        if pressed == "⌘C", (field.currentEditor()?.selectedRange.length ?? 0) > 0 { return false }
        guard let action = available(for: row).first(where: { $0.keys == pressed }) else { return false }
        action.run()
        return true
    }

    @objc private func clicked() { if table.clickedRow >= 0 { select(table.clickedRow); openSelected() } }

    private func openActions() {
        guard let row = selected else { return }
        savedText = field.stringValue
        savedRow = row.id
        actionTarget = row
        actions = available(for: row)
        field.stringValue = ""
        field.placeholderString = "Actions for \(row.title)"
        refresh()
    }
    private func closeActions() {
        actions = nil
        let text = savedText
        modeChanged()
        field.stringValue = text
        field.currentEditor()?.selectedRange = NSRange(location: (text as NSString).length, length: 0)
        restore = (generation + 1, savedRow)
        refresh()
    }

    private func openSelected() {
        guard let row = selected else { return }
        if case .action(let n) = row.content, let action = actions?[n] { closeActions(); action.run(); return }
        available(for: row).first?.run()
    }

    // MARK: What each row can do. The first action is what Return does.

    private func available(for row: Row) -> [Action] {
        switch row.content {
        case .action: return []
        case .answer(let a) where a.copy.isEmpty: return []
        case .answer(let a):
            return [Action(title: "Copy Answer", symbol: "doc.on.doc") { self.copy(a.copy) }, Action(title: "Paste Answer", symbol: "arrow.turn.down.left", keys: "⌘↩") { self.paste(a.copy) }]
        case .add(let new):
            return [Action(title: "Add Task", symbol: "plus.circle") { self.add(new) }]
        case .save(let url):
            return [Action(title: "Save to Reading", symbol: "book") { self.hide(); self.app.save(url) }, Action(title: "Open in Browser", symbol: "safari", keys: "⌘↩") { self.hide(); self.open(url) }]
        case .clip(let c):
            return [Action(title: "Paste", symbol: "arrow.turn.down.left") { self.paste(c.text) }, Action(title: "Copy", symbol: "doc.on.doc", keys: "⌘C") { self.copy(c.text) },
                    Action(title: "Save as Snippet…", symbol: "text.badge.plus", keys: "⌘S") { self.hide(); self.app.settings.newSnippet(c.text) },
                    Action(title: "Delete from History", symbol: "trash", keys: "⌘⌫", danger: true) { self.perform(.deleteClip(c.id)) },
                    Action(title: "Clear All History…", symbol: "trash.slash", danger: true) { self.clearClipboard() }]
        case .snippet(let s):
            return [Action(title: "Paste", symbol: "arrow.turn.down.left") { self.paste(s.text) }, Action(title: "Copy", symbol: "doc.on.doc", keys: "⌘C") { self.copy(s.text) },
                    Action(title: "Edit…", symbol: "pencil", keys: "⌘E") { self.hide(); self.app.settings.edit(s) }, Action(title: "Delete Snippet", symbol: "trash", keys: "⌘⌫", danger: true) { self.perform(.deleteSnippet(s.name)) }]
        case .item(let i):
            guard let path = i.path else { return [Action(title: "Run", symbol: "play") { self.run(i) }] }
            let url = URL(filePath: path), finder = Action(title: "Show in Finder", symbol: "folder", keys: "⇧⌘F") { self.used(i); NSWorkspace.shared.activateFileViewerSelecting([url]) }
            let copyPath = Action(title: "Copy Path", symbol: "doc.on.doc", keys: "⇧⌘C") { self.copy(path) }
            switch i.kind {
            case .note, .project, .issue:
                let name = url.deletingPathExtension().lastPathComponent
                var list = [Action(title: "Open in Obsidian", symbol: "doc.text") { self.used(i); self.openNote(url) }, Action(title: "Copy Link", symbol: "link", keys: "⌘C") { self.copy("[[\(name)]]") }]
                if i.kind == .issue { list.append(Action(title: "Copy ID", symbol: "number", keys: "⌘I") { self.copy(name) }) }
                return list + [finder, copyPath]
            case .app: return [Action(title: "Open", symbol: "arrow.up.forward.app") { self.used(i); self.open(url) }, finder, copyPath]
            default: return [Action(title: "Open", symbol: "arrow.up.forward.app") { self.used(i); self.open(url) }, finder, copyPath, Action(title: "Copy Name", symbol: "textformat", keys: "⌘C") { self.copy(i.title) }]
            }
        }
    }

    private func used(_ item: LauncherItem) { store.opened(item, field.stringValue); hide() }

    private func open(_ url: URL) {
        NSWorkspace.shared.open(url, configuration: .init()) { _, error in
            guard error != nil else { return }
            DispatchQueue.main.async { HUD.show("Couldn’t open \(url.lastPathComponent)", symbol: "exclamationmark.triangle") }
        }
    }

    private func openNote(_ url: URL) {
        // Obsidian can only open vaults it knows. Until Hub goes live it uses a copy, so fall back to the default editor.
        let list = (try? Data(contentsOf: URL.applicationSupportDirectory.appending(path: "obsidian/obsidian.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let vaults = (list?["vaults"] as? [String: [String: Any]])?.values.compactMap { $0["path"] as? String } ?? []
        var link = URLComponents(string: "obsidian://open")!
        link.queryItems = [URLQueryItem(name: "path", value: url.path)]
        open(vaults.contains { url.path.hasPrefix($0 + "/") } ? link.url! : url)
    }

    private func run(_ item: LauncherItem) {
        guard let command = LauncherCommand(rawValue: String(item.id.dropFirst(8))) else { return }
        store.opened(item, field.stringValue)
        switch command {
        case .newTask: field.stringValue = "task "; field.currentEditor()?.selectedRange = NSRange(location: 5, length: 0); refresh()
        case .clipboard: field.stringValue = ""; mode = .clipboard; refresh()
        case .snippets: field.stringValue = ""; mode = .snippets; refresh()
        case .clearClipboard: clearClipboard()
        case .newSnippet: hide(); app.settings.newSnippet("")
        case .left, .right, .maximise, .centre: hide(); WindowControl.move(command)
        case .openHub:
            hide()
            if let home = Lantern.home { open(home) } else { HUD.show("Lantern isn’t installed yet", symbol: "square.grid.2x2") }
        case .reindex: hide(); Task { do { if case .count(let n) = try await store.ask(.rebuild) { HUD.show("Read \(n) notes", symbol: "checkmark.circle") } } catch { HUD.show("\(error)", symbol: "exclamationmark.triangle", seconds: 4) } }
        case .settings: hide(); app.settings.show()
        case .quit: app.quit()
        }
    }

    private func add(_ new: NewIssue) {
        // A second Return while the first is still being saved would add it twice.
        guard !adding else { return HUD.show("Still saving the last task. Press Return again in a moment", symbol: "clock") }
        adding = true
        let mine = showings
        Task {
            defer { adding = false }
            do {
                guard case .issue(let made) = try await store.ask(.create(new, by: "me")) else { return }
                // The panel may have been closed and opened again since.
                if mine == showings { hide() }
                HUD.show("Added \(made.id)", symbol: "checkmark.circle")
            } catch {
                // The panel stays open with the text still there.
                HUD.show("\(error)", symbol: "exclamationmark.triangle", seconds: 4)
            }
        }
    }

    private func perform(_ request: Request, done: String? = nil) {
        let row = table.selectedRow
        Task {
            do { _ = try await store.ask(request) } catch { HUD.show("\(error)", symbol: "exclamationmark.triangle", seconds: 4); return }
            if let done { HUD.show(done, symbol: "checkmark.circle") }
            refresh()
            select(min(row, rows.count - 1))
        }
    }

    private func clearClipboard() {
        guard let count = try? store.local?.clipCount() else { HUD.show("Clipboard history couldn’t be read, so nothing was deleted", symbol: "exclamationmark.triangle", seconds: 4); return }
        guard count > 0 else { HUD.show("Clipboard history is already empty", symbol: "checkmark.circle"); return }
        let noun = count == 1 ? "item" : "items"
        savedText = field.stringValue
        savedRow = ""
        field.stringValue = ""
        actions = [Action(title: "Keep History", symbol: "arrow.uturn.backward") {},
                   Action(title: "Delete \(count) \(noun). This can’t be undone.", symbol: "trash", danger: true) { self.perform(.clearClips, done: "Clipboard history cleared") }]
        field.placeholderString = "Clear clipboard history?"
        refresh()
    }

    private func copy(_ text: String) {
        put(text)
        hide()
        HUD.show("Copied", symbol: "checkmark.circle")
    }
    private func put(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        app.clips.skip()
    }
    private func paste(_ text: String) {
        put(text)
        hide()
        guard AXIsProcessTrusted() else {
            HUD.show("Copied. Press ⌘V to paste. Pasting for you needs Accessibility permission: see Settings.", symbol: "doc.on.clipboard", seconds: 5)
            return
        }
        // Give the app behind a moment to take the keyboard back.
        Task {
            try? await Task.sleep(for: .milliseconds(80))
            for down in [true, false] {
                let event = CGEvent(keyboardEventSource: CGEventSource(stateID: .combinedSessionState), virtualKey: 9, keyDown: down)
                event?.flags = .maskCommand
                event?.post(tap: .cghidEventTap)
            }
        }
    }

    // MARK: Rows

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    private func startsSection(_ n: Int) -> Bool { rows[n].section != nil && (n == 0 || rows[n - 1].section != rows[n].section) }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { startsSection(row) ? 68 : 42 }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("background"), view = tableView.makeView(withIdentifier: id, owner: nil) as? RowBackground ?? RowBackground()
        view.identifier = id
        view.top = startsSection(row) ? 26 : 0
        view.needsDisplay = true
        return view
    }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell"), view = tableView.makeView(withIdentifier: id, owner: nil) as? RowView ?? RowView()
        view.identifier = id
        view.show(rows[row], section: startsSection(row) ? rows[row].section : nil)
        return view
    }
    func tableViewSelectionDidChange(_ notification: Notification) { updateFoot() }
}

private final class Tint: NSView {
    override func draw(_ dirtyRect: NSRect) { NSColor.windowBackgroundColor.withAlphaComponent(0.82).setFill(); bounds.fill() }
}

final class RowBackground: NSTableRowView {
    var top: CGFloat = 0
    override var isEmphasized: Bool { get { false } set {} }
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 8, y: top, width: bounds.width - 16, height: bounds.height - top), xRadius: 9, yRadius: 9).fill()
    }
}

/// Draws itself: laying out five subviews a row took longer than the search did.
final class RowView: NSView {
    private var row: Row?, section: String?, picture: NSImage?, path: String?
    private static let icons = { let c = NSCache<NSString, NSImage>(); c.countLimit = 200; return c }()
    private static var symbols: [String: NSImage] = [:]
    override var isFlipped: Bool { true }

    func show(_ row: Row, section: String?) {
        (self.row, self.section, path, picture) = (row, section, nil, nil)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel([row.title, row.detail, row.trailing].filter { !$0.isEmpty }.joined(separator: ", "))
        if let symbol = row.symbol { picture = Self.symbol(symbol, row.tint) }
        else if case .item(let item) = row.content, let file = item.path { showIcon(file, isApp: item.kind == .app) }
        needsDisplay = true
    }

    private static func symbol(_ name: String, _ tint: NSColor) -> NSImage? {
        let key = name + tint.description
        if let ready = symbols[key] { return ready }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 16, weight: .regular).applying(.init(paletteColors: [tint])))
        symbols[key] = image
        return image
    }

    private static let cut: NSParagraphStyle = { let p = NSMutableParagraphStyle(); p.lineBreakMode = .byTruncatingMiddle; return p }()
    private static let big = NSFont.systemFont(ofSize: 14), small = NSFont.systemFont(ofSize: 12), strong = NSFont.systemFont(ofSize: 11, weight: .semibold)

    override func draw(_ dirtyRect: NSRect) {
        guard let row else { return }
        let middle = bounds.height - 21
        /// Draws one line and gives back where it ended.
        func line(_ text: String, _ font: NSFont, _ color: NSColor, x: CGFloat, limit: CGFloat, y: CGFloat? = nil) -> CGFloat {
            guard !text.isEmpty, limit > 12 else { return x }
            let s = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: Self.cut]), size = s.size(), w = min(ceil(size.width), limit)
            s.draw(with: NSRect(x: x, y: y ?? (middle - size.height / 2).rounded(), width: w, height: ceil(size.height)), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return x + w
        }
        if let section { _ = line(section, Self.strong, .secondaryLabelColor, x: 20, limit: bounds.width - 40, y: 7) }
        if let picture {
            let fit = min(1, 24 / max(picture.size.width, picture.size.height)), size = NSSize(width: picture.size.width * fit, height: picture.size.height * fit)
            picture.draw(in: NSRect(x: 32 - size.width / 2, y: middle - size.height / 2, width: size.width, height: size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let end = (row.trailing as NSString).size(withAttributes: [.font: Self.small]).width.rounded(.up)
        _ = line(row.trailing, Self.small, .secondaryLabelColor, x: bounds.width - 20 - end, limit: end + 1)
        let right = bounds.width - 20 - end - (end > 0 ? 12 : 0)
        let next = line(row.title, Self.big, row.tint == .systemRed ? .systemRed : .labelColor, x: 56, limit: right - 56)
        _ = line(row.detail, Self.small, .secondaryLabelColor, x: next + 10, limit: right - next - 10)
    }

    /// An icon as macOS gives it holds every size up to 1024 pixels. This keeps the one size that's shown.
    private nonisolated static func small(_ icon: NSImage) -> NSImage {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 48, pixelsHigh: 48, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return icon }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        icon.draw(in: NSRect(x: 0, y: 0, width: 48, height: 48))
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: 24, height: 24))
        image.addRepresentation(rep)
        return image
    }

    /// Icons come from disk, so they're fetched off the main thread and kept.
    private func showIcon(_ file: String, isApp: Bool) {
        let ext = (file as NSString).pathExtension.lowercased(), key = isApp || ext.isEmpty || ext == "app" ? file : "." + ext
        if let ready = Self.icons.object(forKey: key as NSString) { picture = ready; return }
        path = file
        DispatchQueue.global(qos: .userInteractive).async {
            let image = Self.small(NSWorkspace.shared.icon(forFile: file))
            DispatchQueue.main.async { Self.icons.setObject(image, forKey: key as NSString); if self.path == file { self.picture = image; self.needsDisplay = true } }
        }
    }
}
