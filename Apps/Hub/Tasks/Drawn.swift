import AppKit
import HubCore

/// One line of text, laid out once. Several times quicker to draw than an attributed string, which is laid out again for every use.
struct Line {
    let words: String, font: NSFont, color: NSColor, line: CTLine, width: CGFloat
    init(_ words: String, _ font: NSFont, _ color: NSColor) {
        (self.words, self.font, self.color) = (words, font, color)
        line = CTLineCreateWithAttributedString(NSAttributedString(string: words, attributes: Self.look(font)))
        width = CTLineGetTypographicBounds(line, nil, nil, nil)
    }
    private static func look(_ font: NSFont) -> [NSAttributedString.Key: Any] { [.font: font, .init(kCTForegroundColorFromContextAttributeName as String): true] }

    /// Draws it with the middle of its letters at `middle`, cut short with "…" if it has to be.
    func draw(x: CGFloat, middle: CGFloat, width most: CGFloat) {
        guard most > 0 else { return }
        let fits = width <= most + 0.5 ? line : CTLineCreateTruncatedLine(line, most, .end, CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: Self.look(font)))) ?? line
        Self.put(fits, font, color, x, middle)
    }
    private static func put(_ line: CTLine, _ font: NSFont, _ color: NSColor, _ x: CGFloat, _ middle: CGFloat) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        color.setFill()
        c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        c.textPosition = CGPoint(x: x, y: (middle + (font.ascender + font.descender) / 2).rounded())
        CTLineDraw(line, c)
    }
    /// Draws it over two lines, breaking between words.
    func wrap(x: CGFloat, top: CGFloat, height: CGFloat, width most: CGFloat) {
        let text = NSAttributedString(string: words, attributes: Self.look(font)), setter = CTTypesetterCreateWithAttributedString(text), cut = CTTypesetterSuggestLineBreak(setter, 0, most)
        Self.put(CTTypesetterCreateLine(setter, CFRange(location: 0, length: cut)), font, color, x, top + height / 2)
        if cut < text.length { Line((words as NSString).substring(from: cut), font, color).draw(x: x, middle: top + height * 1.5, width: most) }
    }
}

