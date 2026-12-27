import AppKit
import HubCore
import SwiftUI

/// The fonts and colours an article is drawn with. Made on the main thread and used off it.
nonisolated struct ArticleLook: @unchecked Sendable {
    let body: NSFont, bold: NSFont, italic: NSFont, both: NSFont, code: NSFont, small: NSFont, title: NSFont, text: NSColor, dim: NSColor, faint: NSColor, block: NSColor
    @MainActor init() {
        (text, dim, faint, block) = (Theme.text, Theme.dim, Theme.faint, Theme.group)
        func serif(_ size: CGFloat, _ weight: NSFont.Weight, italic: Bool = false) -> NSFont {
            var d = NSFont.systemFont(ofSize: size, weight: weight).fontDescriptor.withDesign(.serif)!
            if italic { d = d.withSymbolicTraits(d.symbolicTraits.union(.italic)) }
            return NSFont(descriptor: d, size: size)!
        }
        (body, bold, italic, both) = (serif(17, .regular), serif(17, .semibold), serif(17, .regular, italic: true), serif(17, .semibold, italic: true))
        (code, small, title) = (.monospacedSystemFont(ofSize: 13.5, weight: .regular), .systemFont(ofSize: 13, weight: .medium), .systemFont(ofSize: 30, weight: .bold))
    }
}

/// An article laid out as text, with where its paragraphs are.
nonisolated final class ArticlePage: @unchecked Sendable {
    let text: NSAttributedString, paragraphs: [NSRange], bodyStart: Int, finder: QuoteFinder

    init(_ a: Article, _ markdown: String, _ look: ArticleLook) {
        let out = NSMutableAttributedString()
        var spots: [NSRange] = []
        func style(before: CGFloat = 0, after: CGFloat = 0, indent: CGFloat = 0, hang: CGFloat = 0, line: CGFloat = 1.32) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            (p.paragraphSpacingBefore, p.paragraphSpacing, p.firstLineHeadIndent, p.headIndent, p.lineHeightMultiple) = (before, after, indent, indent + hang, line)
            if hang > 0 { p.tabStops = [NSTextTab(textAlignment: .left, location: indent + hang)] }
            return p
        }
        func put(_ s: NSAttributedString, _ p: NSParagraphStyle, isStop: Bool = true) {
            let at = out.length
            out.append(s)
            out.append(NSAttributedString(string: "\n", attributes: [.font: look.body]))
            out.addAttribute(.paragraphStyle, value: p, range: NSRange(location: at, length: out.length - at))
            if isStop, s.length > 0 { spots.append(NSRange(location: at, length: s.length)) }
        }
        func plain(_ s: String, _ font: NSFont, _ colour: NSColor) -> NSAttributedString { NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: colour]) }
        func inline(_ s: String, size: CGFloat? = nil, colour: NSColor? = nil) -> NSAttributedString {
            guard s.contains(where: { "\\`*_[<~!&".contains($0) }), let read = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)) else { return plain(s, size.map { .systemFont(ofSize: $0, weight: .semibold) } ?? look.body, colour ?? look.text) }
            let out = NSMutableAttributedString()
            for run in read.runs {
                let words = String(read[run.range].characters), how = run.inlinePresentationIntent ?? []
                var at: [NSAttributedString.Key: Any] = [.foregroundColor: colour ?? look.text]
                at[.font] = how.contains(.code) ? look.code : size.map { NSFont.systemFont(ofSize: $0, weight: .semibold) } ?? (how.contains(.stronglyEmphasized) ? how.contains(.emphasized) ? look.both : look.bold : how.contains(.emphasized) ? look.italic : look.body)
                if how.contains(.strikethrough) { at[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let link = run.imageURL ?? run.link, ["http", "https", "mailto"].contains(link.scheme?.lowercased() ?? "") { at[.link] = link }
                if run.imageURL != nil { at[.font] = look.small; at[.foregroundColor] = look.faint; out.append(NSAttributedString(string: words.isEmpty ? "Picture ↗" : "Picture: \(words) ↗", attributes: at)); continue }
                out.append(NSAttributedString(string: words, attributes: at))
            }
            return out
        }

        put(plain(a.title, look.title, look.text), style(after: 10, line: 1.05), isStop: false)
        let facts = [a.author, a.site, a.published.flatMap { Day($0) }.map { $0.date.formatted(.dateTime.day().month(.wide).year()) }, a.words > 0 ? "\(a.minutes) min" : nil].compactMap(\.self).joined(separator: "  ·  ")
        put(plain(facts, look.small, look.dim), style(after: 26, line: 1.1), isStop: false)
        bodyStart = out.length

        let blocks = ArticleBlock.read(markdown)
        for (n, b) in blocks.enumerated() {
            // The last line of a list or table has the space of a paragraph after it.
            let isLast = n + 1 == blocks.count || { switch (b.kind, blocks[n + 1].kind) { case (.item, .item), (.row, .row): false; default: blocks[n + 1].depth == 0 } }()
            let quoted: CGFloat = b.isQuoted ? 22 : 0
            switch b.kind {
            case .heading(let n): put(inline(b.text, size: n <= 3 ? 21 : n == 4 ? 18 : 16), style(before: 16, after: 8, line: 1.12))
            case .paragraph: put(inline(b.text, colour: b.isQuoted ? look.dim : nil), style(after: 14, indent: quoted + CGFloat(b.depth) * 24))
            case .item(let mark):
                let s = NSMutableAttributedString(attributedString: plain((mark == "-" || mark == "*" || mark == "+" ? "•" : mark) + "\t", look.body, look.faint))
                s.append(inline(b.text, colour: b.isQuoted ? look.dim : nil))
                put(s, style(after: isLast ? 16 : 6, indent: quoted + CGFloat(b.depth) * 24, hang: max(24, CGFloat(mark.count) * 11)))
            case .code:
                let s = NSMutableAttributedString(attributedString: plain(b.text.replacingOccurrences(of: "\n", with: "\u{2028}"), look.code, look.text))
                s.addAttribute(.backgroundColor, value: look.block, range: NSRange(location: 0, length: s.length))
                put(s, style(before: 4, after: 16, indent: 14, line: 1.25))
            case .row(let isHead):
                let s = NSMutableAttributedString()
                for (n, cell) in ArticleBlock.cells(b.text).enumerated() { if n > 0 { s.append(plain("   │   ", look.small, look.faint)) }; s.append(inline(cell)) }
                if isHead { s.enumerateAttribute(.font, in: NSRange(location: 0, length: s.length)) { f, r, _ in if f as? NSFont == look.body { s.addAttribute(.font, value: look.bold, range: r) } } }
                put(s, style(after: isLast ? 16 : 5, indent: 0, hang: 14, line: 1.2))
            case .rule: put(plain("⁂", look.body, look.faint), { let p = style(before: 6, after: 18).mutableCopy() as! NSMutableParagraphStyle; p.alignment = .center; return p }(), isStop: false)
            }
        }
        (text, paragraphs) = (out, spots)
        finder = QuoteFinder(out.string, from: bodyStart)
    }
}

