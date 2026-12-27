import Foundation
import libxml2

/// A web page boiled down to its title, its facts and its text as Markdown. Reads only; runs nothing on the page.
public struct WebPage: Sendable, Equatable {
    public var title = "", author: String?, site: String?, published: String?, markdown = "", words = 0
    /// Why there's less here than on the page, in words for a person.
    public var incomplete: String?

    final class Node {
        let tag: String, attributes: [String: String], text: String
        var children: [Node] = []
        unowned let parent: Node?
        init(_ tag: String, _ attributes: [String: String] = [:], text: String = "", parent: Node? = nil) { (self.tag, self.attributes, self.text, self.parent) = (tag, attributes, text, parent) }
        subscript(_ key: String) -> String? { attributes[key].flatMap { $0.isEmpty ? nil : $0 } }
        /// Depth is held to what the parser allows, so walking it can't run out of stack.
        func walk(_ visit: (Node) -> Bool) { if visit(self) { for c in children { c.walk(visit) } } }
        func all(_ tags: Set<String>) -> [Node] { var out: [Node] = []; walk { if tags.contains($0.tag) { out.append($0) }; return true }; return out }
        var words: String { var out = ""; walk { if $0.tag == "#text" { out += $0.text } else if $0.tag == "br" || WebPage.blocks.contains($0.tag) { out += " " }; return true }; return WebPage.squash(out) }
        var linkShare: Double { let whole = words.count; return whole == 0 ? 0 : Double(all(["a"]).reduce(0) { $0 + $1.words.count }) / Double(whole) }
    }

