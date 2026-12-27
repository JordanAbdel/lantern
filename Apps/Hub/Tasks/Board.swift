import AppKit
import HubCore
import SwiftUI

/// Issues as cards in columns. AppKit, with only the cards in sight made, so thousands scroll smoothly.
struct BoardView: NSViewRepresentable {
    let model: TaskModel, board: Board, cursor: String?, selection: Set<String>, display: Display, projects: [String: String], problems: [String: String]
    func makeCoordinator() -> BoardController { BoardController(model) }
    func makeNSView(context: Context) -> NSScrollView { context.coordinator.scroll }
    func updateNSView(_ view: NSScrollView, context: Context) { context.coordinator.update(self) }
}

final class BoardController: NSObject {
    static weak var shared: BoardController? // For the keyboard and the self-test.
    static let width: CGFloat = 300, gap: CGFloat = 10, head: CGFloat = 46, lane: CGFloat = 36, edge: CGFloat = 12
    let model: TaskModel, scroll = NSScrollView(), canvas = BoardCanvas()
    private let heads = NSView()
    fileprivate(set) var board = Board(), cursor: String?, selection: Set<String> = [], display = Display(), projects: [String: String] = [:], problems: [String: String] = [:]
    private var cards: [String: CardView] = [:], spare: [CardView] = [], columnHeads: [ColumnHead] = [], backs: [ColumnBack] = [], laneHeads: [LaneHead] = [], hidden: [HiddenRow] = []
    /// The top of each lane's cards, and where each card starts and ends within a cell.
    private(set) var laneTops: [CGFloat] = [], laneEnds: [CGFloat] = [], spans: [[[ClosedRange<CGFloat>]]] = []

