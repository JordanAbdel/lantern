import AppKit
import HubCore
import SwiftUI

/// Every colour in the app. Greys carry the layout; colour is kept for things that mean something.
enum Theme {
    private static func pair(_ light: Int, _ dark: Int) -> NSColor {
        func c(_ v: Int) -> NSColor { NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }
        let (l, d) = (c(light), c(dark))
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l }
    }
    /// Behind everything, the panel that sits on it, and things that float above that.
    static let backdrop = pair(0xF3F3F5, 0x070A12), back = pair(0xFFFFFF, 0x0D111B), raised = pair(0xFFFFFF, 0x171C29)
    static let group = pair(0xF8F8F9, 0x121724), hairline = pair(0xF0F0F2, 0x171C28), line = pair(0xE3E3E7, 0x252B3A)
    static let card = pair(0xFFFFFF, 0x171C29)
    static let hover = pair(0xF7F7F9, 0x121724), cursor = pair(0xEFEFF3, 0x1B2130), ticked = pair(0xFBF0DC, 0x261D10)
    /// Buttons, pills and the row that's open in the sidebar.
    static let fill = pair(0xEBEBEE, 0x171C29), fillOn = pair(0xE0E0E5, 0x272E3E)
    static let text = pair(0x1A1B1E, 0xE8EAF0), dim = pair(0x5F636D, 0x9298AB), faint = pair(0x70747E, 0x7D8499)
    static let accent = Lantern.amber, onAccent = pair(0xFFFFFF, 0x1A1204), teal = pair(0x0E7566, 0x43BFAB)
    static let red = pair(0xC0392B, 0xEB6A5B), amber = pair(0x9A6100, 0xE2A63F), green = pair(0x2C7F45, 0x5DBB79), blue = pair(0x2F66C4, 0x6C9DEE), purple = pair(0x7550BD, 0xA98BE6), pink = pair(0xAE3C7C, 0xE285B6)
    static let urgent = pair(0xD97D0C, 0xE2A63F)
    /// Highlighted words in an article.
    static let marked = pair(0xFBE7B2, 0x4D3D16)
    static let scrim = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor.black.withAlphaComponent(0.4) : NSColor.black.withAlphaComponent(0.14) }
    private static let labels = [red, amber, green, teal, blue, purple, pink, dim, pair(0x7A6A00, 0xCFC552), pair(0x0B7A9B, 0x5CBFDC), pair(0x8A5A3C, 0xC79D82), pair(0x4F7A12, 0x9ECB5B)]

    static func status(_ s: Status, _ w: Workspace) -> NSColor {
        switch s.category {
        case .backlog, .canceled: faint
        case .unstarted: text
        // The first stage of work is blue. Anything after it is on its way to done, which is green.
        case .started: w.statuses.first { $0.category == .started } == s ? blue : purple
        case .completed: green
        }
    }
    static func label(_ name: String) -> NSColor {
        // The same name gets the same colour on every run, unlike Swift's own hash.
        labels[Int(name.lowercased().utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 } >> 8 % UInt32(labels.count))]
    }
}

extension Color {
    /// `Color.hub.line` and so on.
    @dynamicMemberLookup struct Hub { subscript(dynamicMember path: KeyPath<Theme.Type, NSColor>) -> Color { Color(nsColor: Theme.self[keyPath: path]) } }
    static let hub = Hub()
}

