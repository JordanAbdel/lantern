import AppKit
import HubCore
import SwiftUI

/// A text box that grows with its text. Markdown stays as typed and is styled in place, so what's on screen is what's in the file.
struct Editor: NSViewRepresentable {
    /// Reads the text where it lives, so it's never an older copy.
    var read: () -> String
    var write: (String) -> Void = { _ in }
    var name: String, placeholder = ""
    var size: CGFloat = 14, weight = NSFont.Weight.regular
    /// A title: one line of thought, no Markdown, and Return moves on.
    var isTitle = false, isEditable = true
    var leastHeight: CGFloat = 0
    var wantsFocus = false
    /// Called when it has the keyboard. Returns what was typed while it was on its way.
    var took: () -> String = { "" }
    var onReturn: () -> Void = {}, onSubmit: () -> Void = {}, onBlur: () -> Void = {}
    var onLink: (String) -> Void = { _ in }

    func makeNSView(context: Context) -> EditorText { EditorText.make() }
    func updateNSView(_ view: EditorText, context: Context) {
        view.fill(self)
        view.takeFocusIfAsked()
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: EditorText, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 20 else { return CGSize(width: proposal.width == 0 ? 20 : 400, height: max(leastHeight, size * 1.5)) }
        return CGSize(width: width, height: max(leastHeight, nsView.height(for: width)))
    }
}

final class EditorText: NSTextView, NSTextViewDelegate {
    private(set) var setup: Editor?
    private let store = NSTextStorage(), changes = UndoManager()
    private var isFilling = false
    /// SwiftUI can redraw in the middle of a write, before the new value is in. Filling then would take the last letter back out.
    private var isWriting = false