    init(_ model: TaskModel) {
        self.model = model
        super.init()
        Self.shared = self
        canvas.owner = self
        canvas.setAccessibilityElement(true)
        canvas.setAccessibilityRole(.group)
        canvas.setAccessibilityLabel("Board")
        scroll.documentView = canvas
        (scroll.hasVerticalScroller, scroll.hasHorizontalScroller, scroll.backgroundColor) = (true, true, Theme.back)
        scroll.addFloatingSubview(heads, for: .vertical)
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(tile), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(resized), name: NSView.frameDidChangeNotification, object: scroll.contentView)
    }

    func update(_ v: BoardView) {
        let moved = v.cursor != cursor, laid = v.board != board || v.display != display || v.problems != problems || v.projects != projects
        (board, cursor, selection, display, projects, problems) = (v.board, v.cursor, v.selection, v.display, v.projects, v.problems)
        if laid { layout() }
        tile()
        for c in cards.values { c.fill(self) }
        if moved { show() }
    }

    // MARK: Layout

    static func x(_ column: Int) -> CGFloat { edge + CGFloat(column) * (width + gap) }
    @objc private func resized() { size(); tile() }

    private func layout() {
        var y = Self.head
        let hasLanes = board.lanes.first.flatMap(\.self) != nil
        (laneTops, laneEnds) = ([], [])
        spans = board.columns.map { _ in [] }
        for l in board.lanes.indices {
            if hasLanes { y += Self.lane }
            laneTops.append(y)
            var end = y
            for c in board.columns.indices {
                var at = y
                spans[c].append(board.cells[c][l].map { i in let h = CardView.height(i, self); defer { at += h + 8 }; return at...(at + h) })
                end = max(end, at)
            }
            y = max(end, y + (hasLanes ? 24 : 0)) + (hasLanes ? 10 : 0)
            laneEnds.append(y)
        }
        // Headings and backgrounds are few, so they're simply made again.
        for v in columnHeads + laneHeads + hidden as [NSView] { v.removeFromSuperview() }
        for v in backs { v.removeFromSuperview() }
        backs = board.columns.indices.map { _ in ColumnBack() }
        // Each goes under the one before, so the first is the top one. Cards go above it.
        for b in backs { canvas.addSubview(b, positioned: .below, relativeTo: nil) }
        columnHeads = board.columns.indices.map { ColumnHead(self, $0) }
        for h in columnHeads { heads.addSubview(h) }
        laneHeads = hasLanes ? board.lanes.indices.compactMap { l in board.lanes[l].map { LaneHead(self, $0, board.cells.reduce(0) { $0 + $1[l].count }) } } : []
        for h in laneHeads { canvas.addSubview(h) }
        hidden = board.hidden.map { HiddenRow(self, $0.group, $0.issues.count) }
        for (n, h) in hidden.enumerated() { h.frame = NSRect(x: Self.x(board.columns.count), y: 8 + CGFloat(n) * 34, width: 220, height: 30); canvas.addSubview(h) }
        size()
    }

    private func size() {
        let clip = scroll.contentView.bounds.size, right = Self.x(board.columns.count) + (hidden.isEmpty ? 0 : 230)
        canvas.setFrameSize(NSSize(width: max(right, clip.width), height: max((laneEnds.last ?? 0) + Self.edge, clip.height)))
        heads.frame = NSRect(x: 0, y: 0, width: Self.x(board.columns.count), height: Self.head)
        for (n, h) in columnHeads.enumerated() { h.frame = NSRect(x: Self.x(n) - (n == 0 ? Self.edge : 0), y: 0, width: Self.width + Self.gap + (n == 0 ? Self.edge : 0), height: Self.head) }
        for (n, b) in backs.enumerated() { b.frame = NSRect(x: Self.x(n), y: Self.head - 6, width: Self.width, height: canvas.frame.height - Self.head - 2) }
    }

    /// Makes the cards that have come into sight and lets go of those that have left.
    @objc func tile() {
        let sight = scroll.contentView.bounds, seen = sight.insetBy(dx: -40, dy: -120)
        guard sight.width > 0, spans.count == board.columns.count else { return }
        var wanted: [(Issue, NSRect)] = []
        for c in board.columns.indices where Self.x(c) < seen.maxX && Self.x(c) + Self.width > seen.minX {
            for l in board.lanes.indices {
                let s = spans[c][l]
                // The first card that ends below the top of what's in sight.
                var low = 0, high = s.count
                while low < high { let mid = (low + high) / 2; if s[mid].upperBound < seen.minY { low = mid + 1 } else { high = mid } }
                while low < s.count, s[low].lowerBound < seen.maxY {
                    wanted.append((board.cells[c][l][low], NSRect(x: Self.x(c) + 6, y: s[low].lowerBound, width: Self.width - 12, height: s[low].upperBound - s[low].lowerBound)))
                    low += 1
                }
            }
        }
        let keep = Set(wanted.map(\.0.path))
        for (path, card) in cards where !keep.contains(path) { card.isHidden = true; spare.append(card); cards[path] = nil }
        for (issue, frame) in wanted {
            let card = cards[issue.path] ?? spare.popLast() ?? { let c = CardView(); canvas.addSubview(c, positioned: .above, relativeTo: backs.first); return c }()
            cards[issue.path] = card
            if card.isHidden { card.isHidden = false }
            if card.frame != frame { card.frame = frame }
            card.issue = issue
            let alpha = faded.contains(issue.path) ? 0.35 : 1
            if card.alphaValue != alpha { card.alphaValue = alpha }
            card.fill(self)
        }
        for (l, h) in laneHeads.enumerated() { h.frame = NSRect(x: sight.minX, y: laneTops[l] - Self.lane, width: sight.width, height: Self.lane) }
    }

    func frame(of path: String) -> NSRect? {
        guard let at = board.find(path), spans.count > at.column else { return nil }
        let s = spans[at.column][at.lane][at.at]
        return NSRect(x: Self.x(at.column) + 6, y: s.lowerBound, width: Self.width - 12, height: s.upperBound - s.lowerBound)
    }

    /// Scrolls just far enough to see the highlighted card, allowing for the headings.
    private func show() {
        guard let cursor, let f = frame(of: cursor) else { return }
        let seen = scroll.contentView.bounds, top = Self.head + (laneHeads.isEmpty ? 0 : Self.lane)
        var to = seen.origin
        if f.minY < seen.minY + top { to.y = max(0, f.minY - top) } else if f.maxY + 10 > seen.maxY { to.y = f.maxY + 10 - seen.height }
        if f.minX - 18 < seen.minX { to.x = max(0, f.minX - 18) } else if f.maxX + 18 > seen.maxX { to.x = f.maxX + 18 - seen.width }
        guard to != seen.origin else { return }
        scroll.contentView.scroll(to: to)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    func issue(at p: NSPoint) -> Issue? {
        for c in board.columns.indices where Self.x(c) + 6...Self.x(c) + Self.width - 6 ~= p.x {
            for l in board.lanes.indices { if let n = spans[c][l].firstIndex(where: { $0 ~= p.y }) { return board.cells[c][l][n] } }
        }
        return nil
    }

    /// The cell a point is in, however far outside it is, and how many of its cards are above the point.
    func cell(at p: NSPoint) -> (column: Int, lane: Int, at: Int)? {
        guard !board.columns.isEmpty else { return nil }
        let c = min(max(Int((p.x - Self.edge) / (Self.width + Self.gap)), 0), board.columns.count - 1)
        let l = laneEnds.firstIndex { p.y < $0 } ?? board.lanes.count - 1
        return (c, l, spans[c][l].count { ($0.lowerBound + $0.upperBound) / 2 < p.y })
    }
    func groups(_ column: Int, _ lane: Int) -> [IssueGroup] { [board.columns[column]] + (board.lanes[lane].map { [$0] } ?? []) }

    /// Cards that are being dragged are pale where they were.
    fileprivate var faded: Set<String> = [] { didSet { if faded != oldValue { tile() } } }
    var cardsInSight: Int { cards.values.count { !$0.isHidden && $0.superview === canvas && $0.alphaValue == 1 && $0.frame.intersects(canvas.visibleRect) } }
    /// For the self-test: no column's background covers a card.
    var cardsAreOnTop: Bool { let v = canvas.subviews; return (v.lastIndex { $0 is ColumnBack } ?? -1) < (v.firstIndex { $0 is CardView } ?? 0) }
}

