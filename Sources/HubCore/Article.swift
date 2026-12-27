import Foundation
import GRDB

public enum ReadingStatus: String, CaseIterable, Codable, Sendable {
    case inbox = "Inbox", later = "Later", archive = "Archive"
    public init?(name: String) { guard let s = Self.allCases.first(where: { $0.rawValue.lowercased() == name.trimmingCharacters(in: .whitespaces).lowercased() }) else { return nil }; self = s }
}

public struct Highlight: Codable, Hashable, Sendable, Identifiable {
    /// The mark that Obsidian links to, like `h7k2pq9x`. One on words that come up more than once ends in which it was, like `-2`.
    public var id: String, quote: String, note = ""
    public init(id: String, quote: String, note: String = "") { (self.id, self.quote, self.note) = (id, quote, note) }
    public var occurrence: Int { id.split(separator: "-").dropFirst().first.flatMap { Int($0) } ?? 1 }
    public static func newID(_ occurrence: Int = 1) -> String { "h" + String((0..<8).map { _ in "abcdefghijkmnpqrstuvwxyz23456789".randomElement()! }) + (occurrence > 1 ? "-\(occurrence)" : "") }
}

/// Something saved to read, in `Hub/Reading/`.
public struct Article: Codable, Hashable, Sendable, Identifiable {
    public static let folder = "Hub/Reading/"
    public var path: String, title: String, author: String?, source: String?, site: String?, published: String?, saved: String, status = ReadingStatus.inbox, words = 0
    /// Why the text isn't all here, if it isn't.
    public var incomplete: String?
    public var highlights: [Highlight] = []
    public var problem: String?
    public var id: String { path }
    public var name: String { ((path as NSString).lastPathComponent as NSString).deletingPathExtension }
    public var minutes: Int { max(1, Int((Double(words) / 230).rounded())) }

    public init(_ file: MarkdownFile, path: String) {
        self.path = path
        title = ""
        author = file["author"].text; source = file["source"].text; site = file["site"].text; published = file["published"].text
        saved = file["saved"].text ?? ""; words = file["words"].text.flatMap { Int($0) } ?? 0; incomplete = file["incomplete"].text
        title = file["title"].text ?? name
        highlights = ArticleBody(file.body).highlights
        var bad: [String] = file.problem.map { [$0] } ?? []
        if let s = file["status"].text { if let known = ReadingStatus(name: s) { status = known } else { bad.append("“\(s)” isn’t a reading status. Use Inbox, Later or Archive") } }
        problem = bad.isEmpty ? nil : bad.joined(separator: ". ")
    }

    /// The path and text for a page that was just read.
    public static func file(_ page: WebPage, source: URL, now: Date, taken: Set<String>) -> (path: String, text: String) {
        var file = MarkdownFile(body: page.markdown.isEmpty ? "\n" : "\n" + page.markdown + "\n")
        for (k, v) in properties(page) { file.set(k, v) }
        file.set("source", .string(source.absoluteString)); file.set("saved", .plain(Stamp.iso(now))); file.set("status", .string(ReadingStatus.inbox.rawValue))
        return (Template.free(folder, page.title, "article", taken), file.text)
    }
    static func properties(_ p: WebPage) -> [(String, PropertyValue)] {
        [("type", .string("reading")), ("title", .string(p.title)), ("author", p.author.map { .string($0) } ?? .empty), ("site", p.site.map { .string($0) } ?? .empty), ("published", p.published.map { .plain($0) } ?? .empty),
         ("words", .plain("\(p.markdown.isEmpty ? 0 : p.words)")), ("incomplete", p.incomplete.map { .string($0) } ?? .empty)]
    }

    /// A page's own words as a Markdown quote.
    public static func quoted(_ words: String) -> String { words.components(separatedBy: "\n").map { $0.isEmpty ? ">" : "> " + MarkdownWriter.escapeStart(MarkdownWriter.escape($0)) }.joined(separator: "\n") }

