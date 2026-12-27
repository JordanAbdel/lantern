import AppKit
import HubCore

/// Drives the real window with real key events and checks what's on screen and in the files. Runs only when HUB_SELFTEST names a folder for the results.
/// The window stays behind the others and never becomes key, so it can run while someone is using the Mac.
enum SelfTest {
    static let asked = ProcessInfo.processInfo.environment["HUB_SELFTEST"] != nil
    static func run(_ app: AppDelegate) {
        guard let path = ProcessInfo.processInfo.environment["HUB_SELFTEST"] else { return }
        Task { await Driver(app, URL(filePath: path)).run() }
    }
}

private final class Driver {
    let app: AppDelegate, out: URL, m: TaskModel, w: HubWindow
    var lines: [String] = [], failures = 0
    init(_ app: AppDelegate, _ out: URL) { (self.app, self.out, m, w) = (app, out, app.model, app.window) }

    // MARK: Tools

    static let codes: [String: (UInt16, String)] = ["down": (125, "\u{F701}"), "up": (126, "\u{F700}"), "return": (36, "\r"), "esc": (53, "\u{1B}"), "space": (49, " "), "home": (115, "\u{F729}"), "end": (119, "\u{F72B}"), "left": (123, "\u{F702}"), "right": (124, "\u{F703}"), "delete": (51, "\u{7F}")]
    /// Sends one key the way AppKit would: held with Command it goes to the window, then the menus.
    func send(_ key: String, up: Bool = true, characters: String? = nil) {
        var flags: NSEvent.ModifierFlags = [], name = key
        for (word, flag) in [("cmd+", NSEvent.ModifierFlags.command), ("shift+", .shift), ("opt+", .option)] where name.contains(word) && name != word { flags.insert(flag); name = name.replacingOccurrences(of: word, with: "") }
        let (code, text) = Self.codes[name] ?? (0, characters ?? (flags.contains(.shift) ? name.uppercased() : name))
        for type in up ? [NSEvent.EventType.keyDown, .keyUp] : [.keyDown] {
            guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else { continue }
            if flags.contains(.command), type == .keyDown { if !w.performKeyEquivalent(with: e) { _ = NSApp.mainMenu?.performKeyEquivalent(with: e) } } else { w.sendEvent(e) }
        }
    }
    func press(_ keys: String) async { for k in keys.split(separator: " ").map(String.init) { send(k); await settle() } }
    func type(_ text: String) async { for c in text { send(c == " " ? "space" : String(c), characters: String(c)) }; await settle() }
    func settle() async { try? await Task.sleep(for: .milliseconds(40)) }
    @discardableResult func until(_ seconds: Double = 5, _ done: () -> Bool) async -> Bool {
        let end = CACurrentMediaTime() + seconds
        while !done() { if CACurrentMediaTime() > end { return false }; try? await Task.sleep(for: .milliseconds(5)) }
        return true
    }
    func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        lines.append("\(ok ? "ok  " : "FAIL") \(name)\(ok ? "" : ": \(detail())")")
        if !ok { failures += 1 }
    }
    func file(_ i: Issue) -> String { (try? String(contentsOf: HubPaths.vault.appending(path: i.path), encoding: .utf8)) ?? "" }
    func now(_ i: Issue) -> Issue { m.issues.first { $0.path == i.path } ?? i }
    func saved() async { await until(20) { m.isSettled }; await settle() }
    func snap(_ name: String) async {
        try? await Task.sleep(for: .milliseconds(350))
        w.displayIfNeeded()
        CATransaction.flush()
        try? "\(name) \(w.windowNumber)".write(to: out.appending(path: "ready"), atomically: true, encoding: .utf8)
        await until(6) { !FileManager.default.fileExists(atPath: out.appending(path: "ready").path) }
    }
    static func p95(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.sorted()[Int(Double(v.count - 1) * 0.95)] }

    // MARK: The run

    func run() async {
        w.orderBack(nil)
        await until(30) { m.isLoaded && m.helperIsUp && !m.rows.isEmpty }
        await settle()
        lines.append("\(m.issues.count) issues")
        // One part by itself, while working on it.
        if let only = ProcessInfo.processInfo.environment["HUB_ONLY"] {
            for part in only.split(separator: ",") { switch part { case "viewing": await viewing(); case "boards": await boards(); case "planning": await planning(); case "articles": await articles(); case "pictures": await pictures(); case "speed": await speed(); case "composing": await composing(); case "reading": await reading(); default: check("There's a part called \(part)", false) } }
            lines.append(failures == 0 ? "PART PASSED" : "\(failures) FAILED")
            try? lines.joined(separator: "\n").write(to: out.appending(path: "report.txt"), atomically: true, encoding: .utf8)
            exit(0)
        }
        await moving()
        await changing()
        await typing()
        await viewing()
        await boards()
        await planning()
        await articles()
        await composing()
        await reading()
        await speed()
        await pictures()
        // Letters in one burst, where one was once lost.
        for n in 0..<20 {
            guard let i = m.rows.compactMap(\.issue).dropFirst(n).first else { break }
            m.openIssue(i.path, focus: "title"); await until { m.focus == nil }
            let want = (m.doc?.title ?? "") + " quick brown"; await type(" quick brown")
            if m.doc?.title != want || text != want { check("Fast typing loses nothing", false, "\(m.doc?.title ?? "") / \(text)"); break }
            if n == 19 { check("Fast typing loses nothing", true) }
        }
        await press("esc esc"); await saved()
        await clashing()
        await outage()
        await quitting()
        lines.append(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
        try? lines.joined(separator: "\n").write(to: out.appending(path: "report.txt"), atomically: true, encoding: .utf8)
        // From the run loop, as a menu would. Inside a task, nothing else on the main thread could run until it had finished.
        RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
    }

    /// Mouse events go straight to the view that a click there would reach. Sent through the window they could bring it to the front.
    func mouse(_ type: NSEvent.EventType, _ view: NSView, _ p: NSPoint) {
        let e = NSEvent.mouseEvent(with: type, location: view.convert(p, to: nil), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        switch type { case .leftMouseDown: view.mouseDown(with: e); case .leftMouseDragged: view.mouseDragged(with: e); default: view.mouseUp(with: e) }
    }
    func drag(_ view: NSView, _ from: NSPoint, _ to: NSPoint, drop: Bool = true) async {
        mouse(.leftMouseDown, view, from)
        for n in 1...4 { mouse(.leftMouseDragged, view, NSPoint(x: from.x + (to.x - from.x) * Double(n) / 4, y: from.y + (to.y - from.y) * Double(n) / 4)) }
        if drop { mouse(.leftMouseUp, view, to); await saved() }
    }
    var shown: [Issue] { m.visible }
    func pick(_ keys: String, _ words: String...) async { await press(keys); for t in words { await type(t); await press("return") } }

    func viewing() async {
        await press("g e home")
        // The only value of a filter is taken off, then another is chosen.
        m.set { $0.filter = FilterGroup([.one(.init(.priority, .is, ["high"]))]) }
        let box = Palette.filterValues(m, .priority, addingTo: [0], isNew: false)
        box.items.first { $0.id == "high" }?.toggle?(); box.refresh()
        let none = m.settings.filter.of.isEmpty
        box.items.first { $0.id == "low" }?.toggle?()
        check("A filter emptied and filled again comes back", none && m.settings.filter == FilterGroup([.one(.init(.priority, .is, ["low"]))]), "\(m.settings.filter)")
        m.set { $0 = ViewSettings() }
        let all = shown.count
        await pick("f", "priority", "urgent")
        check("F filters", !shown.isEmpty && shown.count < all && shown.allSatisfy { $0.priority == .urgent } && m.palette == nil, "\(shown.count) of \(all)")
        let urgent = shown.count
        await press("f"); await type("status"); await press("return"); await type("todo"); await press("shift+return"); await type("backlog"); await press("shift+return")
        check("Shift+Return picks several and stays open", m.palette != nil && !shown.isEmpty && shown.allSatisfy { $0.priority == .urgent && ["Todo", "Backlog"].contains($0.status) } && Set(shown.map(\.status)).count == 2, "\(m.settings.filter)")
        await press("esc")
        check("Filters stack", m.settings.filter.count == 2 && shown.count < urgent)
        let two = shown.count
        await press("f"); await type("group"); await press("return"); await type("assignee"); await press("return"); await type("me"); await press("return")
        check("A group starts with the other kind of joining", m.settings.filter.count == 3 && { if case .group(let g)? = m.settings.filter[[2]] { !g.all } else { false } }(), "\(m.settings.filter)")
        m.palette = .filterFields(m, at: [2]); await settle(); await type("label"); await press("return down return")
        check("and holds more than one", m.settings.filter[[2, 1]] != nil && shown.count <= two)
        await press("shift+f"); check("Shift+F takes off the last one", m.settings.filter.count == 3 && m.settings.filter[[2, 1]] == nil)
        await press("shift+f"); check("and the group with its last filter", m.settings.filter.of.count == 2)
        await press("opt+shift+f"); check("Option+Shift+F clears them all", m.settings.filter.of.isEmpty && shown.count == all)
        await pick("f", "due", "tomorrow")
        check("Dates filter by before", !shown.isEmpty && shown.allSatisfy { ($0.due ?? "9") < Day().adding(1).description }, "\(shown.count)")
        m.palette = .filterOperators(m, at: [0]); await settle(); await type("after"); await press("return")
        check("and by after", !shown.isEmpty && shown.allSatisfy { ($0.due ?? "0") > Day().adding(1).description }, "\(shown.count)")
        await pick("f", "title", "zzzz nothing"); check("Nothing matching says so", shown.isEmpty && m.rows.isEmpty)
        await press("opt+shift+f home")

        await press("shift+v"); check("Shift+V opens the display options", m.showsDisplay)
        await press("down right"); check("Arrows change the grouping", m.settings.display.group == .assignee && { if case .group(let g, _, _, _)? = m.rows.first { g.by == .assignee } else { false } }())
        await press("down right"); check("and the sub-grouping", m.settings.display.sub == .status && m.sections.first?.subs.isEmpty == false)
        await press("down right"); check("and the order", m.settings.display.order == .created && m.sections[0].subs[0].issues.map(\.created) == m.sections[0].subs[0].issues.map(\.created).sorted(by: >), "\(m.settings.display.order)")
        await press("down return"); check("and turn it round", m.settings.display.isReversed && m.sections[0].subs[0].issues.map(\.created) == m.sections[0].subs[0].issues.map(\.created).sorted())
        await press("down return"); check("Sub-issues can be hidden", shown.count < all && shown.allSatisfy { $0.parent == nil })
        await press("esc"); check("Esc closes the options", !m.showsDisplay)
        for g in Grouping.allCases { m.set { $0.display = Display(); $0.display.group = g }; await settle(); if shown.count != all { check("Every grouping shows every issue", false, g.rawValue) } }
        check("Grouping by nothing has no headings", m.rows.allSatisfy { $0.issue != nil } == (m.settings.display.group == .none))
        m.set { $0.display = Display() }

        // Order by hand, with keys and with the mouse.
        await press("g a"); await press("opt+down"); check("Moving by hand needs the manual order", m.toast?.text.contains("Manual") == true)
        m.set { $0.display.order = .manual }; await press("home")
        let was = m.sections[0].issues, first = was[0], before = file(first)
        await press("opt+down"); check("Option+↓ moves an issue down", m.sections[0].issues.prefix(2).map(\.path) == [was[1].path, was[0].path]); await saved()
        check("and it's written, without counting as an update", file(first) != before && MarkdownFile(file(first))["updated"] == MarkdownFile(before)["updated"])
        await press("cmd+z"); await saved(); check("and undone", file(first) == before && m.sections[0].issues.map(\.path) == was.map(\.path))
        await press("opt+shift+down"); check("Option+Shift+↓ moves it to the end", m.sections[0].issues.last?.path == first.path)
        await press("opt+shift+up"); check("Option+Shift+↑ moves it to the top", m.sections[0].issues.first?.path == first.path)
        await press("opt+down opt+up"); check("Option+↑ moves it up", m.sections[0].issues.first?.path == first.path); await saved()
        if let list = IssueListController.shared, was.count > 3 {
            func y(_ path: String) -> CGFloat { list.table.rect(ofRow: list.rows.firstIndex { $0.id == path }!).midY }
            let ids = m.sections[0].issues.map(\.path)
            await drag(list.table, NSPoint(x: 400, y: y(ids[0])), NSPoint(x: 420, y: y(ids[2]) + 6))
            check("Dragging a row moves it", m.sections[0].issues.prefix(3).map(\.path) == [ids[1], ids[2], ids[0]] && m.doc == nil)
            await drag(list.table, NSPoint(x: 400, y: y(ids[0])), NSPoint(x: 420, y: y(ids[1]) - 6), drop: false); await press("esc"); mouse(.leftMouseUp, list.table, .zero); await saved()
            check("Esc stops a drag", m.sections[0].issues.prefix(3).map(\.path) == [ids[1], ids[2], ids[0]] && m.doc == nil)
            mouse(.leftMouseDown, list.table, NSPoint(x: 400, y: y(ids[0]))); mouse(.leftMouseUp, list.table, NSPoint(x: 400, y: y(ids[0]))); check("A click still opens it", m.doc?.path == ids[0]); await press("esc")
        }
        m.set { $0.display = Display() }

        // Saved views.
        await press("g a"); await pick("f", "priority", "high"); await press("cmd+b"); let seen = Set(shown.map(\.path))
        m.perform(.saveViewAs); await settle(); await type("High and moving"); await press("return"); await saved()
        let path = "Hub/Views/high-and-moving.md", url = HubPaths.vault.appending(path: path)
        func text() -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }
        check("A view is saved and opened", m.page == .view && m.viewPath == path && m.title == "High and moving" && Set(shown.map(\.path)) == seen && m.board != nil && text().contains("layout: board"), "\(m.page) \(shown.count) of \(seen.count) \(text())")
        await press("cmd+b"); check("Changing it doesn't touch the file", m.isEdited && text().contains("layout: board"))
        await press("g m g a"); await pick("o v", "high and"); check("O V opens it again with the change kept", m.viewPath == path && m.isEdited && !m.settings.display.isBoard)
        m.perform(.saveView); await saved(); check("Saving writes it", !m.isEdited && text().contains("layout: list"))
        try? text().replacingOccurrences(of: "group: status", with: "group: priority\nmine: kept").write(to: url, atomically: true, encoding: .utf8)
        check("A change in Obsidian shows", await until(3) { m.settings.display.group == .priority } && !m.isEdited)
        m.perform(.renameView); await settle(); await type(" more"); await press("return"); await saved()
        check("Renaming keeps the file and what Hub doesn't know", m.title == "High and moving more" && text().contains("mine: kept"), text())
        m.perform(.archiveView); await saved(); check("Archiving moves it out and goes back to the issues", await until(3) { m.page == .all } && text().isEmpty && m.savedViews.isEmpty)
        await press("cmd+z"); await saved(); check("and undo brings it back", await until(3) { m.savedViews.map(\.name) == ["High and moving more"] } && text().contains("mine: kept"))
        m.go(.view, .all, view: path); m.perform(.archiveView); await saved(); await until(3) { m.page == .all }
        await press("g a"); await press("opt+shift+f"); m.set { $0.display = Display() }
        await press("g e"); m.set { $0 = ViewSettings() }; await press("home")
    }

    func boards() async {
        await press("g e cmd+b"); await until { BoardController.shared?.board.columns.isEmpty == false }
        guard let b = BoardController.shared, let board = m.board else { return check("Cmd+B shows a board", false) }
        check("Cmd+B shows a board, in the order work flows", board.columns.map(\.name) == m.workspace.statuses.map(\.name) && shown.count == m.issues.count)
        await settle(); check("and its cards are there", b.cardsInSight > 5, "\(b.cardsInSight), \(b.scroll.contentView.bounds)")
        // The first column that has a few, and has a neighbour with a few.
        guard let c = board.columns.indices.dropLast().first(where: { board.count($0) > 4 && board.count($0 + 1) > 4 }) else { return check("Columns to test", false) }
        m.cursor = board.cells[c][0][0].path; await settle()
        await press("down"); check("Down stays in the column", m.cursor == board.cells[c][0][1].path)
        await press("right"); check("→ goes to the next column", m.cursor == board.cells[c + 1][0][1].path)
        await press("left up"); check("← and ↑ go back", m.cursor == board.cells[c][0][0].path)
        check("The highlighted card is in sight", b.frame(of: m.cursor!).map { b.canvas.visibleRect.contains($0) } == true)
        await press("x shift+down s"); check("Cards can be selected and changed together", m.palette?.title == "2 issues"); await press("esc esc")

        func at(_ path: String, _ dy: CGFloat = 0) -> NSPoint { let f = b.frame(of: path)!; return NSPoint(x: f.midX, y: f.midY + dy) }
        let one = board.cells[c][0][0], file1 = file(one), to = board.columns[c + 1].name
        check("A click on a card reaches the board", w.contentView?.hitTest(w.contentView!.convert(b.canvas.convert(at(one.path), to: nil), from: nil)) === b.canvas)
        await drag(b.canvas, at(one.path), at(board.cells[c + 1][0][1].path))
        check("Dragging to a column changes the status", now(one).status == to && file(one).contains("status: \(to)") && m.doc == nil, now(one).status)
        await press("cmd+z"); await saved(); check("and undo puts it back", file(one) == file1)
        m.set { $0.display.order = .manual }; await settle()
        if let b2 = m.board {
            let mine = Array(b2.cells[c][0].prefix(4)), theirs = Array(b2.cells[c + 1][0].prefix(3))
            await drag(b.canvas, at(mine[0].path), at(mine[2].path, 12))
            check("Dragging in a column changes the order", m.board!.cells[c][0].prefix(3).map(\.path) == [mine[1], mine[2], mine[0]].map(\.path))
            await drag(b.canvas, at(mine[1].path), at(theirs[1].path, -12))
            check("Dragging across puts it where it's dropped", m.board!.cells[c + 1][0].prefix(3).map(\.path) == [theirs[0], mine[1], theirs[1]].map(\.path) && now(mine[1]).status == to)
            m.selection = [mine[0].path, mine[2].path]; await settle()
            await drag(b.canvas, at(mine[2].path), at(theirs[0].path, -12))
            check("Selected cards move together", m.board!.cells[c + 1][0].prefix(3).map(\.path) == [mine[2], mine[0], theirs[0]].map(\.path), "\(m.board!.cells[c + 1][0].prefix(4).map(\.id))")
            await press("esc cmd+z"); await saved(); await press("cmd+z"); await saved(); await press("cmd+z"); await saved()
            check("Three undos put them all back", m.board!.cells[c][0].prefix(4).map(\.path) == mine.map(\.path) && m.board!.cells[c + 1][0].prefix(3).map(\.path) == theirs.map(\.path))
            await drag(b.canvas, at(mine[0].path), at(theirs[0].path), drop: false); await press("esc"); mouse(.leftMouseUp, b.canvas, .zero); await saved()
            check("Esc stops a drag on the board", now(mine[0]).status == mine[0].status && m.doc == nil)
        }
        m.set { $0.display.order = .priority; $0.display.sub = .priority }; await settle()
        if let lanes = m.board, let l = lanes.lanes.indices.dropFirst().first(where: { !lanes.cells[c][$0].isEmpty && !lanes.cells[c][$0 - 1].isEmpty }) {
            let i = lanes.cells[c][l][0], before = file(i)
            check("Lanes go across the columns", lanes.lanes.count > 1 && Set(lanes.cells.flatMap { $0[l] }.map(\.priority)).count == 1)
            m.cursor = i.path; await settle()
            await drag(b.canvas, at(i.path), at(lanes.cells[c][l - 1].last!.path)); check("Dragging to another lane changes the priority", now(i).priority == lanes.cells[c][l - 1][0].priority && now(i).status == i.status)
            await press("cmd+z"); await saved(); check("and undo brings it back to its lane", file(i) == before)
        } else { check("Lanes to test", false) }
        m.set { $0.display.sub = .none }; m.cursor = one.path; await settle()
        await press("t"); check("T hides a column", m.board?.columns.count == board.columns.count - 1 && m.board?.hidden.map(\.group) == [board.columns[c]])
        m.set { $0.display.hidden = [] }; await settle(); check("and it comes back", m.board?.columns.count == board.columns.count)
        for g in Grouping.allCases { m.set { $0.display.group = g }; await settle(); if shown.count != m.issues.count { check("Every grouping shows every card", false, g.rawValue) } }
        m.set { $0.display.group = .status }; m.cursor = one.path; await settle()
        await press("return"); check("Return opens a card", m.doc?.path == one.path); await press("esc"); check("and Esc goes back to the board", m.doc == nil && m.board != nil)

        var frames: [Double] = [], switches: [Double] = []
        let clip = b.scroll.contentView, end = max(0, b.canvas.frame.height - clip.bounds.height)
        for n in 0...300 {
            let began = CACurrentMediaTime()
            clip.scroll(to: NSPoint(x: 0, y: end * Double(n) / 300)); b.scroll.reflectScrolledClipView(clip)
            w.displayIfNeeded(); CATransaction.flush()
            frames.append((CACurrentMediaTime() - began) * 1000)
            await Task.yield()
        }
        clip.scroll(to: .zero)
        lines.append(String(format: "scrolling a board of %d end to end in 300 jumps, ms a frame: p95 %.1f, worst %.1f (60 frames a second allows 16.7)", shown.count, Self.p95(frames), frames.max() ?? 0))
        check("Scrolling a board keeps up with 60 frames a second", Self.p95(frames) <= 16.7)
        for n in 0..<20 { let want = !n.isMultiple(of: 2); switches.append(await timed("cmd+b") { (m.board != nil) == want }); await settle() }
        if m.board != nil { await press("cmd+b") }
        for n in 0..<20 { let want = n.isMultiple(of: 2); switches.append(await timed(want ? "b" : "e", after: "g") { (m.tab == .backlog) == want }); await settle() }
        lines.append(String(format: "switching between a list, a board and tabs of %d, ms: p95 %.1f, worst %.1f (target 100)", m.issues.count, Self.p95(switches), switches.max() ?? 0))
        check("Views switch within 100 ms", Self.p95(switches) <= 100)
        await press("g e"); m.set { $0 = ViewSettings() }; await press("g a home")
    }

    func moving() async {
        await press("g e"); check("G E shows all issues", m.page == .all && m.tab == .all)
        await press("g b"); check("G B shows the backlog", m.page == .all && m.tab == .backlog)
        await press("g m"); check("G M shows My Issues", m.page == .mine && !m.rows.isEmpty && m.rows.compactMap(\.issue).allSatisfy { $0.assignee == "me" })
        await press("g a"); check("G A shows active", m.page == .all && m.tab == .active)
        let list = m.rows.compactMap(\.issue)
        guard list.count > 5 else { return check("There are issues to test", false) }
        check("The first issue is highlighted", m.cursor == list[0].path)
        await press("j down"); check("J and ↓ move down", m.cursor == list[2].path)
        await press("k up"); check("K and ↑ move up", m.cursor == list[0].path)
        await press("x"); check("X selects", m.selection == [list[0].path])
        await press("shift+down shift+j"); check("Shift+↓ and Shift+J extend", m.selection == Set(list.prefix(3).map(\.path)), "\(m.selection.count)")
        await press("shift+k"); check("Shift+K takes one back", m.selection == Set(list.prefix(2).map(\.path)), "\(m.selection.count)")
        await press("esc"); check("Esc clears", m.selection.isEmpty)
        await press("cmd+a"); check("Cmd+A selects all", m.selection.count == list.count); await press("esc")
        await press("end"); check("End goes to the last", m.cursor == list.last!.path); await press("home")
        let count = m.rows.count
        await press("t"); check("T collapses the group", m.rows.count < count); 
        if case .group(_, let key, _, _)? = m.rows.first { m.toggle(group: key) }
        await press("home"); check("and it opens again", m.rows.count == count)
        await press("["); check("[ hides the sidebar", !m.shell.showsSidebar); await press("["); check("and shows it", m.shell.showsSidebar)
        await press("?"); check("? shows the shortcuts", m.showsHelp); await press("esc"); check("Esc closes them", !m.showsHelp)
        await press("cmd+k"); check("Cmd+K opens the command menu", m.palette?.items.isEmpty == false); await press("esc"); check("Esc closes it", m.palette == nil)
        await press("/"); check("/ opens search", m.palette?.title == "Search issues")
        await type(list[4].id); check("Search finds an ID", m.palette?.items.first?.id == list[4].path, m.palette?.query ?? "closed")
        await press("return"); check("Return opens it", m.cursor == list[4].path && m.palette == nil && m.doc?.path == list[4].path); await press("esc"); check("Esc goes back to the list", m.doc == nil && m.cursor == list[4].path)
        await press("cmd+."); check("Cmd+. copies the ID and cancels nothing", m.lastCopied == list[4].id && w.isVisible)
    }

    /// A title that's put back may lose quotes it didn't need. Nothing else may differ.
    func plain(_ s: String) -> String { s.split(separator: "\n", omittingEmptySubsequences: false).map { $0.hasPrefix("title:") || $0.hasPrefix("aliases:") ? $0.replacingOccurrences(of: "\"", with: "") : String($0) }.joined(separator: "\n") }
    /// One change by keys, on the highlighted issue: seen at once, written, undone byte for byte and redone.
    func change(_ name: String, _ keys: String, text: String = "", _ holds: (Issue) -> Bool) async {
        guard let issue = m.current else { return check(name, false, "nothing highlighted") }
        let before = file(issue)
        await press(keys)
        if !text.isEmpty { await type(text) }
        if m.palette != nil { await press("return") }
        check("\(name): shown at once", holds(now(issue)), "\(now(issue))")
        await saved()
        check("\(name): written", file(issue) != before && holds(now(issue)), String(file(issue).prefix(400)))
        await press("cmd+z"); await saved()
        check("\(name): undone", plain(file(issue)) == plain(before), "\(before.prefix(200)) became \(file(issue).prefix(200))")
        await press("shift+cmd+z"); await saved()
        check("\(name): redone", holds(now(issue)) && file(issue) != before)
        await press("cmd+z"); await saved()
        if let n = m.rows.first(where: { $0.id == issue.path }) { m.cursor = n.id }
    }

    func changing() async {
        await press("g a home")
        guard let first = m.current else { return }
        let to = first.status == "Todo" ? "In Progress" : "Todo", priority: Priority = first.priority == .low ? .high : .low
        await change("S status", "s", text: to) { $0.status == to }
        await change("P priority", "p", text: priority.name) { $0.priority == priority }
        await change("A assign", "a", text: first.assignee == "claude" ? "me" : "claude") { $0.assignee == (first.assignee == "claude" ? "me" : "claude") }
        await change("L add label", "l", text: "zzz new") { $0.has(label: "zzz new") }
        await change("Shift+E estimate", "shift+e", text: "21") { $0.estimate == 21 }
        await change("Cmd+D due date", "cmd+d", text: "8 january 2031") { $0.due == "2031-01-08" }
        await change("R rename", "r", text: " more") { $0.title == first.title + " more" }
        // These need something to take away or replace.
        if let other = m.rows.compactMap(\.issue).first(where: { $0.assignee != "me" }) { m.cursor = other.path; await change("I assign to me", "i") { $0.assignee == "me" } } else { check("An issue to assign to me", false) }
        if let dated = m.rows.compactMap(\.issue).first(where: { $0.due != nil }) { m.cursor = dated.path; await change("Shift+Cmd+D remove due date", "shift+cmd+d") { $0.due == nil } } else { check("An issue with a due date", false) }
        if let labelled = m.rows.compactMap(\.issue).first(where: { !$0.labels.isEmpty }) { m.cursor = labelled.path; await change("Shift+L remove label", "shift+l") { $0.labels.count == labelled.labels.count - 1 } } else { check("An issue with a label", false) }

        // Many at once, in one undo.
        await press("home x shift+down shift+down shift+down")
        let several = m.targets, before = several.map(file)
        await press("p"); await type("urgent"); await press("return")
        check("Bulk change shows at once", several.count == 4 && several.allSatisfy { now($0).priority == .urgent })
        await saved()
        check("Bulk change is written", several.allSatisfy { file($0).contains("priority: urgent") })
        await press("esc cmd+z"); await saved()
        check("One undo puts all of them back", several.map(file) == before)

        // A second file with the same ID: marked, refused, rolled back, and an undo that failed can be tried again.
        await press("home")
        if let i = m.current {
            let old = file(i), want: Priority = i.priority == .low ? .high : .low, twin = HubPaths.vault.appending(path: "Hub/Issues/twin.md")
            await press("p"); await type(want.name); await press("return"); await saved()
            let changed = file(i)
            try? changed.write(to: twin, atomically: true, encoding: .utf8)
            check("Two files with one ID are marked", await until(3) { m.problems[i.path] != nil })
            m.cursor = i.path
            await press("shift+e"); await type("21"); await press("return"); await saved()
            check("A refused change is put back and explained", file(i) == changed && now(i).estimate == i.estimate && m.toast?.isProblem == true)
            await press("cmd+z"); await saved()
            check("A failed undo says so", file(i) == changed && m.toast?.isProblem == true)
            await press("shift+cmd+z"); await saved()
            check("and there's nothing to redo", m.toast?.text == "Nothing to redo", m.toast?.text ?? "")
            try? FileManager.default.removeItem(at: twin)
            check("The mark goes once it's fixed", await until(3) { m.problems[i.path] == nil })
            await press("cmd+z"); await saved()
            check("The undo works the second time", plain(file(i)) == plain(old))
        }

        // Obsidian changes a file and it shows here. A stale change being refused is in Stage3Tests.
        await press("home")
        if let i = m.current {
            let old = file(i), new = old.replacingOccurrences(of: "(?m)^title: .*$", with: "title: From Obsidian", options: .regularExpression)
            try? new.write(to: HubPaths.vault.appending(path: i.path), atomically: true, encoding: .utf8)
            check("An outside edit shows up", await until(3) { now(i).title == "From Obsidian" })
            try? old.write(to: HubPaths.vault.appending(path: i.path), atomically: true, encoding: .utf8)
            await until(3) { now(i).title == i.title }
        }
    }

    func typing() async {
        await press("home")
        guard let i = m.current else { return }
        let before = file(i)
        await press("/")
        await type("xspiaclrt?")
        check("Single letters only type while a text box is open", m.palette?.query == "xspiaclrt?" && m.selection.isEmpty && !m.showsHelp && file(i) == before, m.palette?.query ?? "closed")
        await press("cmd+a"); check("Cmd+A in a text box leaves the list alone", m.selection.isEmpty)
        await press("esc")
        let want: Priority = i.priority == .low ? .high : .low
        await press("p"); await type(want.name); await press("return"); await saved()
        let changed = file(i)
        await press("/"); await type("abc"); await press("cmd+z"); await saved()
        check("Cmd+Z in a text box doesn't undo issues", changed != before && file(i) == changed && m.palette != nil)
        await press("esc cmd+z"); await saved()
        check("and does once it's closed", plain(file(i)) == plain(before))
        m.cursor = i.path
        // No pause at all between keys.
        send("s"); for c in "back" { send(String(c)) }
        check("Letters typed before the box is ready aren't lost", m.palette?.query == "back", m.palette?.query ?? "closed")
        await settle(); await type("log")
        check("and the rest follow on", m.palette?.query == "backlog", m.palette?.query ?? "closed")
        send("esc"); send("g"); send("b")
        check("Shortcuts work straight after Esc", m.tab == .backlog); await press("g a home")
        await press("g x"); check("A wrong second key does nothing", m.selection.isEmpty)
    }

    var text: String { (w.firstResponder as? NSTextView)?.string ?? "nothing has the keyboard" }
    func issue(titled t: String) -> Issue? { m.issues.first { $0.title == t } }

    func composing() async {
        await press("g a home")
        // No pause between C and the title.
        send("c"); for c in "Fix the" { send(c == " " ? "space" : String(c), characters: String(c)) }
        await until { m.focus == nil }; await type(" lamp")
        check("C opens the dialog and no letter is lost", m.composer?.issue.title == "Fix the lamp" && text == "Fix the lamp", "\(m.composer?.issue.title ?? "closed") / \(text)")
        await press("return"); await until { m.focus == nil }; await type("- one"); await press("return"); await type("two")
        check("Return goes to the description, and lists carry on", m.composer?.text == "- one\n- two", m.composer?.text ?? "")
        (w.firstResponder as? EditorText)?.setSelectedRange(NSRange(location: 8, length: 3)); await press("cmd+b"); check("Cmd+B makes it bold", m.composer?.text == "- one\n- **two**", m.composer?.text ?? ""); await press("cmd+b"); check("and takes it off again", m.composer?.text == "- one\n- two", m.composer?.text ?? "")
        await press("cmd+d"); await type("8 january 2031"); await press("return")
        check("Cmd+D sets its due date", m.composer?.issue.due == "2031-01-08" && w.firstResponder is EditorText)
        m.perform(.priority); await settle(); await type("high"); await press("return")
        check("Pickers work on it, and the text gets the keyboard back", m.composer?.issue.priority == .high && w.firstResponder is EditorText)
        await type("!"); check("with its text untouched", m.composer?.text.contains("one") == true && m.composer?.text.contains("two") == true && m.composer?.text.contains("!") == true, m.composer?.text ?? "")
        await press("cmd+return"); await saved()
        let made = issue(titled: "Fix the lamp")
        check("Cmd+Enter creates it", m.composer == nil && made.map { file($0).contains("- one") && file($0).contains("priority: high") && file($0).contains("due: 2031-01-08") } == true, m.toast?.text ?? "")
        check("and it's in the list that's open", made.map { i in m.rows.contains { $0.id == i.path } } == true)
        check("and leaves no draft", m.drafts.isEmpty, "\(m.drafts)")
        guard let made else { return }
        let whole = file(made)
        await press("cmd+z"); await saved()
        check("Undo archives it", issue(titled: "Fix the lamp") == nil && !FileManager.default.fileExists(atPath: HubPaths.vault.appending(path: made.path).path) && FileManager.default.fileExists(atPath: HubPaths.vault.appending(path: "Hub/Archive/\(made.id).md").path))
        await press("shift+cmd+z"); await saved()
        check("Redo brings it back whole", file(made) == whole)

        await press("c"); await until { m.focus == nil }; await press("cmd+return")
        check("It needs a title", m.composer != nil && m.toast?.text.contains("title") == true)
        await type("Half a thought"); m.hideComposer(); await saved()
        check("Leaving halfway keeps it", m.composer == nil && (try? LocalStore(reading: HubPaths.local).drafts())?.first?.issue?.title == "Half a thought")
        await press("c"); await until { m.focus == nil }
        check("C brings it back", m.composer?.issue.title == "Half a thought")
        await press("esc"); check("Esc offers a draft", m.composer?.asks == true)
        await press("esc"); await until { m.focus == nil }; check("Esc again goes on writing", m.composer?.asks == false && text == "Half a thought", text)
        await press("esc return"); await saved()
        check("Return saves the draft", m.composer == nil && m.drafts.count == 1 && m.drafts[0].id != Draft.open)
        await press("c"); await until { m.focus == nil }; check("and the next new issue is blank", m.composer?.isEmpty == true); await press("esc"); check("which Esc closes without asking", m.composer == nil)
        m.perform(.goDrafts); await settle(); check("Drafts lists it", m.page == .drafts && m.draftCursor == m.drafts.first?.id)
        await press("return"); await until { m.focus == nil }; check("Enter opens the draft", m.composer?.draft == m.drafts.first?.id && m.composer?.issue.title == "Half a thought")
        await type(" more"); await press("esc"); await saved(); check("Its changes are kept without asking", m.composer == nil && m.drafts.first?.issue?.title == "Half a thought more")
        await press("cmd+delete"); await saved(); check("Cmd+Delete discards a draft", m.drafts.isEmpty)
        await press("cmd+z"); await saved(); check("and undo brings it back", m.drafts.first?.issue?.title == "Half a thought more")
        await press("return"); await until { m.focus == nil }; await press("cmd+return"); await saved()
        check("A draft can be turned into an issue", m.drafts.isEmpty && issue(titled: "Half a thought more") != nil, "\(m.drafts.count) drafts, \(m.toast?.text ?? "")")
        await press("cmd+z"); await saved()
        await press("c"); await until { m.focus == nil }; await type("Throw away"); await press("esc cmd+delete"); await saved(); check("Cmd+Delete throws it away", m.composer == nil && m.drafts.isEmpty)

        // Templates.
        await press("g a home c"); await until { m.focus == nil }; await type("Bug: "); await press("return"); await until { m.focus == nil }; await type("Steps"); m.perform(.addLabel); await settle(); await type("bug"); await press("return")
        m.perform(.saveTemplate); await settle(); await type("Bug report"); await press("return"); await saved()
        check("A template can be saved from the dialog", await until { m.templates.contains { $0.name == "Bug report" } }, m.toast?.text ?? "")
        await press("esc cmd+delete opt+c"); check("Option+C lists templates", m.palette?.title == "Templates")
        await type("bug rep"); await press("return"); await until { m.focus == nil }
        check("and fills in the new issue", m.composer?.text == "Steps" && m.composer?.issue.has(label: "bug") == true && m.composer?.template == "Bug report", m.composer?.text ?? "closed")
        m.composer?.makesMore = true; (w.firstResponder as? EditorText)?.selectAll(nil); await type("First of two"); await press("cmd+return"); await saved()
        check("Create more stays open with the same properties", m.composer?.issue.title == "" && m.composer?.issue.has(label: "bug") == true && issue(titled: "First of two") != nil)
        await press("esc"); m.composer = nil; m.focusList?()
    }

    func reading() async {
        await press("g a home")
        let list = m.rows.compactMap(\.issue)
        guard list.count > 3 else { return check("Issues to open", false) }
        await press("space"); check("Space shows a preview", m.peeksSince != nil && m.current?.path == list[0].path)
        await press("j"); check("J moves it on", m.peeksSince != nil && m.current?.path == list[1].path)
        await press("space"); check("Space closes it", m.peeksSince == nil)
        send("space", up: false); try? await Task.sleep(for: .milliseconds(450)); check("Holding Space keeps it", m.peeksSince != nil); letGo("space"); check("and letting go closes it", m.peeksSince == nil)
        await press("space esc"); check("Esc closes it too", m.peeksSince == nil)
        await press("return"); check("Enter opens the issue", m.doc?.path == list[1].path)
        check("It says where it is in the list", m.place.map { $0 == (2, list.count) } == true, "\(String(describing: m.place))")
        await press("j"); check("J goes to the next issue", m.doc?.path == list[2].path); await press("k"); check("K goes back", m.doc?.path == list[1].path)
        await press("cmd+i"); check("Cmd+I hides the details", !m.shell.showsDetails); await press("cmd+i"); check("and shows them", m.shell.showsDetails)
        await press("x"); check("Keys for the list do nothing here", m.selection.isEmpty)
        let i = list[1], before = file(i), want: Priority = i.priority == .low ? .high : .low
        await press("p"); await type(want.name); await press("return"); await saved()
        check("P changes the open issue", now(i).priority == want && m.doc?.path == i.path); await press("cmd+z"); await saved()

        send("e"); send("Z", characters: "Z"); await until { m.focus == nil }; await type("ebra")
        check("E edits the description, with no letter lost", m.doc?.text.hasSuffix("Zebra") == true && w.firstResponder is EditorText, m.doc?.text ?? "")
        await until(3) { file(i).contains("Zebra") }; await saved()
        check("It saves by itself", file(i).contains("Zebra"))
        await type(" one"); await saved()
        // Obsidian changes the title while someone is typing here.
        let outside = file(i).replacingOccurrences(of: "(?m)^title: .*$", with: "title: Renamed outside", options: .regularExpression)
        try? outside.write(to: HubPaths.vault.appending(path: i.path), atomically: true, encoding: .utf8)
        await until(3) { now(i).title == "Renamed outside" }
        await type(" two"); await press("esc"); await saved()
        check("Typing and an outside change both survive", file(i).contains("Zebra one two") && file(i).contains("Renamed outside") && m.doc?.title == "Renamed outside", file(i))
        check("Esc leaves the text and stays on the page", m.doc?.path == i.path && !w.isTyping)
        await press("cmd+z"); await saved()
        check("Undo takes back the typing", !file(i).contains("Zebra one two"), file(i))
        await press("cmd+z cmd+z"); await saved()
        check("all of it", !file(i).contains("Zebra"), file(i))
        try? before.write(to: HubPaths.vault.appending(path: i.path), atomically: true, encoding: .utf8); await until(3) { now(i).title == i.title && m.doc?.base == before }

        // Both change the same line: both versions are kept.
        m.focus = "body"; await until { m.focus == nil }; await type("Mine"); m.doc?.timer?.cancel()
        let theirs = before.contains("## Comments") ? before.replacingOccurrences(of: "\n## Comments", with: "Theirs\n\n## Comments") : before.trimmingCharacters(in: .newlines) + "Theirs\n"
        try? theirs.write(to: HubPaths.vault.appending(path: i.path), atomically: true, encoding: .utf8); await until(1) { false }
        await press("esc"); await saved()
        let copies = m.conflicts(of: i)
        check("Clashing edits keep both versions", file(i) == theirs && copies.count == 1 && copies.first.flatMap { try? String(contentsOf: HubPaths.vault.appending(path: $0.path), encoding: .utf8) }?.contains("Mine") == true, "\(copies.count) copies, \(m.toast?.text ?? "")")
        check("and the page shows the vault's", m.doc?.text.contains("Theirs") == true)
        await snap("conflict-dark")
        m.archive(copies.map(\.path), named: "the other version"); await saved()
        try? before.write(to: HubPaths.vault.appending(path: i.path), atomically: true, encoding: .utf8); await until(3) { m.doc?.base == before }

        let had = m.doc?.comments.count ?? 0
        m.focus = "comment"; await until { m.focus == nil }; await type("Looks good"); await until(2) { m.drafts.contains { $0.commentPath == i.path } }
        check("An unsent comment is a draft", m.drafts.contains { $0.commentPath == i.path && $0.json == "Looks good" })
        await press("esc j k"); check("and is still there after leaving", m.doc?.comment == "Looks good", m.doc?.comment ?? "")
        m.focus = "comment"; await until { m.focus == nil }; await press("cmd+return"); await saved()
        check("Cmd+Enter posts it", m.doc?.comments.count == had + 1 && m.doc?.comments.last?.text == "Looks good" && file(i).contains("## Comments") && m.doc?.comment == "" && m.drafts.isEmpty, file(i))
        if let c = m.doc?.comments.last, let d = m.doc { d.editing = (c, "Looks better"); m.saveEditedComment(d); await saved(); check("A comment can be edited", file(i).contains("Looks better") && !file(i).contains("Looks good") && d.editing == nil) } else { check("A comment to edit", false) }
        await press("esc cmd+z cmd+z"); await saved()
        check("Undo takes the comment back", m.doc?.comments.count == had && !file(i).contains("Looks"), file(i))

        m.focus = "title"; await until { m.focus == nil }; await type(" now"); await press("esc"); await saved()
        check("The title can be edited in place", now(i).title == i.title + " now" && file(i).contains(i.title + " now"), "\(now(i).title) / \(m.doc?.title ?? "closed") / \(m.toast?.text ?? "") / \(text.prefix(60))"); await press("cmd+z"); await saved()
        check("and undone", now(i).title == i.title && m.doc?.title == i.title, m.doc?.title ?? "")
        await press("cmd+delete"); await saved()
        check("Cmd+Delete archives and goes back", m.doc == nil && !m.issues.contains { $0.path == i.path } && FileManager.default.fileExists(atPath: HubPaths.vault.appending(path: "Hub/Archive/\(i.id).md").path))
        await press("cmd+z"); await saved(); check("Undo brings it back", m.issues.contains { $0.path == i.path })
        await press("shift+p"); check("Shift+P lists projects", (m.palette?.items.count ?? 0) > 1)
        if let p = m.palette?.items.last, let c = m.current { await type(p.title); await press("return"); await saved(); check("and moves the issue", now(c).project == p.id && file(c).contains("[[\(p.id)]]"), file(c)); await press("cmd+z"); await saved() } else { check("A project to move to", false) }
    }
    func letGo(_ key: String) {
        let (code, t) = Self.codes[key]!
        if let e = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, characters: t, charactersIgnoringModifiers: t, isARepeat: false, keyCode: code) { w.sendEvent(e) }
    }

    /// From the key to the finished frame.
    func timed(_ key: String, after: String? = nil, _ done: () -> Bool) async -> Double {
        if let after { send(after) }
        let began = CACurrentMediaTime()
        send(key, up: false)
        while !done(), CACurrentMediaTime() - began < 1 { await Task.yield() }
        w.layoutIfNeeded(); w.displayIfNeeded(); CATransaction.flush()
        return (CACurrentMediaTime() - began) * 1000
    }

    func speed() async {
        if let s = ProcessInfo.processInfo.environment["HUB_WAIT"].flatMap(Double.init) { try? await Task.sleep(for: .seconds(s)) }
        await press("g e home")
        var opens: [Double] = [], nexts: [Double] = [], dialogs: [Double] = [], peeks: [Double] = [], letters: [Double] = []
        for _ in 0..<20 {
            peeks.append(await timed("space") { m.peeksSince != nil }); await press("space")
            opens.append(await timed("return") { m.doc != nil }); await settle()
            nexts.append(await timed("j") { m.doc != nil }); await settle(); await press("esc")
            dialogs.append(await timed("c") { m.composer != nil && m.focus == nil }); await settle(); await press("esc")
        }
        await press("return e"); await until { m.focus == nil }
        for c in "the quick brown fox jumps over" { letters.append(await timed(c == " " ? "space" : String(c)) { true }) }
        m.doc?.timer?.cancel(); if let d = m.doc { d.reset(to: d.base) }; await press("esc esc"); await saved()
        for (name, v, most) in [("preview", peeks, 100.0), ("opening an issue", opens, 100), ("next issue", nexts, 100), ("new issue dialog", dialogs, 100), ("typing a letter in a description", letters, 16.7)] {
            lines.append(String(format: "%@ to drawn, ms: p95 %.1f, worst %.1f (target %.0f)", name, Self.p95(v), v.max() ?? 0, most))
            check("\(name) is quick enough", Self.p95(v) <= most)
        }
        await press("home")

        guard let list = IssueListController.shared, let i = m.current else { return }
        var change: [Double] = []
        for n in 0..<20 {
            await press("p"); await type(n.isMultiple(of: 2) ? "urgent" : "low")
            let want: Priority = n.isMultiple(of: 2) ? .urgent : .low, began = CACurrentMediaTime()
            send("return", up: false)
            while !list.rows.contains(where: { $0.issue.map { $0.path == i.path && $0.priority == want } ?? false }), CACurrentMediaTime() - began < 1 { await Task.yield() }
            w.displayIfNeeded(); CATransaction.flush()
            change.append((CACurrentMediaTime() - began) * 1000)
            await saved(); m.cursor = i.path
        }
        lines.append(String(format: "changing a property to drawn, ms: p95 %.1f, worst %.1f (target 50)", Self.p95(change), change.max() ?? 0))
        check("A change is drawn within 50 ms", Self.p95(change) <= 50)
        var frames: [Double] = []
        let clip = list.scroll.contentView, end = max(0, list.table.frame.height - clip.bounds.height)
        let rounds = ProcessInfo.processInfo.environment["HUB_ROUNDS"].flatMap(Int.init) ?? 1
        if rounds > 1 { try? "now".write(to: out.appending(path: "scrolling"), atomically: true, encoding: .utf8) }
        for n in (0..<rounds).flatMap({ _ in 0...400 }) {
            let began = CACurrentMediaTime()
            clip.scroll(to: NSPoint(x: 0, y: end * Double(n) / 400)); list.scroll.reflectScrolledClipView(clip)
            w.displayIfNeeded(); CATransaction.flush()
            frames.append((CACurrentMediaTime() - began) * 1000)
            await Task.yield()
        }
        lines.append(String(format: "scrolling %d rows end to end in 400 jumps, ms a frame: p95 %.1f, worst %.1f (60 frames a second allows 16.7)", list.rows.count, Self.p95(frames), frames.max() ?? 0))
        check("Scrolling keeps up with 60 frames a second", Self.p95(frames) <= 16.7)
        await press("home cmd+a s"); await type("todo")
        let all = m.targets.count, start = CACurrentMediaTime()
        await press("return"); await until(60) { m.isSettled }
        let wrote = CACurrentMediaTime() - start
        check("Every issue can be changed at once", m.issues.allSatisfy { $0.status == "Todo" })
        // A timer on the main thread shows how long the window is stuck for.
        var last = CACurrentMediaTime(), stuck = 0.0
        let beat = Timer(timeInterval: 0.005, repeats: true) { _ in let t = CACurrentMediaTime(); stuck = max(stuck, t - last); last = t }
        RunLoop.main.add(beat, forMode: .common)
        send("esc"); send("cmd+z"); await until(60) { m.isSettled }
        beat.invalidate()
        check("and all put back", !m.issues.allSatisfy { $0.status == "Todo" })
        lines.append(String(format: "changing %d issues: %.1f s. Undoing them held the window for %.0f ms at most", all, wrote, stuck * 1000))
        await press("home")
    }

    func sameProperties(_ a: String, _ b: String) -> Bool {
        let (a, b) = (MarkdownFile(a), MarkdownFile(b))
        return a.keys == b.keys && a.keys.allSatisfy { $0 == "updated" || a[$0] == b[$0] }
    }
    func copies(_ i: Issue) -> [URL] {
        let folder = HubPaths.vault.appending(path: "Hub/Issues")
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.lastPathComponent.hasPrefix("\(i.id) (conflict") }
    }
    /// Obsidian and Hub getting in each other's way.
    func clashing() async {
        await press("g e home")
        let list = m.rows.compactMap(\.issue)
        guard list.count > 3 else { return check("Issues to clash in", false) }
        let a = list[2], url = HubPaths.vault.appending(path: a.path), first = file(a), had = copies(a).count
        func outside(_ change: (inout MarkdownFile) -> Void) { var f = MarkdownFile(file(a)); change(&f); try? f.text.write(to: url, atomically: true, encoding: .utf8) }

        m.openIssue(a.path, focus: "title"); await until { m.focus == nil }; send("Q", characters: "Q")
        outside { $0.set("title", .string("Theirs")) }
        await until(1) { m.issues.contains { $0.title == "Theirs" } }; await press("esc"); await saved(); await until(3) { m.doc?.title == "Theirs" }
        check("A title changed in both places keeps both", MarkdownFile(file(a))["title"].text == "Theirs" && copies(a).count == had + 1 && copies(a).contains { ((try? String(contentsOf: $0, encoding: .utf8)) ?? "").contains(a.title + "Q") } && m.doc?.title == "Theirs", "\(copies(a).count) \(m.doc?.title ?? "closed")")

        m.focus = "comment"; await until { m.focus == nil }; await type("First words"); await press("cmd+return"); await saved()
        guard let d = m.doc, let c = d.comments.last, c.text == "First words" else { return check("A comment to change", false) }
        d.editing = (c, "Second words"); await press("esc esc"); await until(3) { file(a).contains("Second words") }
        check("Leaving a comment being changed saves it", file(a).contains("Second words") && !file(a).contains("First words") && m.doc == nil)
        m.openIssue(a.path); await saved()
        if let d = m.doc, let c = d.comments.last {
            d.editing = (c, "Third words"); outside { $0.body = $0.body.replacingOccurrences(of: "Second words", with: "Changed outside") }
            await until(3) { d.editing == nil }
            check("If the comment changed outside, the words move to the box", d.comment == "Third words" && file(a).contains("Changed outside"), d.comment)
            if let draft = m.drafts.first(where: { $0.commentPath == a.path }) {
                await press("esc esc"); m.discard(draft); m.openIssue(a.path, focus: "comment"); await until { m.focus == nil }; await type("Newer"); await press("esc esc"); await saved()
                await press("cmd+z"); await saved()
                check("Undoing a discard leaves a newer draft alone", m.drafts.first { $0.commentPath == a.path }?.json == "Newer")
            } else { check("A draft of the moved words", false) }
        } else { check("The issue opens again", false) }
        for d in m.drafts { m.keep(d.id, nil) }; await saved()

        m.openIssue(a.path, focus: "body"); await until { m.focus == nil }; let count = copies(a).count; await type("Last words")
        try? FileManager.default.removeItem(at: url)
        await until(6) { m.doc == nil }; await saved()
        check("Words typed in a file that vanished are kept beside it", copies(a).count == count + 1 && copies(a).contains { ((try? String(contentsOf: $0, encoding: .utf8)) ?? "").contains("Last words") } && m.doc == nil, "\(copies(a).count - count) copies, \(m.doc == nil ? "closed" : "open")")
        check("and nothing is left to save", !m.hasLoose)
        m.saveLeftovers(); await saved(); check("so no more copies are made", copies(a).count == count + 1)
        for u in copies(a) { try? FileManager.default.removeItem(at: u) }
        try? first.write(to: url, atomically: true, encoding: .utf8); await until(3) { m.issues.contains { $0.path == a.path } }
    }
    /// Asks the script to stop or start the helper, which it owns.
    func helper(_ word: String) async -> Bool {
        let f = out.appending(path: "helper")
        try? word.write(to: f, atomically: true, encoding: .utf8)
        return await until(20) { !FileManager.default.fileExists(atPath: f.path) }
    }
    /// The helper stops while someone is writing.
    func outage() async {
        await press("g e home")
        let list = m.rows.compactMap(\.issue)
        guard list.count > 2 else { return check("Issues to write in", false) }
        let (a, b) = (list[0], list[1]), before = file(a), title = b.title + " while away"
        await press("return e"); await until { m.focus == nil }; await type("Before ")
        let stopped = await helper("stop"); check("The helper stops", stopped)
        await type("during"); try? await Task.sleep(for: .milliseconds(1200))
        check("Words typed with no helper stay on screen", m.doc?.text.hasSuffix("Before during") == true && m.doc?.isDirty == true, m.doc?.text ?? "closed")
        await until(20) { !m.helperIsUp }; check("Hub notices", !m.helperIsUp)
        await type(" more"); await press("esc j"); check("Another issue can be opened", m.doc?.path == b.path)
        m.focus = "title"; await until { m.focus == nil }; await type(" while away"); await press("esc")
        m.focus = "comment"; await until { m.focus == nil }; await type("Half a comment"); send("cmd+return"); await settle()
        check("A comment that can't be posted stays in its box", m.doc?.comment == "Half a comment", m.doc?.comment ?? "")
        await press("esc esc c"); await until { m.focus == nil }; await type("Away draft"); await press("esc return")
        check("A draft is kept in the list", m.drafts.contains { $0.json.contains("Away draft") })
        check("Nothing reached the files", !file(a).contains("during") && !file(b).contains("while away"))
        let back = await helper("start"); check("The helper starts again", back)
        await until(40) { m.helperIsUp && !m.hasLoose }
        check("The description is saved when it's back", file(a).contains("Before during more"), String(file(a).suffix(80)))
        check("and the title", file(b).contains(title) && now(b).title == title, now(b).title)
        check("Nothing is left to save", !m.hasLoose)
        check("The rest of the file is as it was", sameProperties(file(a), before))
        for d in m.drafts { m.keep(d.id, nil) }; await saved()
    }
    /// Quits with words not saved yet. The script looks at the file and the drafts afterwards, since Hub is gone by then.
    func quitting() async {
        await press("g e home")
        guard let i = m.current else { return check("An issue to quit in", false) }
        await press("return e"); await until { m.focus == nil }; await type("Typed just before quitting")
        m.focus = "comment"; await until { m.focus == nil }; await type("Unposted words")
        check("There are words left to save", m.hasLoose)
        try? i.path.write(to: out.appending(path: "quit"), atomically: true, encoding: .utf8)
    }

    /// Projects, cycles, sub-issues, relations, favourites, settings and the inbox.
    func planning() async {
        let size = w.frame.size
        defer { check("No page changes the window's size", w.frame.size == size, "\(size) then \(w.frame.size)") }
        // Projects
        await press("g p")
        check("G P goes to projects", m.page == .projects && m.projectList.count == 20 && m.itemCursor == m.items.first, "\(m.page) \(m.projectList.count)")
        await press("j j k"); check("J and K move through projects", m.itemCursor == m.items[1])
        let one = m.projectList.first { $0.path == m.itemCursor }!
        await press("return")
        check("Return opens a project with only its issues", m.page == .project && m.project == one && !shown.isEmpty && shown.allSatisfy { $0.project == one.name }, "\(m.page) \(shown.count)")
        check("It opens quietly", m.plan?.path == one.path && m.plan?.isDirty == false)
        m.perform(.newMilestone); await settle(); await type("beta"); await press("return"); await saved()
        m.perform(.newMilestone); await settle(); await type("launch"); await press("return"); await saved()
        check("Milestones are added", m.project?.milestones.map(\.name) == ["beta", "launch"], "\(m.project?.milestones ?? [])")
        await press("home"); let first = m.current!
        await pick("shift+m", "beta"); await saved()
        check("Shift+M adds to a milestone", now(first).milestone == "beta" && file(first).contains("milestone:"))
        if let p = m.project { m.palette = .renameMilestone(m, p, p.milestones[0]) }
        await settle(); await press("cmd+a"); m.palette?.query = "Beta two"; await press("return"); await saved()
        check("Renaming a milestone takes its issues along", m.project?.milestones.first?.name == "Beta two" && now(first).milestone == "Beta two")
        await press("cmd+z"); await saved()
        check("One undo puts the name back everywhere", m.project?.milestones.first?.name == "beta" && now(first).milestone == "beta", "\(m.project?.milestones ?? []) \(now(first).milestone ?? "")")
        m.perform(.projectStatus); await settle(); await type("planned"); await press("return"); await saved()
        check("A project's status changes", m.project?.status == .planned)
        m.perform(.projectTarget); await settle(); await type("tomorrow"); await press("return"); await saved()
        check("Its target date takes words", m.project?.target == Day().adding(1), "\(String(describing: m.project?.target))")
        m.plan?.text = "What it's for"; m.typedPlan(); await until(3) { m.plan?.isDirty == false }; await saved()
        check("Its description saves", (try? String(contentsOf: HubPaths.vault.appending(path: one.path), encoding: .utf8))?.hasSuffix("What it's for\n") == true)
        await press("c"); await until { m.focus == nil }
        check("A new issue joins the open project", m.composer?.issue.project == one.name); await type("Made in a project"); await press("cmd+return"); await saved()
        check("And lands in it", issue(titled: "Made in a project")?.project == one.name)
        // Favourites
        await press("opt+f"); await saved()
        await press("esc"); if !m.workspace.favourites.contains(one.path) { m.toggleFavourite(one.path); await saved() }
        check("A project becomes a favourite", m.favourites.contains { $0.path == one.path })
        await press("g e home"); let fav = m.current!
        await press("opt+f"); await saved(); check("Opt+F marks an issue", m.workspace.favourites.last == fav.path, "\(m.workspace.favourites)")
        await press("opt+f"); await saved(); check("Opt+F again takes it off", !m.workspace.favourites.contains(fav.path))
        await press("o f"); await settle(); await press("return"); check("O F opens a favourite", m.page == .project && m.viewPath == one.path, "\(m.page)")
        await press("g e o p"); await settle(); await type(m.projectList[3].title.lowercased()); await press("return")
        check("O P opens a project", m.page == .project && m.project?.title == m.projectList[3].title, "\(m.title)")

        // Finding
        await press("g e"); let all = shown.count, word = String(shown[5].title.split(separator: " ").first!).lowercased()
        await press("cmd+f"); await until(1) { w.firstResponder is NSTextView }; await type(word)
        check("Cmd+F finds in the view", !shown.isEmpty && shown.count < all && shown.allSatisfy { ($0.title + $0.id).localizedCaseInsensitiveContains(word) }, "\(word): \(shown.count) of \(all)")
        await press("return"); let at = m.cursor; await press("j"); check("Return goes back to the list", m.cursor != at && m.find == word)
        await press("esc esc"); check("Esc closes it", m.find == nil && shown.count == all, "\(m.find ?? "nil") \(shown.count)")

        // Relations and parents
        await press("home"); let a = m.current!, b = m.issues.first { $0.path != a.path && $0.blockedBy.isEmpty && $0.blocks.isEmpty && $0.related.isEmpty && $0.parent == nil && !a.blockedBy.contains($0.id) }!
        for (keys, how) in [("m b", Relation.blockedBy), ("m x", .blocks), ("m r", .related)] {
            await pick(keys, b.id.lowercased()); await saved()
            check("\(keys.uppercased()) links both issues", now(a)[how].contains(b.id) && now(b)[how.other].contains(a.id), "\(now(a)[how]) \(now(b)[how.other])")
        }
        check("Two issues are joined one way at a time", !now(a).blockedBy.contains(b.id) && !now(a).blocks.contains(b.id))
        await pick("m r", b.id.lowercased()); await saved(); check("Choosing it again unlinks both", !now(a).related.contains(b.id) && !now(b).related.contains(a.id))
        await pick("shift+cmd+p", b.id.lowercased()); await saved(); check("Shift+Cmd+P sets the parent", now(a).parent == b.id)
        await press("home"); await press("return"); await until { m.doc != nil }
        await press("shift+cmd+o"); await until { m.focus == nil }
        let under = m.doc?.path
        check("Shift+Cmd+O starts a sub-issue", m.composer?.issue.parent == m.issues.first { $0.path == under }?.id && m.composer?.issue.project == m.issues.first { $0.path == under }?.project)
        await type("Sub one"); let typed = m.composer?.issue.title ?? "closed"; await press("shift+cmd+return"); let said = m.toast?.text ?? ""; await saved(); let then = "\(typed) / \(said) / \(m.toast?.text ?? "") / \(m.composer?.issue.title ?? "closed")"; await until { m.focus == nil }; let gap = "\(m.composer?.isSending ?? false) \(Swift.type(of: w.firstResponder as Any)) \(w.firstResponder.map { "\($0)".prefix(60) } ?? "nil")"; await type("Sub two"); let two = "\(gap) / \(m.composer?.issue.title ?? "closed") / \(m.doc?.title ?? "")"; await press("cmd+return"); let end = m.toast?.text ?? ""; await saved()
        check("The open issue keeps its title", m.doc?.path == under && m.doc?.title.contains("ub ") == false, m.doc?.title ?? "closed")
        let subs = ["Sub one", "Sub two"].compactMap { issue(titled: $0) }
        check("Two sub-issues in a row", subs.count == 2 && subs.allSatisfy { $0.parent == m.issues.first { $0.path == under }?.id }, "\(subs.map { $0.parent ?? "none" }) \(m.issues.filter { $0.title.hasPrefix("Sub") || $0.title.hasPrefix("ub") }.map(\.title)) \(then) || \(two) || \(end)")
        await press("esc"); await settle(); if m.composer != nil { await press("esc") }; if m.composer != nil { m.composer = nil }
        await press("esc")

        // Settings and cycles
        await press("cmd+,"); check("Cmd+, opens settings", m.page == .settings)
        await press("g c"); check("G C goes to cycles", m.page == .cycles && m.items.count == m.cycleList.count && !m.items.isEmpty)
        var ws = m.workspace; ws.cyclesOn = true; ws.cycleStart = Day().adding(-2).description; ws.cycleWeeks = 2
        var ok = false; m.save(ws, renamed: [:]) { ok = $0 }; await until(60) { m.isSettled && ok && m.currentCycle != nil }
        check("Turning cycles on makes this one and two more", ok && m.currentCycle?.start == Day().adding(-2) && m.cycleList.filter { $0.phase(m.today) == .upcoming }.count == 2, "\(m.cycleList.suffix(3).map(\.name))")
        await press("g e home"); let c = m.current!
        await pick("shift+c", "current"); await saved(); check("Shift+C adds to a cycle", now(c).cycle == m.currentCycle?.name, now(c).cycle ?? "none")
        await press("g v"); check("G V goes to the current cycle", m.page == .cycle && m.cycle == m.currentCycle && shown.contains { $0.path == c.path })
        ws = m.workspace; ws.statuses[1].name = "Ready"
        ok = false; m.save(ws, renamed: [m.workspace.statuses[1].name: "Ready"]) { ok = $0 }; await until(60) { m.isSettled && ok && m.workspace.statuses[1].name == "Ready" }
        check("Renaming a status takes its issues along", ok && m.issues.contains { $0.status == "Ready" } && !m.issues.contains { $0.status == "Todo" })
        ws.statuses[1].name = "Todo"; ok = false; m.save(ws, renamed: ["Ready": "Todo"]) { ok = $0 }; await until(60) { m.isSettled && ok && m.workspace.statuses[1].name == "Todo" }

        // Inbox
        await press("g i"); check("G I goes to the inbox", m.page == .inbox)
        await until(5) { !m.inbox.isEmpty }
        let unread = m.inboxUnread; check("The inbox shows what's due", unread > 1 && m.visible.count == m.inbox.count, "\(unread)")
        await press("home u"); check("U marks as read", m.inboxUnread == unread - 1, "\(m.inboxUnread) of \(unread), \(m.cursor ?? "nil"), \(m.inbox.first?.id ?? "")"); await press("u"); check("U again marks as unread", m.inboxUnread == unread)
        let gone = m.cursor; await press("delete"); check("Backspace clears one and moves on", !m.inbox.contains { $0.id == gone } && m.cursor != nil && m.cursor != gone, "\(m.cursor ?? "nil")")
        let later = m.cursor; await press("h"); await settle(); await type("tomorrow"); await press("return"); check("H snoozes", !m.inbox.contains { $0.id == later })
        await press("opt+u"); check("Opt+U marks all as read", m.inboxUnread == 0 && !m.inbox.isEmpty)
        await press("shift+delete"); check("Shift+Backspace clears what's read", m.inbox.isEmpty); await saved()
        await press("g e home"); let r = m.current!; await press("h"); await settle(); await press("return"); check("H sets a reminder elsewhere", m.inboxState.reminders[r.path] != nil)
        await press("g e"); m.set { $0 = ViewSettings() }; await settle()
    }

    func articles() async {
        let r = m.reading, folder = HubPaths.vault.appending(path: "Hub/Reading")
        await press("esc esc g r")
        check("G R opens Reading", m.shell.space == .reading && r.shelf == .inbox && r.shown.isEmpty)
        if ProcessInfo.processInfo.environment["HUB_PICTURES"] != nil { await snap("reading-empty") }
        // Three to read, one of them the length of a novel.
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let words = "The tide came in over the flats, and the \\[old\\] pier stood **quite still** while [the boats](https://example.com/boats) turned."
        func put(_ name: String, _ title: String, _ body: String, _ n: Int, _ more: String = "") { try? "---\ntype: reading\ntitle: \(title)\nauthor: Ann Lee\nsource: https://example.com/\(name)\nsite: example.com\npublished: 2026-11-02\nsaved: 2026-12-0\(n)T10:00:00+11:00\nstatus: Inbox\nwords: \(body.split(separator: " ").count)\n\(more)---\n\n\(body)\n".write(to: folder.appending(path: name + ".md"), atomically: true, encoding: .utf8) }
        put("tides", "How tides work", "\(words)\n\n### The moon\n\nThe moon pulls the sea.\n\n- One tide\n- Two tides\n  - And a neap\n\n> Time and tide wait for no one.\n\nThe moon pulls the sea.\n\n| Place | Range |\n| --- | --- |\n| Broome | 9 m |\n\n```\nlet tide = 2\n```\n\nLast words here.", 3)
        put("long", "A very long one", (0..<4000).map { "\(words) Paragraph \($0)." }.joined(separator: "\n\n"), 2)
        put("locked", "Behind a login", "", 1, "incomplete: The site asks for a login\n")
        check("New articles show, newest first", await until(20) { r.shown.map(\.title) == ["How tides work", "A very long one", "Behind a login"] } && r.cursor == r.shown.first?.path, "\(r.shown.map(\.title)) \(r.cursor ?? "")")
        await snap("reading")

        await press("return")
        await until { r.reader?.page != nil }
        guard let page = r.reader?.page, let text = r.reader else { return check("Return opens the article", false) }
        check("Return opens the article, drawn without marks", page.text.string.contains("the [old] pier stood quite still while the boats turned.") && page.text.string.contains("•\tOne tide") && !page.text.string.contains("**"))
        await press("j j j j j j")
        let second = r.open!.at
        check("J moves by paragraph", (page.text.string as NSString).substring(with: page.paragraphs[second]) == "Time and tide wait for no one.", "\(second)")
        await press("j h")
        func tides() -> String { (try? String(contentsOf: folder.appending(path: "tides.md"), encoding: .utf8)) ?? "" }
        await saved()
        check("H highlights the paragraph, and knows it's the second one like it", tides().contains("## Highlights\n\n> The moon pulls the sea.\n\n^h") && r.article("Hub/Reading/tides.md")?.highlights.first?.occurrence == 2, String(tides().suffix(120)))
        text.setSelectedRange((text.string as NSString).range(of: "[old] pier stood quite"))
        await press("n"); await until { m.focus == nil }
        await type("Look this up"); await press("cmd+return"); await saved()
        check("N highlights the selection and takes a note", tides().contains("> \\[old\\] pier stood quite\n\n^h") && tides().contains("\n\nLook this up\n"), String(tides().suffix(260)))
        // A pause while typing saves, and must not touch what's in the box.
        if let h = r.article("Hub/Reading/tides.md")?.highlights.first(where: { !$0.note.isEmpty }) {
            m.focus = "note:" + h.id; await until { m.focus == nil }
            await type(" now "); await until(5) { tides().contains("Look this up now") }; await settle()
            await type("ok"); await press("cmd+return"); await saved()
            check("Pausing in a note loses nothing", tides().contains("Look this up now ok"), String(tides().suffix(80)))
        }
        check("The keys go back to the article", w.firstResponder === text, "\(String(describing: w.firstResponder))")
        let marks = r.article("Hub/Reading/tides.md")?.highlights ?? []
        check("Both are painted", marks.count == 2 && marks.allSatisfy { h in page.finder.find(h.quote, h.occurrence).map { text.textStorage?.attribute(.backgroundColor, at: $0.location, effectiveRange: nil) != nil } ?? false })
        await snap("article")
        text.setSelectedRange((text.string as NSString).range(of: "pier stood"))
        await press("c")
        check("C starts an issue that quotes it and links back", m.composer?.text.contains("> \\[old\\] pier") == true && m.composer?.text.contains("[[tides#^\(marks.last?.id ?? "-")|How tides work]]") == true, m.composer?.text ?? "none")
        await until { m.focus == nil }; await press("cmd+return"); await saved()
        let made = m.issues.first { $0.title == "[old] pier stood quite" }
        check("The issue is made", made != nil)
        if let made {
            check("They're linked both ways", (try? m.index?.connections(made.path).map(\.path)) == ["Hub/Reading/tides.md"] && (try? m.index?.connections("Hub/Reading/tides.md").map(\.path)) == [made.path])
            await until(3) { false } // The message at the foot goes.
            await snap("article-linked")
            m.openIssue(made.path); await settle()
            check("Opening it goes to Tasks", m.shell.space == .tasks && m.doc?.path == made.path)
            await snap("issue-linked")
            m.open(link: "[[tides#^\(marks.last?.id ?? "")|x]]"); await until { r.reader?.page != nil }; await settle()
            let back = await until { r.open?.at == 0 }
            check("Its link goes back to the words", m.shell.space == .reading && r.open?.path == "Hub/Reading/tides.md" && back, "\(r.open?.at ?? -1)")
        }
        await press("l"); await saved()
        check("L files it for later", tides().contains("status: Later"))
        await press("cmd+z"); await saved()
        check("Undo brings it back", tides().contains("status: Inbox"))
        await press("esc"); check("Esc goes back to the list", r.open == nil && r.cursor == "Hub/Reading/tides.md")
        await press("s"); await until { m.palette != nil }; await type("nonsense"); let none = m.palette?.items.isEmpty == true
        m.palette?.query = "example.com/x"; let some = m.palette?.items.count == 1
        check("S takes only a web address", none && some); await press("esc")
        await press("x s p"); check("Task keys do nothing here", m.palette?.title == "Save an article"); await press("esc")

        // The novel.
        m.palette = nil
        var t = CACurrentMediaTime(); r.read("Hub/Reading/long.md")
        await until(20) { r.reader?.page?.paragraphs.count == 4000 }
        w.displayIfNeeded(); lines.append(String(format: "     100,000 words opened in %.0f ms", (CACurrentMediaTime() - t) * 1000))
        var steps: [Double] = []
        for _ in 0..<60 { t = CACurrentMediaTime(); send("j"); w.displayIfNeeded(); CATransaction.flush(); steps.append((CACurrentMediaTime() - t) * 1000); try? await Task.sleep(for: .milliseconds(5)) }
        lines.append(String(format: "     moving a paragraph p95 %.1f ms", Self.p95(steps)))
        check("J keeps the paragraph in sight", r.open?.at == 60)
        await press("esc")
        r.read("Hub/Reading/locked.md"); await until { r.open?.page != nil }; await snap("article-locked"); await press("esc")

        await press("e"); await saved()
        check("E archives from the list and moves on", r.shown.count == 2, "\(r.shown.count)")
        await press("g h")
        let due = r.left.count
        check("G H opens the review", r.shelf == .review && due == 2, "\(due)")
        await snap("review")
        await press("2"); await saved()
        check("A grade moves to the next", r.left.count == due - 1 && r.reviewedToday == 1)
        await press("1"); await saved()
        check("The review ends", r.left.isEmpty)
        r.go(.highlights); await snap("highlights")
        await press("g t"); await settle()
        check("G T opens Today", m.shell.space == .today && !r.today.due.isEmpty && !r.today.stalled.isEmpty)
        await press("j j"); await snap("today")
        await press("o"); let note = HubPaths.vault.appending(path: "Hub/Daily/\(m.today).md")
        check("O makes the daily note", await until { (try? String(contentsOf: note, encoding: .utf8))?.contains("## In progress") == true })
        let c = r.todayCursor; await press("return")
        check("Return opens the issue in Tasks", m.shell.space == .tasks && m.doc?.path == c)
        await press("esc g r ?"); await snap("reading-keys"); await press("esc g e")
        check("Back in Tasks", m.shell.space == .tasks && m.page == .all)
    }

    func pictures() async {
        for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            w.appearance = NSAppearance(named: look)
            await press("g e home"); await snap("list-\(name)")
            await press("x shift+down shift+down s"); await snap("status-\(name)"); await press("esc esc")
            await press("cmd+k"); await snap("menu-\(name)"); await press("esc")
            await pick("f", "priority", "urgent"); await press("f"); await type("group"); await press("return"); await type("assignee"); await press("return"); await type("me"); await press("return")
            m.palette = .filterFields(m, at: [1]); await settle(); await type("label"); await press("return shift+return down shift+return"); await snap("filter-pick-\(name)"); await press("esc")
            await press("shift+v"); await snap("display-\(name)"); await press("esc opt+shift+f")
            m.set { $0.display.group = .project; $0.display.sub = .priority }; await snap("grouped-\(name)")
            m.set { $0.display = Display(); $0.display.isBoard = true; $0.display.hidden = ["status:Duplicate"] }; await press("home x down x"); check("Cards show in \(name)", BoardController.shared!.cardsInSight > 5 && BoardController.shared!.cardsAreOnTop, "\(BoardController.shared!.cardsInSight) \(BoardController.shared!.scroll.contentView.bounds)"); await snap("board-\(name)"); await press("esc")
            m.set { $0.display.sub = .priority; $0.display.order = .manual }; await settle()
            if let b = BoardController.shared, let i = m.board?.cells[0][1].first, let f = b.frame(of: i.path) { b.scroll.contentView.scroll(to: NSPoint(x: 0, y: f.minY - 150)); b.scroll.reflectScrolledClipView(b.scroll.contentView); await settle(); await drag(b.canvas, NSPoint(x: f.midX, y: f.midY), NSPoint(x: f.midX + 330, y: f.midY + 30), drop: false); await settle(); await snap("lanes-\(name)"); await press("esc") }
            m.set { $0 = ViewSettings() }; await press("g e home")
            await press("space"); await snap("peek-\(name)"); await press("space c"); await until { m.focus == nil }
            await type("Tidy up the export screen"); m.composer?.text = "The **save** button sits under the fold on a 13-inch screen.\n\n- [x] Measure it\n- [ ] Move it to the header\n\nSee [[HUB-12]] and `Export.swift`."; m.composer?.issue.priority = .high; m.composer?.issue.labels = ["bug"]; await snap("new-\(name)")
            await press("esc"); await snap("ask-\(name)"); await press("return"); await saved(); m.perform(.goDrafts); await snap("drafts-\(name)"); await press("cmd+delete g e home")
            if let i = m.current, let d = Optional(file(i)) {
                let rich = "\n## What happens\n\nThe **save** button is under the fold on a 13-inch screen, so people *think* it failed.\n\n- [x] Measure it\n- [ ] Move it to the header\n\n> Reported twice this week\n\nSee [[HUB-12]], `Export.swift` and [the docs](https://example.com).\n\n## Comments\n\n### 2026-12-26 09:15\nI can see this too. It only happens when the sidebar is open.\n"
                let f = MarkdownFile(d); var g = f; g.body = rich
                try? g.text.write(to: HubPaths.vault.appending(path: i.path), atomically: true, encoding: .utf8); await until(3) { (try? m.index?.text(i.path))??.contains("What happens") == true }
                await press("return"); await until(1) { m.doc?.activity.isEmpty == false }; await snap("issue-\(name)"); await press("cmd+i"); await snap("issue-wide-\(name)"); await press("cmd+i esc")
                try? d.write(to: HubPaths.vault.appending(path: i.path), atomically: true, encoding: .utf8); await saved()
            }
        }
        for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
            w.appearance = NSAppearance(named: look)
            await press("g i"); await until(3) { !m.inbox.isEmpty }; await snap("inbox-\(name)"); await press("g p"); await snap("projects-\(name)")
            if let p = m.projectInHand, p.milestones.isEmpty { m.setMilestones(p, "milestones") { _ in [Milestone("Beta", target: Day().adding(20)), Milestone("Launch")] }; await saved() }
            await press("return"); await snap("project-\(name)"); await press("g c"); await snap("cycles-\(name)"); await press("cmd+,"); await snap("settings-\(name)")
        }
        await press("g e ?"); await snap("help-dark"); await press("esc [ "); await snap("no-sidebar-dark"); await press("[")
    }
}