    static func squash(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    /// Chinese and Japanese don't put spaces between words, which are about two characters long.
    static func count(_ s: String) -> Int {
        var words = 0, solid = 0, inWord = false
        for u in s.unicodeScalars {
            if (0x3040...0x30FF).contains(u.value) || (0x3400...0x9FFF).contains(u.value) { solid += 1; inWord = false } else if u.properties.isWhitespace { inWord = false } else if !inWord { inWord = true; words += 1 }
        }
        return words + solid / 2
    }
    static let blocks: Set = ["p", "div", "section", "article", "main", "header", "footer", "aside", "nav", "h1", "h2", "h3", "h4", "h5", "h6", "ul", "ol", "li", "dl", "dt", "dd", "blockquote", "pre", "table", "thead", "tbody", "tr", "figure", "figcaption", "hr", "form", "body", "html", "address", "details", "summary", "center", "fieldset"]

    // MARK: Parsing

    /// The page's text. A site says how it's encoded in the header or near the top of the page.
    static func decode(_ data: Data, charset: String?) -> String {
        func named(_ name: String) -> String? {
            let e = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            return e == kCFStringEncodingInvalidId ? nil : String(data: data, encoding: String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(e)))
        }
        if let s = charset.flatMap(named) { return s }
        let top = String(decoding: data.prefix(4096), as: UTF8.self)
        if let m = top.firstMatch(of: /(?i)<meta[^>]+charset\s*=\s*["']?([a-z0-9_:-]+)/), let s = named(String(m.1)) { return s }
        return String(validating: data, as: UTF8.self) ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }

    static func parse(_ html: String) -> Node? {
        let data = Data(html.utf8)
        guard !data.isEmpty, data.count < Int(Int32.max) else { return nil }
        let options = Int32(HTML_PARSE_RECOVER.rawValue | HTML_PARSE_NOERROR.rawValue | HTML_PARSE_NOWARNING.rawValue | HTML_PARSE_NONET.rawValue)
        guard let doc = data.withUnsafeBytes({ htmlReadMemory($0.baseAddress!.assumingMemoryBound(to: CChar.self), Int32(data.count), nil, "utf-8", options) }) else { return nil }
        defer { xmlFreeDoc(doc) }
        guard let root = xmlDocGetRootElement(doc) else { return nil }
        func read(_ n: xmlNodePtr, _ parent: Node?, _ depth: Int) -> Node? {
            switch n.pointee.type {
            case XML_ELEMENT_NODE:
                var attributes: [String: String] = [:], a = n.pointee.properties
                while let one = a {
                    if let value = xmlNodeListGetString(doc, one.pointee.children, 1) { attributes[String(cString: one.pointee.name).lowercased()] = String(cString: value); free(value) } else { attributes[String(cString: one.pointee.name).lowercased()] = "" }
                    a = one.pointee.next
                }
                let out = Node(String(cString: n.pointee.name).lowercased(), attributes, parent: parent)
                var c = n.pointee.children
                while depth < 400, let one = c { if let child = read(one, out, depth + 1) { out.children.append(child) }; c = one.pointee.next }
                return out
            case XML_TEXT_NODE, XML_CDATA_SECTION_NODE: return n.pointee.content.map { Node("#text", text: String(cString: $0), parent: parent) }
            default: return nil
            }
        }
        return read(root, nil, 0)
    }

    // MARK: Reading a page

    public static func read(_ data: Data, charset: String? = nil, from url: URL) -> WebPage { read(decode(data, charset: charset), from: url) }

    public static func read(_ html: String, from url: URL) -> WebPage {
        var page = WebPage()
        guard let root = parse(html) else { page.title = url.host() ?? url.absoluteString; page.incomplete = "The page was empty"; return page }
        let facts = Facts(root)
        (page.author, page.site, page.published) = (facts.author, facts.site ?? url.host().map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }, facts.published)
        page.title = facts.title ?? url.host() ?? url.absoluteString

        let asksToSignIn = root.all(["input"]).contains { $0["type"]?.lowercased() == "password" }
        let body = root
        clean(body)
        let main = mainPart(of: body)
        var writer = MarkdownWriter(base: root.all(["base"]).first?["href"].flatMap { URL(string: $0, relativeTo: url)?.absoluteURL } ?? url, title: page.title)
        page.markdown = writer.write(main)
        page.words = Self.count(main.words)

        let seen = (page.title + " " + body.words.prefix(3000)).lowercased()
        if page.words < 400, facts.isFree == false { page.incomplete = "Only part of this is free to read. The rest is for subscribers" }
        else if page.words < 120, ["verify you are human", "are you a robot", "captcha", "just a moment", "checking your browser", "access denied", "unusual traffic", "enable javascript and cookies"].contains(where: seen.contains) { page.incomplete = "The site blocks apps from reading it"; page.markdown = "" }
        else if page.words < 120, asksToSignIn { page.incomplete = "The site asks for a login"; page.markdown = "" }
        else if page.words < 40 { page.incomplete = seen.contains("javascript") ? "The page is drawn by scripts, which Lantern doesn’t run" : "There wasn’t enough text on the page to read"; page.markdown = "" }
        return page
    }

    /// What a page says about itself in its head.
    private struct Facts {
        var title: String?, author: String?, site: String?, published: String?, isFree: Bool?
        init(_ root: Node) {
            var meta: [String: String] = [:]
            for m in root.all(["meta"]) { if let k = (m["property"] ?? m["name"] ?? m["itemprop"])?.lowercased(), let v = m["content"].map(squash), !v.isEmpty, meta[k] == nil { meta[k] = v } }
            var things: [[String: Any]] = []
            func gather(_ v: Any, _ depth: Int = 0) {
                guard depth < 5 else { return }
                if let list = v as? [Any] { list.forEach { gather($0, depth + 1) } } else if let o = v as? [String: Any] { things.append(o); if let g = o["@graph"] { gather(g, depth + 1) } }
            }
            for s in root.all(["script"]) where s["type"]?.lowercased().contains("ld+json") == true { if let v = try? JSONSerialization.jsonObject(with: Data(s.children.map(\.text).joined().utf8)) { gather(v) } }
            let article = things.first { t in ((t["@type"] as? [String]) ?? [t["@type"] as? String ?? ""]).contains { $0.hasSuffix("Article") || $0.hasSuffix("BlogPosting") || $0 == "Report" } }
            func name(_ v: Any?) -> String? {
                if let s = v as? String { return s }
                if let o = v as? [String: Any] { return o["name"] as? String }
                if let l = v as? [Any] { let all = l.compactMap { name($0) }; return all.isEmpty ? nil : all.joined(separator: ", ") }
                return nil
            }
            func tidy(_ s: String?) -> String? { s.map { squash($0.replacing("&amp;", with: "&").replacing("&#39;", with: "'").replacing("&quot;", with: "\"")) }.flatMap { $0.isEmpty ? nil : $0 } }
            site = meta["og:site_name"] ?? tidy(name(article?["publisher"]))
            var fromTag = root.all(["title"]).first?.words
            let heads = root.all(["h1"]).map(\.words).filter { !$0.isEmpty }
            // “Headline | The Site” is the headline when the page says it again in a heading.
            func short(_ t: String) -> String { heads.first { h in t.count > h.count && t.hasPrefix(h) && t.dropFirst(h.count).contains(/^\s*[|\-–—·:]\s/) } ?? t }
            fromTag = fromTag.map(short)
            title = meta["og:title"] ?? tidy(article?["headline"] as? String) ?? fromTag.flatMap { $0.isEmpty ? nil : $0 } ?? heads.first
            if let t = title, let site, let cut = [" | ", " - ", " – ", " — ", " · "].first(where: { t.hasSuffix($0 + site) }) { title = String(t.dropLast(cut.count + site.count)) }
            title = title.map(short)
            author = [tidy(name(article?["author"])), meta["author"], meta["article:author"], meta["parsely-author"], root.all(["a", "span"]).first { $0["rel"] == "author" || $0["itemprop"] == "author" }?.words]
                .compactMap(\.self).first { !$0.isEmpty && !$0.contains("://") && $0.count < 120 }
            let when = [meta["article:published_time"], article?["datePublished"] as? String, meta["datepublished"], meta["date"], root.all(["time"]).lazy.compactMap { $0["datetime"] }.first].compactMap(\.self).first
            published = when.map { String($0.prefix(10)) }.flatMap { Day($0)?.description }
            for t in things { if let f = t["isAccessibleForFree"] { isFree = (f as? Bool) ?? ((f as? String)?.lowercased() == "false" ? false : isFree) } }
        }
    }

    // MARK: Finding the article

    private static let never: Set = ["script", "style", "noscript", "template", "nav", "footer", "aside", "form", "button", "input", "select", "textarea", "iframe", "svg", "canvas", "dialog", "object", "embed", "video", "audio", "link", "meta", "base", "title"]
    /// Drops what isn't part of any article: menus, forms, adverts, and lists of other things to read.
    private static func clean(_ n: Node) {
        n.children.removeAll { c in
            if never.contains(c.tag) || c["hidden"] != nil || c.attributes.keys.contains("hidden") || c["aria-hidden"] == "true" && c.tag != "span" { return true }
            if let s = c["style"]?.lowercased().filter({ !$0.isWhitespace }), s.contains("display:none") || s.contains("visibility:hidden") { return true }
            if let role = c["role"], ["navigation", "complementary", "banner", "contentinfo", "dialog", "search", "menu"].contains(role) { return true }
            guard !["article", "main", "body", "p", "#text", "a", "h1", "h2", "h3"].contains(c.tag) else { return false }
            let name = ((c["class"] ?? "") + " " + (c["id"] ?? "")).lowercased()
            guard name.count > 1, name.contains(/(^|[\s_-])(comments?|sidebar|share|sharing|social|promo|related|recirc\w*|recommend\w*|newsletter|subscribe|signup|cookies?|consent|breadcrumbs?|nav|navbar|menu|advert\w*|ads?|sponsor\w*|popup|modal|toc|footer|pagination|skip-link|sr-only|visually-hidden|mw-editsection|navbox|metadata|reflist|infobox|noprint)([\s_-]|$)/) else { return false }
            // A wrapper with an unlucky name still holds the article.
            return c.words.count < 3000 && c.all(["article", "main"]).isEmpty
        }
        for c in n.children { clean(c) }
    }

    /// The deepest part of the page that still holds most of its real sentences.
    private static func mainPart(of body: Node) -> Node {
        var scores: [ObjectIdentifier: Double] = [:]
        @discardableResult func score(_ n: Node) -> Double {
            var own = 0.0
            if ["p", "pre", "blockquote", "li", "td", "dd"].contains(n.tag) || n.tag == "div" && n.children.contains(where: { $0.tag == "#text" && $0.text.count > 80 }) {
                let w = n.words
                if w.count >= 25 { own = (1 + Double(w.count { ",，、".contains($0) }) + min(Double(w.count) / 100, 5)) * max(0, 1 - n.linkShare * 1.5) * (n.tag == "li" ? 0.5 : 1) }
                scores[ObjectIdentifier(n)] = own
                return own
            }
            let sum = n.children.reduce(0) { $0 + score($1) }
            scores[ObjectIdentifier(n)] = sum
            return sum
        }
        score(body)
        // Of several articles on a page, one that holds nearly everything is the page's own.
        var at = body
        let whole = scores[ObjectIdentifier(body)] ?? 0
        if whole > 0, let own = body.all(["article", "main"]).filter({ (scores[ObjectIdentifier($0)] ?? 0) > whole * 0.5 }).last { at = own }
        while true {
            let sum = scores[ObjectIdentifier(at)] ?? 0
            guard sum > 0, let next = at.children.first(where: { (scores[ObjectIdentifier($0)] ?? 0) >= sum * 0.85 }), !["p", "pre", "blockquote", "li", "td", "tr", "tbody", "ul", "ol"].contains(next.tag) else { break }
            at = next
        }
        return at
    }
}

/// Writes a part of a page as Markdown that Obsidian reads the same way.
struct MarkdownWriter {
    let base: URL, title: String
    /// How many lists and quotes this is inside.
    private let depth: Int
    private var out: [String] = []
    init(base: URL, title: String, depth: Int = 0) { (self.base, self.title, self.depth) = (base, title, depth) }
    private typealias Node = WebPage.Node