/// Takes every click for the cards, so a card can come and go under a drag.
final class BoardCanvas: NSView {
    /// The groups that are marked as where a drag would land.
    private var names: [String] = []
    fileprivate weak var owner: BoardController?
    private(set) var hovered: String?
    private var pressed: (issue: Issue, at: NSPoint)?, drag: Drag?, target: (column: Int, lane: Int, at: Int)?
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {}

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.filter { $0.owner === self }.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseMoved(with event: NSEvent) { hover(owner?.issue(at: convert(event.locationInWindow, from: nil))?.path) }
    override func mouseExited(with event: NSEvent) { hover(nil) }
    private func hover(_ path: String?) { if path != hovered { hovered = path; owner?.tile() } }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let at = convert(event.locationInWindow, from: nil)
        guard let owner, let i = owner.issue(at: at), let f = owner.frame(of: i.path) else { return }
        let model = owner.model
        if event.modifierFlags.contains(.shift) { return model.select(through: i.path) }
        model.cursor = i.path
        if event.modifierFlags.contains(.command) { return model.perform(.select) }
        // The status icon in front of the title is a button.
        if owner.display.shows(.status), NSRect(x: f.minX + 8, y: f.minY + CardView.titleTop(owner.display) - 4, width: 26, height: 26).contains(at) { model.palette = .status(model, [i]); return }
        pressed = (i, at)
    }
    override func mouseDragged(with event: NSEvent) {
        guard let owner, let pressed else { return }
        let at = convert(event.locationInWindow, from: nil), model = owner.model
        if drag == nil, hypot(at.x - pressed.at.x, at.y - pressed.at.y) > 4, let f = owner.frame(of: pressed.issue.path) {
            let d = Drag(model.selection.contains(pressed.issue.path) ? model.targets : [pressed.issue], in: self, picture: f, from: pressed.at) { [weak self] in self?.aim($0) }
            drag = d
            model.cancelDrag = { [weak self] in self?.stop() ?? false }
        }
        if let drag { drag.move(to: event.locationInWindow); owner.faded = Set(drag.issues.map(\.path)) }
    }
    override func mouseUp(with event: NSEvent) {
        guard let owner, let pressed else { return }
        // The board may have changed while the pointer was still, so it's aimed again. It has to be the group that was shown.
        let shown = names
        if drag != nil { aim(convert(event.locationInWindow, from: nil)) }
        let (drag, target, same) = (drag, target, shown == names)
        stop()
        guard let drag else { return owner.model.openIssue(pressed.issue.path) }
        guard same else { return owner.model.say("The board changed just then, so nothing was moved") }
        if let t = target, owner.board.columns.indices.contains(t.column), owner.board.lanes.indices.contains(t.lane) { owner.model.drop(drag.issues, into: owner.groups(t.column, t.lane), owner.board.cells[t.column][t.lane], at: t.at) }
    }
    @discardableResult private func stop() -> Bool {
        let was = drag != nil
        drag?.end()
        (drag, pressed, target, names) = (nil, nil, nil, [])
        owner?.faded = []
        owner?.model.cancelDrag = nil
        return was
    }
    private func aim(_ p: NSPoint) {
        guard let owner, let t = owner.cell(at: p) else { return }
        target = t
        names = owner.groups(t.column, t.lane).map(\.id)
        let x = BoardController.x(t.column), spans = owner.spans[t.column][t.lane], top = owner.laneTops[t.lane]
        if owner.display.order == .manual {
            let y = spans.isEmpty ? top : t.at < spans.count ? spans[t.at].lowerBound - 5 : spans.last!.upperBound + 3
            drag?.show(NSRect(x: x + 8, y: y, width: BoardController.width - 16, height: 2), isLine: true)
        } else {
            let end = t.lane == owner.laneEnds.count - 1 ? bounds.maxY - 8 : owner.laneEnds[t.lane]
            drag?.show(NSRect(x: x, y: top - 6, width: BoardController.width, height: max(30, end - top)), isLine: false)
        }
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let owner, let i = owner.issue(at: convert(event.locationInWindow, from: nil)) else { return nil }
        return IssueMenu.make(i, owner.model)
    }
}