    /// The same page however it was reached.
    public static func key(_ source: String) -> String {
        guard var c = URLComponents(string: source) else { return source }
        c.fragment = nil; c.scheme = "https"; c.host = c.host?.lowercased()
        if c.host?.hasPrefix("www.") == true { c.host = String(c.host!.dropFirst(4)) }
        let kept = (c.queryItems ?? []).filter { q in !q.name.lowercased().hasPrefix("utm_") && !["fbclid", "gclid", "mc_cid", "mc_eid", "igshid", "ref_src"].contains(q.name.lowercased()) }
        c.queryItems = kept.isEmpty ? nil : kept
        while c.path.hasSuffix("/") { c.path.removeLast() }
        return c.string ?? source
    }
}

/// An article's words, then its highlights in a section at the end:
///
///     > The words that were highlighted
///
///     ^h7k2pq9x
///
///     A note about them
public struct ArticleBody: Sendable {
    private var lines: [String]
    private var head: Int?
    private var spans: [(at: Range<Int>, highlight: Highlight)] = []

    public init(_ body: String) {
        lines = body.components(separatedBy: "\n")
        // What's in a code block is the article's, whatever it looks like.
        var fence: String?
        let isCode = lines.map { l -> Bool in
            let t = l.trimmingCharacters(in: .whitespaces)
            if let f = fence { if t == f { fence = nil }; return true }
            if t.hasPrefix("```") || t.hasPrefix("~~~") { fence = String(t.prefix { $0 == t.first }); return true }
            return false
        }
        let marks = lines.indices.filter { !isCode[$0] && lines[$0].wholeMatch(of: /\^h[a-z0-9]{6,}(-\d+)?\s*/) != nil }
        // An article may have a heading of its own by that name. Only the one with marks under it, or nothing, is Hub's.
        head = lines.indices.last { !isCode[$0] && lines[$0].trimmingCharacters(in: .whitespaces) == "## Highlights" }
        if let h = head, !marks.contains(where: { $0 > h }), lines[(h + 1)...].contains(where: { !$0.allSatisfy(\.isWhitespace) }) { head = nil }
        guard let head else { return }
        var starts: [(start: Int, mark: Int, quote: String)] = []
        for m in marks where m > head {
            var i = m - 1
            while i > head, lines[i].allSatisfy(\.isWhitespace) { i -= 1 }
            let end = i
            while i > head, lines[i].hasPrefix(">") { i -= 1 }
            guard i < end else { continue }
            starts.append((i + 1, m, lines[(i + 1)...end].map { Self.plain($0.dropFirst().hasPrefix(" ") ? String($0.dropFirst(2)) : String($0.dropFirst())) }.joined(separator: "\n")))
        }
        for (n, s) in starts.enumerated() {
            var end = n + 1 < starts.count ? starts[n + 1].start : lines.count
            // Another section after this one is the user's.
            if let other = lines[(s.mark + 1)..<end].firstIndex(where: { $0.hasPrefix("# ") || $0.hasPrefix("## ") }) { end = other }
            let note = lines[(s.mark + 1)..<end].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines).replacing(/(?m)^\\(#{1,2} )/) { String($0.1) }
            spans.append((s.start..<end, Highlight(id: lines[s.mark].trimmingCharacters(in: .whitespaces).dropFirst().description, quote: s.quote, note: note)))
        }
    }
    public var highlights: [Highlight] { spans.map(\.highlight) }
    /// The article without its highlights.
    public var text: String { (head.map { Array(lines[..<$0]) } ?? lines).joined(separator: "\n").trimmingCharacters(in: .newlines) }

    /// Takes off the marks that keep a page's words from meaning something in Markdown.
    private static func plain(_ s: String) -> String { s.replacing(/\\([!-\/:-@\[-`{-~])/) { String($0.1) } }
    private static func write(_ h: Highlight) -> [String] {
        let note = h.note.trimmingCharacters(in: .whitespacesAndNewlines).replacing(/(?m)^(#{1,2} )/) { "\\" + String($0.1) }
        return Article.quoted(h.quote).components(separatedBy: "\n") + ["", "^" + h.id, ""] + (note.isEmpty ? [] : note.components(separatedBy: "\n") + [""])
    }
    public func adding(_ h: Highlight) -> String {
        var out = lines
        // After the last one, which may not be the end of the file.
        if head != nil, let last = spans.last { out.insert(contentsOf: (out[last.at.upperBound - 1].isEmpty ? [] : [""]) + Self.write(h), at: last.at.upperBound) }
        else {
            // Whatever is under the heading already stays, even if it can't be read as a highlight.
            while out.last?.allSatisfy(\.isWhitespace) == true { out.removeLast() }
            out += (head == nil ? ["", "## Highlights"] : []) + [""] + Self.write(h)
        }
        return out.joined(separator: "\n")
    }
    /// Changes the note on one, or removes it when there's nothing to put in its place.
    public func replacing(_ id: String, with new: Highlight?) -> String? {
        guard let span = spans.first(where: { $0.highlight.id == id }) else { return nil }
        var out = lines
        out.replaceSubrange(span.at, with: new.map(Self.write) ?? [])
        if new == nil, spans.count == 1, let head, out[(head + 1)...].allSatisfy({ $0.allSatisfy(\.isWhitespace) }) { out.removeSubrange(head...); while out.last?.allSatisfy(\.isWhitespace) == true { out.removeLast() }; out.append("") }
        return out.joined(separator: "\n")
    }
    /// The text swapped for another, with the highlights kept.
    public func withText(_ markdown: String) -> String {
        "\n" + markdown + "\n" + (head.map { "\n" + lines[$0...].joined(separator: "\n") } ?? "")
    }
    /// The same for a fresh copy of the page. Paragraphs that aren't in it may be the user's own, so they're kept below it.
    public func refreshed(_ markdown: String) -> String {
        let heading = "### Kept from before", new = Set(markdown.components(separatedBy: "\n\n").map(WebPage.squash) + [heading])
        let left = text.components(separatedBy: "\n\n").filter { let p = WebPage.squash($0); return !p.isEmpty && !new.contains(p) }
        return withText(left.isEmpty ? markdown : ([markdown, heading] + left).joined(separator: "\n\n"))
    }
}

// MARK: Daily review

/// When a highlight comes round again.
public struct ReviewTiming: Hashable, Sendable {
    public var due: Day, interval: Double, ease: Double, last: Day?
    public init(due: Day, interval: Double, ease: Double, last: Day?) { (self.due, self.interval, self.ease, self.last) = (due, interval, ease, last) }

    public enum Grade: Int, CaseIterable, Sendable { case soon = 1, good, later }
    /// Each time round, the gap grows. “Soon” starts it again and makes it grow more slowly from then on.
    public static func next(_ old: ReviewTiming?, _ grade: Grade, today: Day) -> ReviewTiming {
        let ease = old?.ease ?? 2.3, was = old?.interval ?? 0
        // Shown early, it has only been remembered for the days that have passed.
        let held = old.flatMap { o in o.due > today ? o.last.map { Double($0.days(to: today)) } : nil } ?? was
        let (gap, new): (Double, Double) = switch grade {
        case .soon: (1, max(1.3, ease - 0.2))
        case .good: (was < 1 ? 3 : max(was, held * ease), ease)
        case .later: (was < 1 ? 7 : max(was, held * ease * 1.5), min(3, ease + 0.1))
        }
        let days = min(gap, 365)
        return ReviewTiming(due: today.adding(max(1, Int(days.rounded()))), interval: days, ease: new, last: today)
    }
}

public struct ReviewItem: Hashable, Sendable, Identifiable {
    public var highlight: Highlight, article: Article
    public var id: String { highlight.id }
    public init(highlight: Highlight, article: Article) { (self.highlight, self.article) = (highlight, article) }
}

public enum DailyReview {
    /// What's left of today's five to ten. New highlights wait a day, since they were only just read.
    public static func left(_ articles: [Article], _ timings: [String: ReviewTiming], today: Day) -> [ReviewItem] {
        let all = articles.flatMap { a in a.highlights.map { ReviewItem(highlight: $0, article: a) } }
        let done = all.count { timings[$0.id]?.last == today }
        let open = all.filter { timings[$0.id]?.last != today }.sorted { (due($0, timings), $0.id) < (due($1, timings), $1.id) }
        let ready = open.count { due($0, timings) <= today }
        // On a thin day, some come early.
        let want = min(10, max(5, ready + done)) - done
        return Array(open.prefix(max(0, want)))
    }
    private static func due(_ i: ReviewItem, _ t: [String: ReviewTiming]) -> Day { t[i.id]?.due ?? Day(String(i.article.saved.prefix(10)))?.adding(1) ?? Day("2000-01-01")! }
}

extension LocalStore {
    public func reviews() throws -> [String: ReviewTiming] {
        try db.read { db in
            Dictionary(try Row.fetchAll(db, sql: "SELECT highlight, due, interval, ease, last FROM reviews").compactMap { r in
                Day(r["due"] as String).map { (r["highlight"] as String, ReviewTiming(due: $0, interval: r["interval"], ease: r["ease"], last: (r["last"] as String?).flatMap { Day($0) })) }
            }) { a, _ in a }
        }
    }
}

// MARK: Showing an article

/// One paragraph of an article's Markdown.
public struct ArticleBlock: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case heading(Int), paragraph, item(String), code, row(isHead: Bool), rule }
    public var kind: Kind, text: String, depth = 0, isQuoted = false

    public static func read(_ markdown: String) -> [ArticleBlock] {
        var out: [ArticleBlock] = [], open: ArticleBlock?, fence: String?, isQuotedCode = false, code: [String] = []
        // How far in each open list's words start.
        var lists: [Int] = []
        func close() { if let o = open { out.append(o) }; open = nil }
        for raw in markdown.components(separatedBy: "\n") {
            var line = Substring(raw.replacing("\t", with: "    ")), quoted = false
            if let f = fence {
                if isQuotedCode {
                    // The quote ends the block too.
                    guard line.hasPrefix(">") else { out.append(.init(kind: .code, text: code.joined(separator: "\n"), isQuoted: true)); fence = nil; code = []; if !line.allSatisfy(\.isWhitespace) { open = .init(kind: .paragraph, text: String(line)) }; continue }
                    line = line.dropFirst(); if line.hasPrefix(" ") { line = line.dropFirst() }
                }
                if line.trimmingCharacters(in: .whitespaces) == f { out.append(.init(kind: .code, text: code.joined(separator: "\n"))); fence = nil; code = [] } else { code.append(isQuotedCode ? String(line) : raw) }
                continue
            }
            while line.drop(while: { $0 == " " }).hasPrefix(">") { quoted = true; line = line.drop { $0 == " " }.dropFirst(); if line.hasPrefix(" ") { line = line.dropFirst() } }
            let space = line.prefix { $0 == " " }.count, words = line.dropFirst(space)
            if words.isEmpty { close(); continue }
            if let o = open, o.isQuoted != quoted { close() }
            if words.hasPrefix("```") || words.hasPrefix("~~~") { close(); fence = String(words.prefix { $0 == words.first }); isQuotedCode = quoted; continue }
            if let m = words.prefixMatch(of: /(#{1,6})\s+(.*)/) { close(); lists = []; out.append(.init(kind: .heading(m.1.count), text: String(m.2), isQuoted: quoted)); continue }
            if words.wholeMatch(of: /(?:-\s*){3,}|(?:\*\s*){3,}|(?:_\s*){3,}/) != nil { close(); lists = []; out.append(.init(kind: .rule, text: "")); continue }
            if let m = words.prefixMatch(of: /([-*+]|\d{1,9}[.)])\s+(.*)/) {
                close()
                while let l = lists.last, space < l { lists.removeLast() }
                open = .init(kind: .item(String(m.1)), text: String(m.2), depth: lists.count, isQuoted: quoted)
                lists.append(space + m.1.count + 1)
                continue
            }
            if words.hasPrefix("|"), words.trimmingCharacters(in: .whitespaces).hasSuffix("|"), words.count > 2 {
                close(); lists = []
                if words.allSatisfy({ "|-: ".contains($0) }) { if let n = out.indices.last, case .row = out[n].kind { out[n].kind = .row(isHead: true) } } else { out.append(.init(kind: .row(isHead: false), text: String(words))) }
                continue
            }
            if space == 0, open == nil { lists = [] }
            if var o = open {
                // Two spaces at the end of a line keep the break.
                if o.text.hasSuffix("  ") { o.text = o.text.trimmingCharacters(in: .whitespaces) + "\u{2028}" + words } else { o.text += " " + words }
                open = o
            } else { open = .init(kind: .paragraph, text: String(words), depth: lists.count, isQuoted: quoted) }
        }
        close()
        if fence != nil { out.append(.init(kind: .code, text: code.joined(separator: "\n"))) }
        return out
    }
    public static func cells(_ row: String) -> [String] {
        row.trimmingCharacters(in: .whitespaces).dropFirst().dropLast().replacing("\\|", with: "\u{1}").split(separator: "|", omittingEmptySubsequences: false).map { $0.replacing("\u{1}", with: "|").trimmingCharacters(in: .whitespaces) }
    }
}

/// Finds a highlight's words in an article as it's drawn. Spaces, line breaks and list marks don't count, so words still match after a small change in layout.
public struct QuoteFinder: Sendable {
    private let units: [UInt16], places: [Int]
    private static func counts(_ u: UInt16) -> Bool { u > 32 && u != 0xA0 && u != 0x2022 && u != 0x2028 && u != 0x2502 && u != 0xFFFC }
    public init(_ text: String, from start: Int = 0) {
        var units: [UInt16] = [], places: [Int] = []
        for (n, u) in text.utf16.enumerated() where n >= start && Self.counts(u) { units.append(u); places.append(n) }
        (self.units, self.places) = (units, places)
    }
    public static func tidy(_ s: String) -> String {
        s.replacing("\u{2028}", with: "\n").components(separatedBy: "\n").map { WebPage.squash($0.replacing("•\t", with: "").replacing("│", with: " ")) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }
    private func starts(_ quote: String, _ each: (Int, Int) -> Bool) {
        let want = quote.utf16.filter(Self.counts)
        guard let first = want.first, want.count <= units.count else { return }
        for i in 0...(units.count - want.count) where units[i] == first {
            var n = 1
            while n < want.count, units[i + n] == want[n] { n += 1 }
            if n == want.count, !each(i, want.count) { return }
        }
    }
    /// The nth place the words come up, or the last if there are fewer now.
    public func find(_ quote: String, _ n: Int = 1) -> NSRange? {
        var out: NSRange?, left = n
        starts(quote) { i, count in out = NSRange(location: places[i], length: places[i + count - 1] - places[i] + 1); left -= 1; return left > 0 }
        return out
    }
    public func occurrence(of quote: String, at location: Int) -> Int {
        // The first letter of a selection may be a space, which isn't counted.
        let from = places.first { $0 >= location } ?? location
        var n = 0
        starts(quote) { i, _ in if places[i] <= from { n += 1 }; return places[i] < from }
        return max(1, n)
    }
}