    static func make() -> EditorText {
        let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude)), layout = NSLayoutManager()
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        layout.addTextContainer(container)
        let view = EditorText(frame: .zero, textContainer: container)
        view.store.addLayoutManager(layout)
        return view
    }
    override init(frame: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frame, textContainer: textContainer)
        (isRichText, allowsUndo, drawsBackground, isVerticallyResizable, isHorizontallyResizable) = (false, true, false, false, false)
        (isAutomaticQuoteSubstitutionEnabled, isAutomaticDashSubstitutionEnabled, isAutomaticTextReplacementEnabled, isAutomaticLinkDetectionEnabled, isAutomaticDataDetectionEnabled) = (false, false, false, false, false)
        isContinuousSpellCheckingEnabled = true
        usesFindBar = false
        textContainerInset = .zero
        delegate = self
        insertionPointColor = Theme.accent
        selectedTextAttributes = [.backgroundColor: Theme.accent.withAlphaComponent(0.28)]
    }
    required init?(coder: NSCoder) { fatalError("Made in code only") }

    func fill(_ new: Editor) {
        let old = setup
        setup = new
        (isEditable, isSelectable) = (new.isEditable, true)
        setAccessibilityLabel(new.placeholder.isEmpty ? new.name : new.placeholder)
        if old == nil || old!.size != new.size { typingAttributes = plain; font = NSFont.systemFont(ofSize: new.size, weight: new.weight) }
        // While Japanese and similar is half-typed, the text box is ahead of the model.
        let now = new.read()
        guard string != now, !isWriting, !hasMarkedText() else { return }
        let caret = selectedRange().location
        isFilling = true
        string = now
        isFilling = false
        // Undoing into text that isn't there any more would scramble it.
        changes.removeAllActions()
        style()
        setSelectedRange(NSRange(location: min(caret, (string as NSString).length), length: 0))
        measured = nil
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    // MARK: Size

    private var measured: (width: CGFloat, height: CGFloat)?
    func height(for width: CGFloat) -> CGFloat {
        if let m = measured, m.width == width { return m.height }
        guard let layoutManager, let textContainer else { return 0 }
        if textContainer.size.width != width { textContainer.size = NSSize(width: width, height: .greatestFiniteMagnitude) }
        layoutManager.ensureLayout(for: textContainer)
        let line = layoutManager.defaultLineHeight(for: (typingAttributes[.font] as? NSFont) ?? .systemFont(ofSize: 14))
        let h = ceil(max(layoutManager.usedRect(for: textContainer).maxY, line))
        measured = (width, h)
        return h
    }
    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        if let textContainer, textContainer.size.width != s.width { textContainer.size = NSSize(width: s.width, height: .greatestFiniteMagnitude); measured = nil }
    }

    // MARK: Keyboard

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); takeFocusIfAsked() }
    func takeFocusIfAsked() {
        guard setup?.wantsFocus == true, window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let window, setup?.wantsFocus == true else { return }
            window.makeFirstResponder(self)
            setSelectedRange(NSRange(location: (string as NSString).length, length: 0))
            let typed = setup?.took() ?? ""
            if !typed.isEmpty { insertText(typed, replacementRange: selectedRange()) }
        }
    }
    override func resignFirstResponder() -> Bool {
        let done = super.resignFirstResponder()
        if done { setSelectedRange(NSRange(location: selectedRange().location, length: 0)); setup?.onBlur() }
        return done
    }
    func submit() { setup?.onSubmit() }

    override func insertNewline(_ sender: Any?) {
        if setup?.isTitle == true { setup?.onReturn(); return }
        // Carries a list on to the next line, and ends it on an empty item.
        let text = string as NSString, line = text.lineRange(for: NSRange(location: selectedRange().location, length: 0)), before = NSRange(location: line.location, length: selectedRange().location - line.location)
        switch ListItem.next(after: text.substring(with: before)) {
        case .none: super.insertNewline(sender)
        case .more(let mark): super.insertNewline(sender); insertText(mark, replacementRange: selectedRange())
        case .end: insertText("", replacementRange: before)
        }
    }
    override func insertTab(_ sender: Any?) { if setup?.isTitle == true { setup?.onReturn() } else { insertText("    ", replacementRange: selectedRange()) } }
    override func insertBacktab(_ sender: Any?) {}
    func undoManager(for view: NSTextView) -> UndoManager? { changes }

    /// Cmd+B, Cmd+I and Cmd+K belong to the text while it's being written.
    func format(_ key: String) -> Bool {
        guard setup?.isTitle == false, isEditable else { return false }
        switch key {
        case "cmd+b": wrap("**")
        case "cmd+i": wrap("*")
        case "cmd+k":
            let r = selectedRange(), words = (string as NSString).substring(with: r)
            insertText("[\(words)]()", replacementRange: r)
            // The caret goes where the next thing is missing: the words, or the address.
            setSelectedRange(NSRange(location: words.isEmpty ? r.location + 1 : r.location + r.length + 3, length: 0))
        default: return false
        }
        return true
    }
    private func wrap(_ mark: String) {
        let r = selectedRange(), text = string as NSString, n = (mark as NSString).length, outer = NSRange(location: r.location - n, length: r.length + 2 * n)
        // Italic looks for a single star, so bold text isn't mistaken for it.
        let alone = mark == "**" || !(outer.location > 0 && text.length > NSMaxRange(outer) && text.character(at: outer.location - 1) == 42)
        if outer.location >= 0, NSMaxRange(outer) <= text.length, alone, text.substring(with: NSRange(location: outer.location, length: n)) == mark, text.substring(with: NSRange(location: NSMaxRange(r), length: n)) == mark {
            insertText(text.substring(with: r), replacementRange: outer)
            setSelectedRange(NSRange(location: outer.location, length: r.length))
        } else {
            insertText(mark + text.substring(with: r) + mark, replacementRange: r)
            setSelectedRange(NSRange(location: r.location + n, length: r.length))
        }
    }

    override func didChangeText() {
        super.didChangeText()
        guard !isFilling else { return }
        style()
        measured = nil
        invalidateIntrinsicContentSize()
        if !hasMarkedText() { isWriting = true; setup?.write(string); isWriting = false }
        needsDisplay = true
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let at = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
        if at < store.length, !isEditable || event.modifierFlags.contains(.command), let link = store.attribute(.hubLink, at: at, effectiveRange: nil) as? String { setup?.onLink(link); return }
        if isEditable, at < store.length, store.attribute(.hubTask, at: at, effectiveRange: nil) != nil {
            let line = (string as NSString).lineRange(for: NSRange(location: at, length: 0))
            let box = (string as NSString).range(of: "[", range: line), mark = NSRange(location: box.location + 1, length: 1)
            insertText((string as NSString).substring(with: mark) == " " ? "x" : " ", replacementRange: mark)
            return
        }
        super.mouseDown(with: event)
    }

    override func draw(_ dirty: NSRect) {
        super.draw(dirty)
        if string.isEmpty, let s = setup { (s.placeholder as NSString).draw(at: .zero, withAttributes: [.font: NSFont.systemFont(ofSize: s.size, weight: s.weight), .foregroundColor: Theme.faint]) }
    }

    // MARK: Looks

    private var plain: [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle(), size = setup?.size ?? 14
        p.lineSpacing = setup?.isTitle == true ? 2 : 4
        p.paragraphSpacing = setup?.isTitle == true ? 0 : 3
        return [.font: NSFont.systemFont(ofSize: size, weight: setup?.weight ?? .regular), .foregroundColor: Theme.text, .paragraphStyle: p]
    }
    private func style() {
        let all = NSRange(location: 0, length: store.length)
        store.beginEditing()
        store.setAttributes(plain, range: all)
        // Past this size, styling on every key would be felt.
        if setup?.isTitle == false, store.length < 60_000 { MarkdownLook.apply(to: store, size: setup?.size ?? 14) }
        store.endEditing()
        typingAttributes = plain
    }
}

extension NSAttributedString.Key {
    static let hubLink = Self("hub.link"), hubTask = Self("hub.task")
}