private final class ColumnBack: NSView {
    override init(frame: NSRect) { super.init(frame: frame); wantsLayer = true; layer?.cornerRadius = 10 }
    required init?(coder: NSCoder) { nil }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Theme.group.cgColor }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A column's name, how many it has, and its two buttons.
final class ColumnHead: DrawnView {
    private unowned let owner: BoardController
    private let column: Int
    init(_ owner: BoardController, _ column: Int) {
        (self.owner, self.column) = (owner, column)
        super.init(frame: .zero)
        let g = owner.board.columns[column], n = owner.board.count(column)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(g.name), \(n) \(n == 1 ? "issue" : "issues")")
        setAccessibilityCustomActions([NSAccessibilityCustomAction(name: "New issue here") { [weak self] in self?.add(); return true }, NSAccessibilityCustomAction(name: "Hide this column") { [weak self] in self?.hideColumn(); return true }])
        toolTip = g.name
    }
    required init?(coder: NSCoder) { nil }
    private func add() { owner.model.compose(in: [owner.board.columns[column]]) }
    private func hideColumn() { owner.model.hide(column: owner.board.columns[column]) }
    private var end: CGFloat { bounds.maxX - BoardController.gap }

    override func draw(_ dirty: NSRect) {
        Theme.back.setFill(); bounds.fill()
        let g = owner.board.columns[column], x = column == 0 ? BoardController.edge : 0
        strip = 0...(bounds.height - 6)
        draw(g.icon, owner.model.workspace, in: NSRect(x: x + 8, y: 0, width: 16, height: 16))
        let name = text(g.name, Self.strong, Theme.text), w = min(ceil(name.width), end - x - 130)
        draw(name, x: x + 32, width: w + 1)
        draw(text("\(owner.board.count(column))", Self.digits, Theme.faint), x: x + 32 + w + 8, width: 50)
        draw(Self.hide, in: NSRect(x: end - 58, y: 0, width: 24, height: 24))
        draw(Self.plus, in: NSRect(x: end - 30, y: 0, width: 24, height: 24))
    }
    override func mouseDown(with event: NSEvent) {
        let x = convert(event.locationInWindow, from: nil).x
        if end - 31...end ~= x { add() } else if end - 60...end - 31 ~= x { hideColumn() }
    }
}

private final class LaneHead: DrawnView {
    private unowned let owner: BoardController
    private let group: IssueGroup, count: Int
    init(_ owner: BoardController, _ group: IssueGroup, _ count: Int) {
        (self.owner, self.group, self.count) = (owner, group, count)
        super.init(frame: .zero)
        setAccessibilityElement(true); setAccessibilityRole(.staticText); setAccessibilityLabel("\(group.name), \(count) \(count == 1 ? "issue" : "issues")")
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new { needsDisplay = true } }
    override func draw(_ dirty: NSRect) {
        Theme.back.setFill(); bounds.fill()
        strip = 0...bounds.height
        draw(group.icon, owner.model.workspace, in: NSRect(x: 20, y: 0, width: 16, height: 16))
        let name = text(group.name, Self.title, Theme.text), w = ceil(name.width)
        draw(name, x: 44, width: w + 1)
        draw(text("\(count)", Self.digits, Theme.faint), x: 44 + w + 8, width: 50)
    }
}

