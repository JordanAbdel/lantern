import Foundation

/// What someone changed, along with the text they were looking at when they changed it.
public struct Edit: Codable, Sendable {
    public var path: String
    public var base: String
    /// A `nil` value removes the property.
    public var properties: [String: PropertyValue?]
    public var body: String?
    /// Set when one of Hub's own rules made it, so another rule can follow.
    var isFromRule = false
    private enum CodingKeys: CodingKey { case path, base, properties, body }

    public init(path: String, base: String, properties: [String: PropertyValue?] = [:], body: String? = nil) {
        self.path = path
        self.base = base
        self.properties = properties
        self.body = body
    }
}

public enum Merge {
    public enum Outcome: Equatable, Sendable {
        case write(String)
        /// Holds the edit applied to the text it started from, to save beside the vault version.
        case conflict(String)
    }

    /// Properties Hub fills in by itself, so a difference in them is never a conflict.
    static let automatic: Set<String> = ["updated", "completed"]

    public static func apply(_ edit: Edit, to current: String) -> Outcome {
        let base = MarkdownFile(edit.base)
        var mine = base
        for (key, value) in edit.properties { mine.set(key, value) }
        if let body = edit.body { mine.body = body }
        if current.utf8.elementsEqual(edit.base.utf8) { return .write(mine.text) }

        var merged = MarkdownFile(current)
        if merged.problem != nil { return .conflict(mine.text) }
        for (key, value) in edit.properties {
            let untouched = merged.raw(key) == base.raw(key) || (merged.raw(key) != nil && merged[key].means(base[key]))
            let sameResult = merged[key].means(value ?? .empty)
            if merged[key] == .unsupported { if automatic.contains(key) { continue }; if value != .unsupported { return .conflict(mine.text) } }
            guard untouched || sameResult || automatic.contains(key) else { return .conflict(mine.text) }
            merged.set(key, value)
        }
        if let body = edit.body {
            guard let text = threeWay(base: base.body, a: merged.body, b: body) else { return .conflict(mine.text) }
            merged.body = text
        }
        return .write(merged.text)
    }

    struct Hunk: Equatable { var range: Range<Int>; var lines: [String] }

    /// Combines two sets of line changes. Returns nil if they touch the same or neighbouring lines.
    static func threeWay(base: String, a: String, b: String) -> String? {
        if a == b || b == base { return a }
        if a == base { return b }
        let lines = MarkdownFile.lines(base)
        let left = hunks(lines, MarkdownFile.lines(a)), right = hunks(lines, MarkdownFile.lines(b))
        for x in left { for y in right where x != y && x.range.lowerBound <= y.range.upperBound && y.range.lowerBound <= x.range.upperBound { return nil } }
        var out: [String] = [], at = 0
        let ordered = (left + right.filter { !left.contains($0) }).sorted { $0.range.lowerBound < $1.range.lowerBound }
        for hunk in ordered {
            out += lines[at..<hunk.range.lowerBound] + hunk.lines
            at = hunk.range.upperBound
        }
        return (out + lines[at...]).joined()
    }

    static func hunks(_ old: [String], _ new: [String]) -> [Hunk] {
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var out: [Hunk] = [], i = 0, j = 0
        while i < old.count || j < new.count {
            let start = i
            var lines: [String] = []
            while true {
                if i < old.count, removed.contains(i) { i += 1 }
                else if j < new.count, inserted.contains(j) { lines.append(new[j]); j += 1 }
                else { break }
            }
            if i > start || !lines.isEmpty { out.append(Hunk(range: start..<i, lines: lines)) } else { i += 1; j += 1 }
        }
        return out
    }
}