private enum MarkdownLook {
    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: .anchorsMatchLines) }
    private static let fence = rx("^(```|~~~)[^\\n]*\\n[\\s\\S]*?(?:^\\1[ \\t]*$|\\z)"), code = rx("`[^`\\n]+`"), heading = rx("^(#{1,6})[ \\t]+.*$"), bold = rx("(\\*\\*|__)(?=\\S)(.+?)(?<=\\S)\\1"), italic = rx("(?<![*_\\w])([*_])(?=[^\\s*_])([^*_\\n]+?)(?<=\\S)\\1(?![*_\\w])"), strike = rx("(~~)(?=\\S)(.+?)(?<=\\S)\\1")
    private static let quote = rx("^>.*$"), bullet = rx("^[ \\t]*([-*+]|\\d+[.)])(?=[ \\t])"), task = rx("^[ \\t]*[-*+][ \\t]+(\\[([ xX])\\])(?=[ \\t]).*$"), wiki = rx("\\[\\[([^\\[\\]\\n|]+)(?:\\|[^\\[\\]\\n]+)?\\]\\]"), link = rx("(?<!!)\\[([^\\[\\]\\n]+)\\]\\(([^()\\s]+)\\)"), address = rx("(?<![(\\w])https?://[^\\s<>()]+")

    static func apply(to s: NSTextStorage, size: CGFloat) {
        let text = s.string, all = NSRange(location: 0, length: (text as NSString).length)
        var taken: [NSRange] = []
        func each(_ r: NSRegularExpression, _ body: (NSTextCheckingResult) -> Void) {
            r.enumerateMatches(in: text, range: all) { m, _, _ in if let m, !taken.contains(where: { NSIntersectionRange($0, m.range).length > 0 }) { body(m) } }
        }
        func faint(_ r: NSRange) { s.addAttribute(.foregroundColor, value: Theme.faint, range: r) }
        func ends(_ m: NSTextCheckingResult) { let n = m.range(at: 1).length; faint(m.range(at: 1)); faint(NSRange(location: NSMaxRange(m.range) - n, length: n)) }
        func trait(_ t: NSFontDescriptor.SymbolicTraits, _ r: NSRange) {
            s.enumerateAttribute(.font, in: r) { f, part, _ in if let f = f as? NSFont { s.addAttribute(.font, value: NSFont(descriptor: f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(t)), size: f.pointSize) ?? f, range: part) } }
        }
        let mono = NSFont.monospacedSystemFont(ofSize: size - 1.5, weight: .regular)
        // Nothing inside code is Markdown.
        for r in [fence, code] { each(r) { s.addAttributes([.font: mono, .foregroundColor: Theme.dim, .backgroundColor: Theme.fill], range: $0.range); taken.append($0.range) } }
        each(heading) { m in
            s.addAttribute(.font, value: NSFont.systemFont(ofSize: size + [7, 4, 2, 0, 0, 0][m.range(at: 1).length - 1], weight: .semibold), range: m.range)
            faint(m.range(at: 1))
        }
        each(quote) { s.addAttribute(.foregroundColor, value: Theme.dim, range: $0.range) }
        each(bold) { trait(.bold, $0.range(at: 2)); ends($0) }
        each(italic) { trait(.italic, $0.range(at: 2)); ends($0) }
        each(strike) { s.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: Theme.dim], range: $0.range(at: 2)); ends($0) }
        each(bullet) { s.addAttribute(.foregroundColor, value: Theme.dim, range: $0.range(at: 1)) }
        each(task) { m in
            let done = (text as NSString).substring(with: m.range(at: 2)) != " "
            if done { s.addAttribute(.foregroundColor, value: Theme.faint, range: m.range) }
            s.addAttributes([.hubTask: true, .font: mono, .foregroundColor: Theme.accent, .cursor: NSCursor.pointingHand], range: m.range(at: 1))
        }
        func link(_ r: NSRange, _ to: String) { s.addAttributes([.hubLink: to, .foregroundColor: Theme.accent, .cursor: NSCursor.pointingHand], range: r) }
        each(wiki) { m in faint(m.range); link(NSRange(location: m.range.location + 2, length: m.range.length - 4), "[[" + (text as NSString).substring(with: m.range(at: 1))) }
        each(Self.link) { m in faint(m.range); link(m.range(at: 1), (text as NSString).substring(with: m.range(at: 2))) }
        each(address) { link($0.range, (text as NSString).substring(with: $0.range)) }
    }
}

/// Lays things out in a line and starts another when they don't fit.
struct Flow: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { place(subviews, proposal.width ?? .infinity) { _, _, _ in } }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) { _ = place(subviews, b.width) { $0.place(at: CGPoint(x: b.minX + $1, y: b.minY + $2), proposal: ProposedViewSize(width: b.width, height: nil)) } }
    private func place(_ views: Subviews, _ width: CGFloat, _ body: (LayoutSubview, CGFloat, CGFloat) -> Void) -> CGSize {
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for v in views {
            let s = v.sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
            if x > 0, x + s.width > width { x = 0; y += row + spacing; row = 0 }
            body(v, x, y)
            x += s.width + spacing; row = max(row, s.height); widest = max(widest, x - spacing)
        }
        return CGSize(width: widest, height: y + row)
    }
}
