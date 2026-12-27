import AppKit
import HubCore
import SwiftUI

/// The issue list. An AppKit table with drawn rows, so thousands scroll smoothly.
struct IssueList: NSViewRepresentable {
    let model: TaskModel, rows: [Row], cursor: String?, selection: Set<String>, projects: [String: String], problems: [String: String], display: Display

    func makeCoordinator() -> IssueListController { IssueListController(model) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }
    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update(rows, cursor, selection, projects, problems, display) }
}

final class IssueListController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    static weak var shared: IssueListController? // For the self-test.
    static let rowHeight: CGFloat = 40, groupHeight: CGFloat = 36
    let model: TaskModel, table = IssueTable(), scroll = NSScrollView()
    private(set) var rows: [Row] = [], cursor: String?, selection: Set<String> = [], projects: [String: String] = [:], problems: [String: String] = [:], display = Display()
    private(set) var updates = 0

    init(_ model: TaskModel) {
        self.model = model
        super.init()
        Self.shared = self
        let column = NSTableColumn(identifier: .init("issue"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = nil
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.intercellSpacing = .zero
        table.allowsTypeSelect = false
        table.floatsGroupRows = true
        table.backgroundColor = Theme.back
        table.dataSource = self
        table.delegate = self
        table.owner = self
        table.setAccessibilityLabel("Issues")
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.backgroundColor = Theme.back
    }

    func update(_ rows: [Row], _ cursor: String?, _ selection: Set<String>, _ projects: [String: String], _ problems: [String: String], _ display: Display) {
        let moved = cursor != self.cursor, same = rows.count == self.rows.count && zip(rows, self.rows).allSatisfy { $0.id == $1.id }
        (self.rows, self.cursor, self.selection, self.projects, self.problems) = (rows, cursor, selection, projects, problems)
        self.display = display
        if same { table.enumerateAvailableRowViews { view, n in (view.view(atColumn: 0) as? RowView)?.fill(self, n) } } else { table.reloadData() }
        if moved || !same, let n = rows.firstIndex(where: { $0.id == cursor }) { show(n) }
        updates += 1
    }

    /// Scrolls just far enough, allowing for the group name that stays at the top.
    private func show(_ n: Int) {
        let r = table.rect(ofRow: n), seen = table.visibleRect
        if r.minY < seen.minY + Self.groupHeight { table.scroll(NSPoint(x: 0, y: max(0, r.minY - Self.groupHeight))) }
        else if r.maxY > seen.maxY { table.scroll(NSPoint(x: 0, y: r.maxY - seen.height)) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { rows[row].issue == nil ? Self.groupHeight : Self.rowHeight }
    /// Only the outer groups stay at the top while their issues scroll by.
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { if case .group(_, let key, _, _) = rows[row] { !key.contains("/") || !isNested(key) } else { false } }
    /// A project's file name could hold a slash too.
    func isNested(_ key: String) -> Bool { model.sections.contains { s in key.hasPrefix(s.id + "/") && s.subs.contains { s.id + "/" + $0.id == key } } }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PlainRow() }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("row"), view = table.makeView(withIdentifier: id, owner: nil) as? RowView ?? RowView()
        view.identifier = id
        view.fill(self, row)
        return view
    }
}

/// Without this the group rows get the system's own background.
private final class PlainRow: NSTableRowView {
    override func drawBackground(in dirtyRect: NSRect) { Theme.back.setFill(); dirtyRect.fill() }
    override func drawSeparator(in dirtyRect: NSRect) {}
}

final class IssueTable: NSTableView {
    weak var owner: IssueListController?
    private(set) var hovered = -1
    override var acceptsFirstResponder: Bool { true }
    /// The window has already dealt with any key that means something.
    override func keyDown(with event: NSEvent) {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self && $0.userInfo?["hub"] != nil }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: ["hub": true]))
    }
    override func mouseMoved(with event: NSEvent) { hover(row(at: convert(event.locationInWindow, from: nil))) }
    override func mouseExited(with event: NSEvent) { hover(-1) }
    private func hover(_ n: Int) {
        guard n != hovered else { return }
        let old = hovered
        hovered = n
        for r in [old, n] where r >= 0 && r < numberOfRows { view(atColumn: 0, row: r, makeIfNecessary: false)?.needsDisplay = true }
    }

    private var pressed: (issue: Issue, at: NSPoint)?, drag: Drag?, landing: (groups: [IssueGroup], cell: [Issue], at: Int)?

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let at = convert(event.locationInWindow, from: nil), n = row(at: at)
        guard let owner, owner.rows.indices.contains(n) else { return }
        let model = owner.model, place = RowView.Places(owner.display)
        func hits(_ r: NSRect?) -> Bool { r.map { $0.minX - 4...$0.maxX + 4 ~= at.x } ?? false }
        switch owner.rows[n] {
        case .group(_, let key, _, _): if at.x > bounds.maxX - 44 { model.compose(in: model.group(key)?.groups ?? []) } else { model.toggle(group: key) }
        case .issue(let i):
            if event.modifierFlags.contains(.shift) { return model.select(through: i.path) }
            model.cursor = i.path
            if event.modifierFlags.contains(.command) || at.x < RowView.tick.maxX + 4 { model.perform(.select) }
            else if hits(place.priority) { model.palette = .priority(model, [i]) }
            else if hits(place.status) { model.palette = .status(model, [i]) }
            // It opens when the button comes up, unless it was dragged first.
            else { pressed = (i, at) }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let owner, let pressed else { return }
        let at = convert(event.locationInWindow, from: nil)
        if drag == nil, hypot(at.x - pressed.at.x, at.y - pressed.at.y) > 4, let n = owner.rows.firstIndex(where: { $0.id == pressed.issue.path }) {
            let model = owner.model
            drag = Drag(model.selection.contains(pressed.issue.path) ? model.targets : [pressed.issue], in: self, picture: rect(ofRow: n).insetBy(dx: 6, dy: 1), from: pressed.at) { [weak self] in self?.aim($0) }
            model.cancelDrag = { [weak self] in self?.stop() ?? false }
        }
        drag?.move(to: event.locationInWindow)
    }

    override func mouseUp(with event: NSEvent) {
        guard let owner, let pressed else { return }
        let (drag, landing) = (drag, landing)
        stop()
        guard let drag else { return owner.model.openIssue(pressed.issue.path) }
        if let landing { owner.model.drop(drag.issues, into: landing.groups, landing.cell, at: landing.at) }
    }

    /// Ends the drag with nothing moved. False if there wasn't one.
    @discardableResult private func stop() -> Bool {
        let was = drag != nil
        drag?.end()
        (drag, pressed, landing) = (nil, nil, nil)
        owner?.model.cancelDrag = nil
        return was
    }

    private func aim(_ p: NSPoint) {
        guard let owner, !owner.rows.isEmpty else { return }
        let model = owner.model, n = min(max(p.y < 0 ? 0 : row(at: NSPoint(x: 20, y: p.y)), -1), owner.rows.count - 1), row = n < 0 ? owner.rows.count - 1 : n
        let head = owner.rows[...row].lastIndex { $0.issue == nil }
        var key: String?
        if let head, case .group(_, let k, _, _) = owner.rows[head] { key = k }
        guard let (groups, issues) = model.group(key) else { return }
        let r = rect(ofRow: row), below = owner.rows[row].issue == nil || p.y > r.midY
        let at = owner.rows[row].issue == nil ? 0 : (issues.firstIndex { $0.path == owner.rows[row].id } ?? 0) + (below ? 1 : 0)
        landing = (groups, issues, at)
        if owner.display.order == .manual { drag?.show(NSRect(x: 14, y: (below ? r.maxY : r.minY) - 1, width: bounds.width - 28, height: 2), isLine: true) }
        // Only the group matters when something else decides the order.
        else if let head { drag?.show(rect(ofRow: head).insetBy(dx: 4, dy: 1), isLine: false) } else { drag?.show(nil, isLine: false) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let n = row(at: convert(event.locationInWindow, from: nil))
        guard let owner, owner.rows.indices.contains(n), let issue = owner.rows[n].issue else { return nil }
        return IssueMenu.make(issue, owner.model)
    }
}