/// A column that's put away. A click brings it back.
private final class HiddenRow: DrawnView {
    private unowned let owner: BoardController
    private let group: IssueGroup, count: Int
    init(_ owner: BoardController, _ group: IssueGroup, _ count: Int) {
        (self.owner, self.group, self.count) = (owner, group, count)
        super.init(frame: .zero)
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel("Show the hidden column \(group.name), \(count) \(count == 1 ? "issue" : "issues")")
        toolTip = "Show this column"
    }
    required init?(coder: NSCoder) { nil }
    override func draw(_ dirty: NSRect) {
        Theme.group.setFill(); NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        strip = 0...bounds.height
        draw(group.icon, owner.model.workspace, in: NSRect(x: 8, y: 0, width: 16, height: 16))
        draw(text(group.name, Self.title, Theme.dim), x: 32, width: bounds.width - 80)
        draw(text("\(count)", Self.digits, Theme.faint), x: bounds.width - 40, width: 34)
    }
    private func show() { let id = group.id; owner.model.set { $0.display.hidden.removeAll { $0 == id } } }
    override func mouseDown(with event: NSEvent) { show() }
    override func accessibilityPerformPress() -> Bool { show(); return true }
}

final class CardView: DrawnView {
    var issue: Issue?
    private var drawn: Issue?, isCursor = false, isTicked = false, isHovered = false, project: String?, problem: String?, display = Display()
    private weak var owner: BoardController?
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        face.card = self
        face.contentsScale = window?.backingScaleFactor ?? 2
        layer?.addSublayer(face)
    }
    required init?(coder: NSCoder) { nil }

    /// The card's picture. As the board scrolls, AppKit has every card near it drawn again on every frame. It leaves this layer alone, so a card is drawn only when it changes.
    private nonisolated final class Face: CALayer {
        nonisolated(unsafe) weak var card: CardView?
        override func action(forKey event: String) -> (any CAAction)? { nil }
        override func draw(in c: CGContext) {
            if !contentsAreFlipped() { c.translateBy(x: 0, y: bounds.height); c.scaleBy(x: 1, y: -1) }
            nonisolated(unsafe) let c = c, card = card
            MainActor.assumeIsolated {
                guard let card else { return }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: true)
                card.effectiveAppearance.performAsCurrentDrawingAppearance { card.paint() }
                NSGraphicsContext.restoreGraphicsState()
            }
        }
    }
    private let face = Face()
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); face.setNeedsDisplay() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); if let s = window?.backingScaleFactor, s != face.contentsScale { face.contentsScale = s; face.setNeedsDisplay() } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func fill(_ owner: BoardController) {
        guard let issue else { return }
        let project = issue.project.map { owner.projects[$0] ?? $0 }, now = (issue.path == owner.cursor, owner.selection.contains(issue.path), issue.path == owner.canvas.hovered)
        guard issue != drawn || now != (isCursor, isTicked, isHovered) || project != self.project || owner.problems[issue.path] != problem || owner.display != display else { return }
        (self.owner, drawn, self.project, problem, display) = (owner, issue, project, owner.problems[issue.path], owner.display)
        (isCursor, isTicked, isHovered) = now
        toolTip = problem
        face.setNeedsDisplay()
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(Self.words(issue, project: project, problem: problem, isTicked: isTicked, isCursor: isCursor))
    }
    override func setFrameSize(_ s: NSSize) { let new = s != frame.size; super.setFrameSize(s); if new { face.frame = bounds; face.setNeedsDisplay() } }
    override func accessibilityPerformPress() -> Bool { guard let issue, let owner else { return false }; owner.model.openIssue(issue.path); return true }

    // MARK: Layout

    private static let line: CGFloat = 17, inside = BoardController.width - 12 - 24
    static func titleTop(_ d: Display) -> CGFloat { d.shows(.id) || d.shows(.assignee) ? 34 : 12 }
    private static func titleX(_ d: Display) -> CGFloat { d.shows(.status) ? 36 : 12 }
    private static var lines: [String: Int] = [:]
    /// Two lines at most. Measured once for each title, since every card's height is needed to lay the board out.
    private static func lines(_ title: String, _ d: Display) -> Int {
        let width = inside + 12 - titleX(d), key = "\(Int(width)) \(title)"
        if let n = lines[key] { return n }
        if lines.count > 20_000 { lines = [:] }
        let n = Line(title, Self.title, .black).width > width ? 2 : 1
        lines[key] = n
        return n
    }
    private static func pills(_ i: Issue, _ d: Display, project: String?, problem: String?, _ w: Workspace) -> [Pill] {
        var out: [Pill] = []
        if problem != nil { out.append(Pill("Needs fixing", icon: fix, color: Theme.amber)) }
        if d.shows(.due), let due = due(i, w) { out.append(Pill(due.words, color: due.color)) }
        if d.shows(.estimate), let e = i.estimate { out.append(Pill(e.formatted())) }
        if d.shows(.labels) { out += i.labels.map { Pill($0, dot: Theme.label($0), most: 110) } }
        if d.shows(.project), let project { out.append(Pill(project, icon: cube)) }
        if d.shows(.cycle), let c = i.cycle { out.append(Pill(c, icon: turn)) }
        let today = Day()
        if d.shows(.created), let c = Day(i.created) { out.append(Pill("Made " + day(c, today), color: Theme.faint)) }
        if d.shows(.updated), let u = Day(i.updated) { out.append(Pill("Updated " + day(u, today), color: Theme.faint)) }
        return out
    }
    private static func hasPills(_ i: Issue, _ d: Display, _ problem: String?) -> Bool {
        d.shows(.priority) || problem != nil || d.shows(.due) && i.due != nil || d.shows(.estimate) && i.estimate != nil || d.shows(.labels) && !i.labels.isEmpty || d.shows(.project) && i.project != nil || d.shows(.cycle) && i.cycle != nil || d.shows(.created) || d.shows(.updated)
    }
    static func height(_ i: Issue, _ o: BoardController) -> CGFloat {
        titleTop(o.display) + CGFloat(lines(i.title, o.display)) * line + (hasPills(i, o.display, o.problems[i.path]) ? 32 : 0) + 12
    }

    /// For a picture of the card, such as the one that follows the pointer in a drag.
    override func draw(_ dirty: NSRect) { paint() }
    private func paint() {
        guard let i = drawn, let workspace = owner?.model.workspace else { return }
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 9, yRadius: 9), isOver = workspace.category(i.status).isClosed
        (isTicked ? Theme.ticked : isCursor || isHovered ? Theme.cursor : Theme.card).setFill(); shape.fill()
        (isCursor || isTicked ? Theme.accent.withAlphaComponent(isCursor ? 0.75 : 0.35) : Theme.line).setStroke(); shape.stroke()
        strip = 10...28
        if display.shows(.id) { draw(text(i.id, Self.digits, Theme.faint), x: 12, width: 120) }
        if isTicked { Self.drawTick(centred(NSRect(x: bounds.maxX - (display.shows(.assignee) ? 52 : 26), y: 0, width: 14, height: 14)), on: true) }
        if display.shows(.assignee) { Icons.drawPerson(i.assignee, in: centred(NSRect(x: bounds.maxX - 30, y: 0, width: 18, height: 18))) }
        let top = Self.titleTop(display), x = Self.titleX(display), rows = CGFloat(Self.lines(i.title, display))
        strip = top...(top + Self.line)
        if display.shows(.status) { Icons.drawStatus(workspace.status(i.status) ?? Status(name: i.status, category: .backlog), workspace, in: centred(NSRect(x: 12, y: 0, width: 16, height: 16))) }
        let title = Line(i.title, Self.title, isOver ? Theme.dim : Theme.text)
        if rows == 1 { draw(title, x: x, width: bounds.width - x - 12) } else { title.wrap(x: x, top: top, height: Self.line, width: bounds.width - x - 12) }
        guard Self.hasPills(i, display, problem) else { return }
        strip = (bounds.maxY - 34)...(bounds.maxY - 12)
        var at: CGFloat = 12
        if display.shows(.priority) { Icons.drawPriority(i.priority, in: centred(NSRect(x: at, y: 0, width: 16, height: 16))); at += 24 }
        let pills = Self.pills(i, display, project: project, problem: problem, workspace)
        for (n, p) in pills.enumerated() {
            let left = pills.count - n, room = bounds.maxX - 12 - at
            // Room is kept for the "+2" that stands for what doesn't fit.
            if p.width + (left > 1 ? 40 : 0) > room { if room > 34 { draw(Pill("+\(left)"), x: at) }; break }
            draw(p, x: at); at += p.width + 5
        }
    }
}