/// Hub's own icons: a tile that fills as work moves on, and three bars for priority.
enum Icons {
    static func drawStatus(_ status: Status, _ w: Workspace, in r: NSRect) {
        let color = Theme.status(status, w), box = r.insetBy(dx: 1.75, dy: 1.75), shape = NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4)
        shape.lineWidth = 1.5
        color.set()
        func mark(_ points: [(CGFloat, CGFloat)]) {
            let p = NSBezierPath()
            for (n, q) in points.enumerated() { let at = NSPoint(x: r.minX + q.0 * r.width, y: r.minY + q.1 * r.height); n == 0 ? p.move(to: at) : p.line(to: at) }
            (p.lineWidth, p.lineCapStyle, p.lineJoinStyle) = (1.6, .round, .round)
            Theme.back.setStroke()
            p.stroke()
        }
        switch status.category {
        case .backlog: shape.setLineDash([2, 1.9], count: 2, phase: 0); shape.stroke()
        case .unstarted: shape.stroke()
        case .started:
            let started = w.statuses.filter { $0.category == .started }, n = (started.firstIndex(of: status) ?? 0) + 1
            shape.stroke()
            let inner = box.insetBy(dx: 2.4, dy: 2.4), part = inner.height * CGFloat(n) / CGFloat(started.count + 1)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: inner, xRadius: 1.6, yRadius: 1.6).addClip()
            // Rows are drawn flipped, so the bottom of the tile is its greatest y.
            NSBezierPath(rect: NSRect(x: inner.minX, y: inner.maxY - part, width: inner.width, height: part)).fill()
            NSGraphicsContext.restoreGraphicsState()
        case .completed: shape.fill(); shape.stroke(); mark([(0.3, 0.52), (0.45, 0.66), (0.71, 0.35)])
        case .canceled: shape.fill(); shape.stroke(); mark([(0.34, 0.34), (0.66, 0.66)]); mark([(0.66, 0.34), (0.34, 0.66)])
        }
    }

    static func drawPriority(_ p: Priority, in r: NSRect) {
        if p == .urgent {
            Theme.urgent.setFill()
            NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 4, yRadius: 4).fill()
            Theme.back.setFill()
            NSBezierPath(roundedRect: NSRect(x: r.midX - 0.9, y: r.minY + 4, width: 1.8, height: 5), xRadius: 0.9, yRadius: 0.9).fill()
            NSBezierPath(ovalIn: NSRect(x: r.midX - 1, y: r.minY + 10.2, width: 2, height: 2)).fill()
            return
        }
        let lit = [Priority.none: 0, .low: 1, .medium: 2, .high: 3][p] ?? 0
        for n in 0..<3 {
            let bar = p == .none ? NSRect(x: r.minX + 2 + CGFloat(n) * 4.5, y: r.midY - 0.75, width: 3, height: 1.5) : NSRect(x: r.minX + 2 + CGFloat(n) * 4.5, y: r.minY + 3, width: 3, height: 10)
            (p == .none ? Theme.faint : n < lit ? Theme.dim : Theme.line).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 1.2, yRadius: 1.2).fill()
        }
    }

    static func drawPerson(_ who: String?, in r: NSRect) {
        guard let who else {
            let ring = NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1))
            ring.setLineDash([2, 2], count: 2, phase: 0)
            Theme.line.setStroke(); ring.stroke()
            return
        }
        let isClaude = who.lowercased() == "claude", color = isClaude ? Theme.amber : Theme.accent
        color.withAlphaComponent(0.2).setFill()
        NSBezierPath(ovalIn: r).fill()
        if isClaude, let s = sparkle { s.draw(in: NSRect(x: r.midX - s.size.width / 2, y: r.midY - s.size.height / 2, width: s.size.width, height: s.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil); return }
        let letter = who.lowercased() == "me" ? initial : String(who.prefix(1)).uppercased()
        let s = NSAttributedString(string: letter, attributes: [.font: NSFont.systemFont(ofSize: r.height * 0.52, weight: .semibold), .foregroundColor: color]), size = s.size()
        s.draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2))
    }
    private static let sparkle = NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 9.5, weight: .bold).applying(.init(paletteColors: [Theme.amber])))
    private static let initial = String(NSFullUserName().first ?? "M").uppercased()

    private static func image(_ says: String, _ size: CGFloat = 16, _ draw: @escaping (NSRect) -> Void) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { draw($0); return true }
        image.accessibilityDescription = says
        return image
    }
    static func status(_ s: Status, _ w: Workspace) -> NSImage { image(s.name) { drawStatus(s, w, in: $0) } }
    static func priority(_ p: Priority) -> NSImage { image(p.name) { drawPriority(p, in: $0) } }
    static func person(_ who: String?) -> NSImage { image(who ?? "No assignee", 18) { drawPerson(who, in: $0) } }
}