final class RowView: DrawnView {
    static let tick = NSRect(x: 16, y: 0, width: 14, height: 14)
    /// Where things on the left go. What's switched off leaves no gap.
    struct Places {
        var priority: NSRect?, id: CGFloat?, status: NSRect?, title: CGFloat
        init(_ d: Display) {
            var x: CGFloat = 40
            if d.shows(.priority) { priority = NSRect(x: x, y: 0, width: 16, height: 16); x += 26 }
            if d.shows(.id) { id = x; x += 76 }
            if d.shows(.status) { status = NSRect(x: x, y: 0, width: 16, height: 16); x += 26 }
            title = x
        }
    }
    private var row: Row?, number = -1, isCursor = false, isTicked = false, anyTicked = false, project: String?, problem: String?, display = Display()
    private weak var owner: IssueListController?

    func fill(_ owner: IssueListController, _ n: Int) {
        guard owner.rows.indices.contains(n) else { return }
        let new = owner.rows[n], id = new.id
        let project = new.issue?.project.map { owner.projects[$0] ?? $0 }
        guard new != row || n != number || isCursor != (id == owner.cursor) || isTicked != owner.selection.contains(id) || anyTicked == owner.selection.isEmpty || project != self.project || owner.problems[id] != problem || owner.display != display else { return }
        (problem, display) = (owner.problems[id], owner.display)
        toolTip = problem
        (self.owner, row, number, isCursor, isTicked, anyTicked, self.project) = (owner, new, n, id == owner.cursor, owner.selection.contains(id), !owner.selection.isEmpty, project)
        needsDisplay = true
        setAccessibilityElement(true)
        switch new {
        case .group(let s, _, let count, let shut):
            setAccessibilityRole(.button)
            setAccessibilityLabel("\(s.name), \(count) \(count == 1 ? "issue" : "issues"), \(shut ? "collapsed" : "expanded")")
        case .issue(let i):
            setAccessibilityRole(.staticText)
            setAccessibilityLabel(Self.words(i, project: project, problem: problem, isTicked: isTicked, isCursor: isCursor))
        }
    }
    override func accessibilityPerformPress() -> Bool {
        guard let row, let model = owner?.model else { return false }
        if case .group(_, let key, _, _) = row { model.toggle(group: key) } else { model.openIssue(row.id) }
        return true
    }

