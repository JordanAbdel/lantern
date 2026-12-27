import CryptoKit
import Foundation

/// A front matter value Hub understands. Anything else is `.unsupported` and is kept as written.
public enum PropertyValue: Equatable, Sendable, Codable {
    case empty
    case string(String)
    /// Written without quotes: numbers, dates, booleans.
    case plain(String)
    case list([String])
    case unsupported

    public var text: String? {
        switch self {
        case .string(let s), .plain(let s): s.isEmpty ? nil : s
        default: nil
        }
    }

    /// A single value counts as a list of one, as Obsidian treats it.
    public var items: [String] {
        switch self {
        case .list(let items): items
        case .string(let s), .plain(let s): s.isEmpty ? [] : [s]
        default: []
        }
    }

    func means(_ other: PropertyValue) -> Bool {
        switch (self, other) {
        case (.unsupported, _), (_, .unsupported): false
        case (.list, _), (_, .list): items == other.items
        default: text == other.text
        }
    }
}

/// A Markdown file split so that putting it back together gives the same bytes.
public struct MarkdownFile: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        var key: String?
        /// Every line belonging to the property, with its line endings.
        var raw: String
    }

    private var opening = ""
    private var entries: [Entry] = []
    private var closing = ""
    public var body = ""
    /// Something about the front matter that stops Hub trusting it.
    public private(set) var problem: String?

    public var hasFrontMatter: Bool { !opening.isEmpty }

    public init(_ text: String) {
        let lines = Self.lines(text)
        guard let first = lines.first, Self.isFence(first.hasPrefix("\u{FEFF}") ? String(first.unicodeScalars.dropFirst()) : first) else {
            body = text
            return
        }
        guard let end = lines.dropFirst().firstIndex(where: Self.isFence) else {
            body = text
            problem = "The properties block is never closed"
            return
        }
        opening = first
        closing = lines[end]
        body = lines[(end + 1)...].joined()
        for line in lines[1..<end] {
            if let key = Self.key(of: line) {
                if entries.contains(where: { $0.key == key }) { problem = "The property “\(key)” appears twice" }
                entries.append(Entry(key: key, raw: line))
            } else if entries.isEmpty {
                entries.append(Entry(key: nil, raw: line))
            } else {
                entries[entries.count - 1].raw += line
            }
        }
    }

    /// A new file with an empty properties block.
    public init(body: String) {
        opening = "---\n"
        closing = "---\n"
        self.body = body
    }

    public var text: String {
        // A file can end at the closing fence. New body text must not join onto it.
        let gap = !closing.isEmpty && closing.utf8.last != 0x0A && !body.isEmpty ? newline : ""
        return opening + entries.map(\.raw).joined() + closing + gap + body
    }
    private var newline: String { opening.utf8.suffix(2).elementsEqual("\r\n".utf8) ? "\r\n" : "\n" }

    public var keys: [String] { entries.compactMap(\.key) }

    public subscript(key: String) -> PropertyValue {
        guard let entry = entries.first(where: { $0.key == key }) else { return .empty }
        return Self.parse(entry.raw)
    }

    func raw(_ key: String) -> String? { entries.first { $0.key == key }?.raw }

    /// Replaces one property and leaves every other byte alone. `nil` removes it.
    public mutating func set(_ key: String, _ value: PropertyValue?) {
        if case .unsupported? = value { return }
        // Adding a second block above one that was never closed would push the first into the body.
        if problem != nil, !hasFrontMatter { return }
        if !hasFrontMatter {
            opening = "---\n"
            closing = "---\n"
        }
        let index = entries.firstIndex { $0.key == key }
        guard let value else {
            if let index {
                let notes = Self.split(entries[index].raw).notes
                if notes.isEmpty { entries.remove(at: index) } else { entries[index] = Entry(key: nil, raw: notes) }
            }
            return
        }
        if let index, Self.parse(entries[index].raw) == value { return }
        guard let index else { entries.append(Entry(key: key, raw: Self.serialise(key, value) + newline)); return }
        let old = entries[index].raw
        if case .list(let items) = value, let kept = Self.blockList(old, items, newline) { entries[index].raw = kept; return }
        let parts = Self.split(old)
        entries[index].raw = Self.serialise(key, value) + parts.comment + newline + parts.notes
    }

    /// The comment on a property's own line, and the comment and blank lines stored with it.
    private static func split(_ raw: String) -> (comment: String, notes: String) {
        let all = lines(raw)
        guard let first = all.first else { return ("", "") }
        let line = first.trimmingCharacters(in: .newlines), bare = stripComment(line)
        let comment = bare.utf8.count < line.utf8.count && line.hasPrefix(bare) ? String(line.dropFirst(bare.count)) : ""
        let isNote = { (l: String) in let t = l.trimmingCharacters(in: .whitespacesAndNewlines); return t.isEmpty || t.hasPrefix("#") }
        // In a block of text a # is just a character, so only what follows the block counts.
        if parse(raw) == .unsupported { return ("", all.dropFirst().reversed().prefix { isNote($0) && !$0.hasPrefix(" ") && !$0.hasPrefix("\t") }.reversed().joined()) }
        return (comment.allSatisfy(\.isWhitespace) ? "" : comment, all.dropFirst().filter(isNote).joined())
    }

    /// Keeps a list written one item to a line that way, along with every line that hasn't changed.
    private static func blockList(_ raw: String, _ items: [String], _ newline: String) -> String? {
        let all = lines(raw)
        guard !items.isEmpty, all.count > 1, case .list = parse(raw), stripComment(all[0].trimmingCharacters(in: .whitespacesAndNewlines)).hasSuffix(":") else { return nil }
        var have: [(value: String, raw: String)] = [], waiting = "", indent: String?
        for line in all.dropFirst() {
            let t = stripComment(line.trimmingCharacters(in: .whitespacesAndNewlines))
            guard t.hasPrefix("-") else { waiting += line; continue }
            indent = indent ?? String(line.prefix { $0 == " " })
            guard let value = parseInline(t.dropFirst().trimmingCharacters(in: .whitespaces)).text else { waiting += line; continue }
            have.append((value, waiting + line))
            waiting = ""
        }
        var out = all[0]
        for item in items {
            if let n = have.firstIndex(where: { $0.value == item }) { out += have.remove(at: n).raw } else { out += (indent ?? "  ") + "- " + quoted(item) + newline }
        }
        // Comments above an item that has gone are still the user's.
        for gone in have { out += lines(gone.raw).dropLast().joined() }
        return out + waiting
    }

    // MARK: Lines

    /// Splits on LF and keeps the endings. Works on bytes because Swift treats CRLF as one character.
    static func lines(_ text: String) -> [String] {
        var out: [String] = []
        let bytes = text.utf8
        var start = bytes.startIndex
        while start != bytes.endIndex {
            let end = bytes[start...].firstIndex(of: 0x0A).map(bytes.index(after:)) ?? bytes.endIndex
            out.append(String(text[start..<end]))
            start = end
        }
        return out
    }

    private static func isFence(_ line: String) -> Bool {
        line.hasPrefix("---") && line.trimmingCharacters(in: .whitespacesAndNewlines) == "---"
    }

    private static func key(of line: String) -> String? {
        guard let first = line.unicodeScalars.first, !" \t#-\r\n[{".unicodeScalars.contains(first) else { return nil }
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if first == "\"" || first == "'" {
            let rest = text.dropFirst()
            guard let end = rest.firstIndex(of: Character(first)),
                  rest[rest.index(after: end)...].hasPrefix(":") else { return nil }
            return String(rest[..<end])
        }
        var from = text.startIndex
        while let colon = text[from...].firstIndex(of: ":") {
            let next = text.index(after: colon)
            if next == text.endIndex || text[next] == " " || text[next] == "\t" { return String(text[..<colon]) }
            from = next
        }
        return nil
    }

    // MARK: Values

    private static func parse(_ raw: String) -> PropertyValue {
        let all = lines(raw).map { $0.trimmingCharacters(in: .newlines) }
        guard let first = all.first, let key = key(of: first) else { return .unsupported }
        let skip = first.hasPrefix("\"") || first.hasPrefix("'") ? key.count + 3 : key.count + 1
        let inline = stripComment(String(first.dropFirst(skip)).trimmingCharacters(in: .whitespaces))
        let rest = all.dropFirst().map { stripComment($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }

        if rest.isEmpty { return inline.isEmpty ? .empty : parseInline(inline) }
        if inline.isEmpty {
            var items: [String] = []
            for line in rest {
                guard line == "-" || line.hasPrefix("- ") else { return .unsupported }
                let item = line.dropFirst().trimmingCharacters(in: .whitespaces)
                switch item.isEmpty ? .empty : parseInline(item) {
                case .string(let s), .plain(let s): items.append(s)
                case .empty: continue
                default: return .unsupported
                }
            }
            return .list(items)
        }
        if inline.hasPrefix("["), rest.last?.hasSuffix("]") == true {
            return parseInline(([inline] + rest).joined(separator: " "))
        }
        return .unsupported
    }

    private static func stripComment(_ s: String) -> String {
        var quote: Character?
        var previous: Character = " "
        var index = s.startIndex
        while index != s.endIndex {
            let c = s[index]
            if let q = quote {
                if c == "\\", q == "\"" {
                    index = s.index(after: index)
                    if index == s.endIndex { break }
                } else if c == q { quote = nil }
            } else if c == "#", previous == " " || previous == "\t" {
                return s[..<index].trimmingCharacters(in: .whitespaces)
            } else if c == "\"" || c == "'", " [,-\t".contains(previous) {
                quote = c
            }
            previous = c
            index = s.index(after: index)
        }
        return s
    }

    private static func parseInline(_ s: String) -> PropertyValue {
        // An unquoted [[link]] is a nested list in YAML, but people mean a link.
        if s.hasPrefix("[["), s.hasSuffix("]]"), !s.dropFirst(2).contains("[") { return .string(s) }
        if s.hasPrefix("[") {
            guard s.hasSuffix("]"), let parts = splitList(String(s.dropFirst().dropLast())) else { return .unsupported }
            var items: [String] = []
            for part in parts where !part.isEmpty {
                switch parseInline(part) {
                case .string(let v), .plain(let v): items.append(v)
                case .empty: continue
                default: return .unsupported
                }
            }
            return .list(items)
        }
        if s.hasPrefix("\"") {
            guard s.count > 1, s.hasSuffix("\"") else { return .unsupported }
            return unescape(s.dropFirst().dropLast()).map(PropertyValue.string) ?? .unsupported
        }
        if s.hasPrefix("'") {
            guard s.count > 1, s.hasSuffix("'") else { return .unsupported }
            return .string(s.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'"))
        }
        if let c = s.first, "{&*!|>%@`".contains(c) { return .unsupported }
        if s == "~" || s == "null" { return .empty }
        return isPlainType(s) ? .plain(s) : .string(s)
    }

    private static func splitList(_ s: String) -> [String]? {
        var parts: [String] = [], current = "", quote: Character?, depth = 0
        var escaped = false
        for c in s {
            if escaped { current.append(c); escaped = false; continue }
            if let q = quote {
                if c == "\\", q == "\"" { escaped = true } else if c == q { quote = nil }
            } else if c == "\"" || c == "'", current.allSatisfy({ $0 == " " }) {
                quote = c
            } else if c == "[" { depth += 1 } else if c == "]" { depth -= 1 } else if c == ",", depth == 0 {
                parts.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
                continue
            }
            current.append(c)
        }
        guard quote == nil, depth == 0 else { return nil }
        return parts + [current.trimmingCharacters(in: .whitespaces)]
    }

    private static func unescape(_ s: Substring) -> String? {
        var out = "", index = s.startIndex
        while index != s.endIndex {
            guard s[index] == "\\" else {
                if s[index] == "\"" { return nil }
                out.append(s[index]); index = s.index(after: index); continue
            }
            index = s.index(after: index)
            guard index != s.endIndex else { return nil }
            let digits: Int
            switch s[index] {
            case "n": out.append("\n"); digits = 0
            case "t": out.append("\t"); digits = 0
            case "r": out.append("\r"); digits = 0
            case "\"", "\\", "/": out.append(s[index]); digits = 0
            case "x": digits = 2
            case "u": digits = 4
            case "U": digits = 8
            default: return nil
            }
            index = s.index(after: index)
            if digits > 0 {
                guard let end = s.index(index, offsetBy: digits, limitedBy: s.endIndex),
                      let code = UInt32(s[index..<end], radix: 16), let scalar = Unicode.Scalar(code) else { return nil }
                out.unicodeScalars.append(scalar)
                index = end
            }
        }
        return out
    }

    private static func isPlainType(_ s: String) -> Bool {
        if ["true", "false", "yes", "no", "on", "off", "null", "~"].contains(s.lowercased()) { return true }
        if Double(s) != nil { return true }
        return s.wholeMatch(of: /\d{4}-\d{2}-\d{2}([T ][\d:.]+(Z|[+-]\d{2}:?\d{2})?)?/) != nil
    }

    /// Text some YAML readers would take for a number, time or yes/no: 0o17, 1_000, 12:30, y.
    private static func looksTyped(_ s: String) -> Bool {
        s.wholeMatch(of: /[yYnN]|[-+.]?\d[\d_a-fA-FxXoO.:eE+\-]*/) != nil
    }

    private static func quoted(_ s: String) -> String {
        let safe = s.first.map { $0.isLetter || $0.isNumber } ?? false
            && s.last != " " && s.last != ":" && !isPlainType(s) && !looksTyped(s) && !s.contains(": ") && !s.contains(" #")
            && !s.contains { ",[]{}\"\\".contains($0) || $0.isNewline || $0.unicodeScalars.contains { $0.value < 0x20 } }
        if safe { return s }
        var out = "\""
        for scalar in s.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value) || [0x2028, 0x2029, 0xFEFF].contains(scalar.value):
                out += String(format: "\\u%04X", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out + "\""
    }

    private static func serialise(_ key: String, _ value: PropertyValue) -> String {
        switch value {
        case .empty, .unsupported: "\(key):"
        case .plain(let s): isPlainType(s) ? "\(key): \(s)" : "\(key): \(quoted(s))"
        case .string(let s): s.isEmpty ? "\(key):" : "\(key): \(quoted(s))"
        case .list(let items): "\(key): [\(items.map(quoted).joined(separator: ", "))]"
        }
    }
}

public func contentHash(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