/// The article on screen: read-only, with the reader's keys and highlights.
final class ReaderText: NSTextView {
    weak var model: ReadingModel?
    private(set) var page: ArticlePage?
    private var spots: [(id: String, range: NSRange)] = []
    private let bar = NSView()
    static let width: CGFloat = 660

    static func make() -> (NSScrollView, ReaderText) {
        let view = ReaderText(usingTextLayoutManager: true), scroll = NSScrollView()
        (view.isEditable, view.isSelectable, view.drawsBackground, view.isVerticallyResizable, view.usesFindBar, view.isIncrementalSearchingEnabled) = (false, true, false, true, true, true)
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.textContainer?.lineFragmentPadding = 0
        view.linkTextAttributes = [.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: Theme.line, .cursor: NSCursor.pointingHand]
        view.bar.wantsLayer = true
        view.bar.layer?.cornerRadius = 1.5
        view.addSubview(view.bar)
        view.setAccessibilityLabel("Article")
        (scroll.documentView, scroll.drawsBackground, scroll.hasVerticalScroller) = (view, false, true)
        return (scroll, view)
    }
    override func setFrameSize(_ size: NSSize) {
        // Narrower than the window, for lines that are easy to follow.
        let side = max(36, ((size.width - Self.width) / 2).rounded())
        if textContainerInset.width != side { textContainerInset = NSSize(width: side, height: 44) }
        super.setFrameSize(size)
        placeBar()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); colourBar() }
    private func colourBar() { effectiveAppearance.performAsCurrentDrawingAppearance { bar.layer?.backgroundColor = Theme.accent.cgColor } }

    func fill(_ new: ArticlePage, _ highlights: [Highlight]) {
        guard new !== page else { return }
        page = new
        textStorage?.setAttributedString(new.text)
        spots = []
        paint(highlights)
        colourBar()
        setSelectedRange(NSRange(location: new.bodyStart, length: 0))
        if let at = model?.open?.at, at > 0 { reveal() } else { scroll(.zero); placeBar() }
    }

    func paint(_ highlights: [Highlight]) {
        guard let page, let store = textStorage else { return }
        let new = highlights.compactMap { h in page.finder.find(h.quote, h.occurrence).map { (id: h.id, range: $0) } }
        guard new.map(\.id) != spots.map(\.id) || new.map(\.range) != spots.map(\.range) else { return }
        store.beginEditing()
        for s in spots { store.removeAttribute(.backgroundColor, range: s.range); page.text.enumerateAttribute(.backgroundColor, in: s.range) { v, r, _ in if let v { store.addAttribute(.backgroundColor, value: v, range: r) } } }
        for s in new { store.addAttribute(.backgroundColor, value: Theme.marked, range: s.range) }
        store.endEditing()
        spots = new
    }

    // MARK: Where the reader is

    private var stop: NSRange? { page.flatMap { p in (model?.open?.at).flatMap { p.paragraphs.indices.contains($0) ? p.paragraphs[$0] : nil } } }
    func step(_ by: Int) {
        guard let page, let open = model?.open, !page.paragraphs.isEmpty else { return }
        setSelectedRange(NSRange(location: selectedRange().location, length: 0))
        open.at = min(max(open.at + by, 0), page.paragraphs.count - 1)
        reveal()
    }
    /// Keeps the paragraph in the upper part of the window, where eyes are.
    private func reveal() {
        guard let stop, let clip = enclosingScrollView?.contentView else { return }
        scrollRangeToVisible(NSRange(location: stop.location, length: 0))
        guard let r = rect(stop) else { return }
        let see = clip.bounds
        if r.maxY > see.maxY - 60 || r.minY < see.minY + 40 {
            clip.scroll(to: NSPoint(x: 0, y: min(max(0, r.minY - see.height * 0.25), max(0, frame.height - see.height))))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
        placeBar()
    }
    private func rect(_ range: NSRange) -> NSRect? {
        guard let layout = textLayoutManager, let content = layout.textContentManager, let from = content.location(content.documentRange.location, offsetBy: range.location), let to = content.location(from, offsetBy: range.length), let r = NSTextRange(location: from, end: to) else { return nil }
        layout.ensureLayout(for: r)
        var out: NSRect?
        layout.enumerateTextSegments(in: r, type: .standard) { _, box, _, _ in out = out.map { $0.union(box) } ?? box; return true }
        return out?.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    }
    private func placeBar() {
        guard let stop, let r = rect(stop) else { bar.isHidden = true; return }
        bar.isHidden = false
        bar.frame = NSRect(x: textContainerOrigin.x - 18, y: r.minY + 2, width: 3, height: max(12, r.height - 4))
    }
    /// A click moves the keys to that paragraph.
    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard let page, let open = model?.open else { return }
        let at = selectedRange().location
        if let n = page.paragraphs.firstIndex(where: { NSMaxRange($0) >= at }) { open.at = n; placeBar() }
    }
    func show(_ highlight: String) {
        guard let s = spots.first(where: { $0.id == highlight }), let page, let n = page.paragraphs.firstIndex(where: { NSMaxRange($0) > s.range.location }) else { return }
        model?.open?.at = n
        reveal()
    }

    /// The words to highlight and which time they come up: the selection, or else the paragraph.
    var quote: (String, Int)? {
        guard let page, var r = selectedRange().length > 0 ? selectedRange() : stop else { return nil }
        r = NSIntersectionRange(r, NSRange(location: page.bodyStart, length: page.text.length - page.bodyStart))
        let words = QuoteFinder.tidy((page.text.string as NSString).substring(with: r))
        guard !words.isEmpty else { return nil }
        return (words, page.finder.occurrence(of: words, at: r.location))
    }
    var highlightHere: String? {
        let r = selectedRange().length > 0 ? selectedRange() : stop
        guard let r else { return nil }
        return spots.first { s in selectedRange().length > 0 ? s.range.location <= r.location && NSMaxRange(s.range) >= NSMaxRange(r) : NSIntersectionRange(s.range, r).length > 0 }?.id
    }
    func showFind() { window?.makeFirstResponder(self); let i = NSMenuItem(); i.tag = NSTextFinder.Action.showFindInterface.rawValue; performTextFinderAction(i) }
    override func clicked(onLink link: Any, at index: Int) { if let u = link as? URL ?? (link as? String).flatMap(URL.init), !SelfTest.asked { NSWorkspace.shared.open(u) } }
}

struct ReaderView: NSViewRepresentable {
    let model: ReadingModel, page: ArticlePage
    func makeNSView(context: Context) -> NSScrollView {
        let (scroll, text) = ReaderText.make()
        text.model = model
        model.reader = text
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? ReaderText else { return }
        let page = page
        // After the first layout, so there's a size to scroll in.
        Task { text.fill(page, model.open.flatMap { model.article($0.path) }?.highlights ?? []); if model.hub.focus == nil { model.hub.focusList?() } }
    }
}