    override func draw(_ dirty: NSRect) {
        guard let row, let workspace = owner?.model.workspace else { return }
        strip = 0...bounds.height
        switch row {
        case .group(let g, let key, let count, let shut):
            // A group within a group is set in and has no band behind it.
            let inner = owner?.isNested(key) == true, x: CGFloat = inner ? 24 : 0
            (inner ? Theme.back : Theme.group).setFill(); bounds.fill()
            draw(shut ? Self.shut : Self.open, in: Self.tick.offsetBy(dx: x, dy: 0))
            draw(g.icon, workspace, in: NSRect(x: 40 + x, y: 0, width: 16, height: 16))
            let name = text(g.name, inner ? Self.title : Self.strong, inner ? Theme.dim : Theme.text), w = min(ceil(name.width), bounds.width - 190 - x)
            draw(name, x: 66 + x, width: w + 1)
            draw(text("\(count)", Self.digits, Theme.faint), x: 66 + x + w + 8, width: 60)
            draw(Self.plus, in: NSRect(x: bounds.maxX - 38, y: 0, width: 18, height: 18))
        case .issue(let i): draw(i, workspace)
        }
    }

    private func draw(_ i: Issue, _ workspace: Workspace) {
        let hovered = (superview?.superview as? IssueTable)?.hovered == number
        Theme.back.setFill(); bounds.fill()
        if isTicked { Theme.ticked.setFill(); bounds.fill() }
        if isCursor || hovered {
            // The highlight floats inside the row instead of running edge to edge.
            (isCursor ? (isTicked ? Theme.accent.withAlphaComponent(0.14) : Theme.cursor) : isTicked ? .clear : Theme.hover).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 6, dy: 1), xRadius: 8, yRadius: 8).fill()
        }
        if isTicked || hovered || anyTicked {
            Self.drawTick(centred(Self.tick), on: isTicked)
        }
        let isOver = workspace.category(i.status).isClosed
        let at = Places(display)
        if let r = at.priority { Icons.drawPriority(i.priority, in: centred(r)) }
        if let x = at.id { draw(text(i.id, Self.digits, Theme.faint), x: x, width: 72) }
        if let r = at.status { Icons.drawStatus(workspace.status(i.status) ?? Status(name: i.status, category: .backlog), workspace, in: centred(r)) }

        // The right side is laid out from its edge inwards. The title gets what's left, and at least 40% of the row.
        var right = bounds.maxX - 20
        let least = at.title + bounds.width * 0.4
        func place(_ width: CGFloat, gap: CGFloat = 6, _ body: (CGFloat) -> Void) { guard right - width > least else { return }; right -= width; body(right); right -= gap }
        func pill(_ p: Pill) { place(p.width) { draw(p, x: $0) } }
        func plain(_ words: String, _ color: NSColor) { let s = text(words, Self.small, color), w = ceil(s.width) + 1; place(w, gap: 10) { draw(s, x: $0, width: w) } }
        if display.shows(.assignee) { place(18, gap: 10) { x in Icons.drawPerson(i.assignee, in: centred(NSRect(x: x, y: 0, width: 18, height: 18))) } }
        if problem != nil { pill(Pill("Needs fixing", icon: Self.fix, color: Theme.amber)) }
        for (p, value) in [(Property.updated, i.updated), (.created, i.created)] where display.shows(p) { if let d = Day(value) { plain(Self.day(d, Day()), Theme.faint) } }
        if display.shows(.due), let due = Self.due(i, workspace) { plain(due.words, due.color) }
        if display.shows(.estimate), let e = i.estimate { pill(Pill(e.formatted())) }
        if display.shows(.cycle), let c = i.cycle { pill(Pill(c, icon: Self.turn)) }
        if display.shows(.project), let project { pill(Pill(project, icon: Self.cube)) }
        if display.shows(.labels) {
            if i.labels.count > 3 { pill(Pill("+\(i.labels.count - 3)")) }
            for l in i.labels.prefix(3).reversed() { pill(Pill(l, dot: Theme.label(l), most: 110)) }
        }
        draw(text(i.title, Self.title, isOver ? Theme.dim : Theme.text), x: at.title, width: max(40, right - at.title - 8))
    }
}