/// What list rows and board cards share: drawing text, icons and pills by hand, so thousands scroll smoothly.
class DrawnView: NSView {
    override var isFlipped: Bool { true }
    static let title = NSFont.systemFont(ofSize: 13, weight: .medium), small = NSFont.systemFont(ofSize: 11.5, weight: .medium), digits = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular), strong = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static func symbol(_ name: String, _ size: CGFloat, _ color: NSColor) -> NSImage { NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(.init(pointSize: size, weight: .semibold).applying(.init(paletteColors: [color])))! }
    static let open = symbol("chevron.down", 8, Theme.faint), shut = symbol("chevron.right", 8, Theme.faint), cube = symbol("square.on.square", 9.5, Theme.faint), plus = symbol("plus", 10.5, Theme.dim), fix = symbol("wrench.adjustable", 9.5, Theme.amber), turn = symbol("arrow.triangle.2.circlepath", 9.5, Theme.faint), hide = symbol("eye.slash", 10.5, Theme.dim)

    func text(_ s: String, _ font: NSFont, _ color: NSColor) -> Line { Line(s, font, color) }

    /// The strip things are centred in from top to bottom. A row is one strip; a card has several.
    var strip: ClosedRange<CGFloat> = 0...0
    func centred(_ r: NSRect) -> NSRect { NSRect(x: r.minX, y: ((strip.lowerBound + strip.upperBound - r.height) / 2).rounded(), width: r.width, height: r.height) }
    func draw(_ s: Line, x: CGFloat, width: CGFloat) { s.draw(x: x, middle: (strip.lowerBound + strip.upperBound) / 2, width: width) }
    func draw(_ image: NSImage, in box: NSRect) {
        let r = centred(box), s = image.size
        image.draw(in: NSRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
    func draw(_ icon: IssueGroup.Icon, _ w: Workspace, in box: NSRect) {
        switch icon {
        case .status(let s): Icons.drawStatus(s, w, in: centred(box))
        case .priority(let p): Icons.drawPriority(p, in: centred(box))
        case .person(let p): Icons.drawPerson(p, in: centred(box))
        case .label(let l): Theme.label(l).setFill(); NSBezierPath(ovalIn: centred(box.insetBy(dx: (box.width - 9) / 2, dy: (box.height - 9) / 2))).fill()
        case .symbol(let s): draw(Self.icons[s] ?? { let i = Self.symbol(s, 11, Theme.dim); Self.icons[s] = i; return i }(), in: box)
        }
    }
    private static var icons: [String: NSImage] = [:]

    /// A pill with a dot, an icon or nothing in front of its words.
    struct Pill {
        let words: Line, width: CGFloat, lead: CGFloat, dot: NSColor?, icon: NSImage?
        init(_ words: String, dot: NSColor? = nil, icon: NSImage? = nil, color: NSColor = Theme.dim, most: CGFloat = 130) {
            self.words = Line(words, DrawnView.small, color)
            lead = dot != nil ? 21 : icon != nil ? 25 : 9
            width = lead + min(ceil(self.words.width) + 1, most) + 9
            (self.dot, self.icon) = (dot, icon)
        }
    }
    func draw(_ p: Pill, x: CGFloat) {
        let shape = NSBezierPath(roundedRect: centred(NSRect(x: x, y: 0, width: p.width, height: 22)).insetBy(dx: 0.5, dy: 0.5), xRadius: 10.5, yRadius: 10.5)
        Theme.line.setStroke(); shape.stroke()
        if let dot = p.dot { dot.setFill(); NSBezierPath(ovalIn: centred(NSRect(x: x + 9, y: 0, width: 7, height: 7))).fill() }
        if let icon = p.icon { draw(icon, in: NSRect(x: x + 8, y: 0, width: 13, height: 13)) }
        draw(p.words, x: x + p.lead, width: p.width - p.lead - 9)
    }

    static func day(_ d: Day, _ today: Day) -> String {
        let year = d.description.prefix(4) == today.description.prefix(4)
        return d.date.formatted(year ? .dateTime.day().month(.abbreviated) : .dateTime.day().month(.abbreviated).year())
    }
    static func due(_ i: Issue, _ w: Workspace) -> (words: String, color: NSColor)? {
        guard let due = i.due.flatMap({ Day($0) }) else { return nil }
        let today = Day(), isOver = w.category(i.status).isClosed
        return (day(due, today), !isOver && due < today ? Theme.red : !isOver && due == today ? Theme.amber : Theme.dim)
    }
    static func drawTick(_ r: NSRect, on: Bool) {
        let box = NSBezierPath(roundedRect: r.insetBy(dx: 0.75, dy: 0.75), xRadius: 3.5, yRadius: 3.5)
        guard on else { Theme.faint.setStroke(); box.lineWidth = 1; return box.stroke() }
        Theme.accent.setFill(); box.fill()
        let p = NSBezierPath()
        p.move(to: NSPoint(x: r.minX + 3.8, y: r.minY + 7.2)); p.line(to: NSPoint(x: r.minX + 6.1, y: r.minY + 9.5)); p.line(to: NSPoint(x: r.minX + 10.2, y: r.minY + 4.8))
        (p.lineWidth, p.lineCapStyle, p.lineJoinStyle) = (1.6, .round, .round)
        Theme.back.setStroke(); p.stroke()
    }
    /// What VoiceOver reads for an issue.
    static func words(_ i: Issue, project: String?, problem: String?, isTicked: Bool, isCursor: Bool) -> String {
        ([i.id, i.title, i.status, i.priority.name] + i.labels.map { "label \($0)" } + [problem.map { "needs fixing: \($0)" }, project, i.due.map { "due \($0)" }, i.assignee.map { "assigned to \($0)" }, isTicked ? "selected" : nil, isCursor ? "highlighted" : nil].compactMap { $0 }).joined(separator: ", ")
    }
}

/// The right-click menu on an issue.
final class IssueMenu: NSObject {
    static let shared = IssueMenu()
    private weak var model: TaskModel?
    static func make(_ issue: Issue, _ model: TaskModel) -> NSMenu {
        shared.model = model
        if !model.selection.contains(issue.path) { model.selection = []; model.cursor = issue.path }
        let menu = NSMenu()
        for c in Command.allCases where c.needsIssue {
            let item = NSMenuItem(title: c.title, action: #selector(run), keyEquivalent: "")
            (item.target, item.representedObject, item.image) = (shared, c.rawValue, NSImage(systemSymbolName: c.symbol, accessibilityDescription: nil))
            if let k = c.keys.first { item.subtitle = Command.symbols(k) }
            menu.addItem(item)
        }
        return menu
    }
    @objc private func run(_ item: NSMenuItem) { if let c = (item.representedObject as? String).flatMap(Command.init) { model?.perform(c) } }
}

/// What follows the mouse while issues are dragged, and the mark that shows where they'd go. Works in any scrolling list.
final class Drag {
    let issues: [Issue]
    private let ghost = NSView(), mark = NSView(), grab: NSPoint, view: NSView
    private var timer: Timer?, last: NSPoint
    private let moved: (NSPoint) -> Void

    /// `picture` is where the dragged card or row is, in `view`.
    init(_ issues: [Issue], in view: NSView, picture: NSRect, from: NSPoint, moved: @escaping (NSPoint) -> Void) {
        (self.issues, self.view, self.moved) = (issues, view, moved)
        last = view.convert(from, to: nil)
        let wide = NSRect(x: picture.minX, y: picture.minY, width: min(picture.width, 440), height: picture.height)
        grab = NSPoint(x: min(from.x - wide.minX, wide.width - 20), y: from.y - wide.minY)
        ghost.frame = wide
        ghost.wantsLayer = true
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            if let shot = view.bitmapImageRepForCachingDisplay(in: wide) { view.cacheDisplay(in: wide, to: shot); ghost.layer?.contents = shot.cgImage }
            ghost.layer?.backgroundColor = Theme.raised.cgColor
            ghost.layer?.borderColor = Theme.accent.cgColor
            mark.wantsLayer = true
            mark.layer?.backgroundColor = Theme.accent.cgColor
        }
        ghost.layer?.cornerRadius = 9
        ghost.layer?.masksToBounds = true
        ghost.layer?.borderWidth = 1
        ghost.alphaValue = 0.92
        if issues.count > 1 {
            let n = NSTextField(labelWithString: "\(issues.count)")
            (n.font, n.textColor, n.alignment, n.wantsLayer) = (.systemFont(ofSize: 11.5, weight: .semibold), Theme.onAccent, .center, true)
            view.effectiveAppearance.performAsCurrentDrawingAppearance { n.layer?.backgroundColor = Theme.accent.cgColor }
            n.layer?.cornerRadius = 8
            n.frame = NSRect(x: wide.width - 40, y: ghost.isFlipped ? 6 : wide.height - 22, width: 32, height: 16)
            ghost.addSubview(n)
        }
        mark.isHidden = true
        view.addSubview(mark); view.addSubview(ghost)
        // Near an edge it keeps scrolling while the mouse rests.
        timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.scroll() } }
        RunLoop.main.add(timer!, forMode: .common)
    }

    func move(to inWindow: NSPoint) {
        last = inWindow
        let p = view.convert(inWindow, from: nil)
        ghost.setFrameOrigin(NSPoint(x: p.x - grab.x, y: p.y - grab.y))
        moved(p)
    }
    /// A line between two issues, or a tint over the whole of what they'd go in.
    func show(_ r: NSRect?, isLine: Bool) {
        mark.isHidden = r == nil
        guard let r else { return }
        mark.frame = r
        mark.alphaValue = isLine ? 1 : 0.12
        mark.layer?.cornerRadius = isLine ? 1 : 9
    }
    private func scroll() {
        guard let clip = view.enclosingScrollView?.contentView else { return }
        let p = clip.convert(last, from: nil), b = clip.bounds, edge: CGFloat = 44
        func push(_ v: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { v < low + edge ? max(-1, (v - low - edge) / edge) * 14 : v > high - edge ? min(1, (v - high + edge) / edge) * 14 : 0 }
        let to = clip.constrainBoundsRect(NSRect(x: b.minX + push(p.x, b.minX, b.maxX), y: b.minY + push(p.y, b.minY, b.maxY), width: b.width, height: b.height)).origin
        guard to != b.origin else { return }
        clip.scroll(to: to)
        view.enclosingScrollView?.reflectScrolledClipView(clip)
        move(to: last)
    }
    func end() { timer?.invalidate(); ghost.removeFromSuperview(); mark.removeFromSuperview() }
}