    mutating func write(_ n: WebPage.Node) -> String {
        out = []
        block(n)
        if let first = out.first, first.lowercased() == Self.escape(title).lowercased() { out.removeFirst() }
        return out.map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n\n")
    }

    /// Words from a page can't turn into links, tags or formatting.
    static func escape(_ s: String) -> String {
        var out = ""
        var last: Character = " "
        let all = Array(s)
        for (i, c) in all.enumerated() {
            let next = i + 1 < all.count ? all[i + 1] : " "
            switch c {
            case "\\", "`", "*", "[", "]", "<", "$": out.append("\\")
            case "_" where !(last.isLetter || last.isNumber) || !(next.isLetter || next.isNumber): out.append("\\")
            case "#" where !next.isWhitespace && !(last.isLetter || last.isNumber): out.append("\\")
            case "=" where next == "=", "%" where next == "%", "~" where next == "~", "^" where last == " " && next == "h": out.append("\\")
            default: break
            }
            out.append(c); last = c
        }
        return out
    }
    /// Marks that mean something only at the start of a line.
    static func escapeStart(_ s: String) -> String {
        if let m = s.prefixMatch(of: /(\d{1,9})([.)])(\s|$)/) { return "\(m.1)\\\(m.2)" + s.dropFirst(m.1.count + 1) }
        if s.contains(/^([-+]|>|#{1,6}(?=\s|$)|=+\s*$|---)/) { return "\\" + s }
        return s
    }

    private func link(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty, !s.hasPrefix("#"), let url = URL(string: s, relativeTo: base)?.absoluteURL, ["http", "https", "mailto"].contains(url.scheme?.lowercased()) else { return nil }
        return url.absoluteString.replacing("(", with: "%28").replacing(")", with: "%29").replacing(" ", with: "%20")
    }

    private func inline(_ n: Node) -> String {
        func inside() -> String { n.children.map(inline).joined() }
        func wrap(_ mark: String) -> String {
            let s = inside(), t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !t.isEmpty, !t.contains("\u{0}"), !t.hasPrefix(mark), !t.hasSuffix("\\") else { return s }
            return (s.first!.isWhitespace ? " " : "") + mark + t + mark + (s.last!.isWhitespace ? " " : "")
        }
        switch n.tag {
        case "#text":
            let s = n.text.replacing(/\s+/, with: " ")
            return Self.escape(s)
        case "br": return "\u{0}"
        case "strong", "b": return wrap("**")
        case "em", "i", "cite": return wrap("*")
        case "s", "del", "strike": return wrap("~~")
        case "code", "kbd", "samp", "tt":
            let s = WebPage.squash(raw(n))
            return s.isEmpty ? "" : s.contains("`") ? "`` \(s) ``" : "`\(s)`"
        case "a":
            let s = inside(), t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let to = link(n["href"]), !t.isEmpty, !t.contains("\u{0}"), !t.contains("](") else { return s }
            return (s.first!.isWhitespace ? " " : "") + "[\(t)](\(to))" + (s.last!.isWhitespace ? " " : "")
        case "img": return image(n) ?? ""
        case "sup": let s = inside(); return s.contains(/^\\?\[?\s*\d+\s*\\?\]?$/) || n.all(["a"]).count > 0 ? "" : s
        default: return WebPage.blocks.contains(n.tag) ? " " + inside() + " " : inside()
        }
    }
    private func raw(_ n: Node) -> String { n.tag == "#text" ? n.text : n.tag == "br" ? "\n" : n.children.map(raw).joined() }
    private func image(_ n: Node) -> String? {
        let from = [n["data-src"], n["data-original"], n["src"], n["srcset"]?.split(separator: " ").first.map(String.init)].compactMap(\.self).first { !$0.hasPrefix("data:") }
        if let w = n["width"].flatMap(Int.init), w < 60 { return nil }
        guard let to = link(from) else { return nil }
        return "![\(Self.escape(WebPage.squash(n["alt"] ?? "")))](\(to))"
    }

    private mutating func paragraph(_ s: String, prefix: String = "") {
        let lines = s.split(separator: "\u{0}", omittingEmptySubsequences: true).map { WebPage.squash(String($0)) }.filter { !$0.isEmpty }.map(Self.escapeStart)
        if !lines.isEmpty { out.append(prefix + lines.joined(separator: "  \n")) }
    }
    private func isInline(_ n: Node) -> Bool {
        if n.tag == "#text" { return true }
        if WebPage.blocks.contains(n.tag) || n.tag == "picture" && false { return false }
        return n.children.allSatisfy(isInline)
    }

    /// Runs of words between blocks make paragraphs of their own.
    private mutating func blocks(_ children: [WebPage.Node]) {
        var run = ""
        for c in children {
            if isInline(c) { run += inline(c) } else { paragraph(run); run = ""; block(c) }
        }
        paragraph(run)
    }

    private mutating func block(_ n: WebPage.Node) {
        switch n.tag {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let words = WebPage.squash(inline(n).replacing("\u{0}", with: " ").replacing("**", with: ""))
            guard !words.isEmpty, n.words.lowercased() != title.lowercased() else { return }
            // The note's own sections are level two, so an article's start at three.
            out.append(String(repeating: "#", count: min(6, max(3, Int(n.tag.dropFirst())! + 1))) + " " + words)
        case "p", "figcaption", "dt", "summary", "address", "center":
            if n.children.allSatisfy(isInline) { paragraph(inline(n)) } else { blocks(n.children) }
        case "hr": out.append("---")
        case "pre":
            let code = raw(n).replacing("\r\n", with: "\n").trimmingCharacters(in: .newlines)
            guard !code.allSatisfy(\.isWhitespace) else { return }
            var fence = "```"; while code.contains(fence) { fence += "`" }
            let language = ((n["class"] ?? "") + " " + (n.all(["code"]).first?["class"] ?? "")).firstMatch(of: /(?:language|lang)-([a-zA-Z0-9+#]+)/).map { String($0.1) } ?? ""
            out.append(fence + language + "\n" + code + "\n" + fence)
        case "blockquote":
            let inside = nested(n.children)
            if !inside.isEmpty { out.append(inside.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? ">" : "> " + $0 }.joined(separator: "\n")) }
        case "ul", "ol":
            var number = n["start"].flatMap(Int.init) ?? 1, items: [String] = []
            for li in n.children where li.tag != "#text" {
                let inside = nested(li.tag == "li" ? li.children : [li])
                guard !inside.isEmpty else { continue }
                let mark = n.tag == "ol" ? "\(number). " : "- "
                number += 1
                let pad = String(repeating: " ", count: mark.count)
                items.append(mark + inside.replacing("\n\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).enumerated().map { $0 == 0 || $1.isEmpty ? String($1) : pad + $1 }.joined(separator: "\n"))
            }
            if !items.isEmpty { out.append(items.joined(separator: "\n")) }
        case "table":
            var own: [Node] = []
            n.walk { c in if c.tag == "tr" { own.append(c); return false }; return c === n || c.tag != "table" }
            let rows = own.map { r in r.children.filter { ["td", "th"].contains($0.tag) } }.filter { !$0.isEmpty }
            let width = rows.map(\.count).max() ?? 0
            // A table of one column, or with blocks inside, is there for layout.
            guard width > 1, width <= 60, width * rows.count <= 60_000, !rows.joined().contains(where: { !$0.all(["table", "p", "ul", "ol", "pre", "h2", "h3"]).isEmpty && $0.words.count > 400 }) else { for r in rows { for c in r { blocks(c.children) } }; return }
            func cells(_ r: [Node]) -> String { "| " + (0..<width).map { $0 < r.count ? WebPage.squash(inline(r[$0]).replacing("\u{0}", with: " ")).replacing("|", with: "\\|") : "" }.joined(separator: " | ") + " |" }
            out.append(([cells(rows[0]), "|" + String(repeating: " --- |", count: width)] + rows.dropFirst().map(cells)).joined(separator: "\n"))
        default: blocks(n.children)
        }
    }
    private func nested(_ children: [WebPage.Node]) -> String {
        // No real page goes this deep. Its words are kept.
        guard depth < 24 else { return Self.escapeStart(Self.escape(WebPage.squash(children.map(\.words).joined(separator: " ")))) }
        var inner = MarkdownWriter(base: base, title: title, depth: depth + 1)
        inner.blocks(children)
        return inner.out.joined(separator: "\n\n")
    }
}
