import Foundation
import GRDB

/// An issue's text below its properties: the description, then a comments section. Putting it back together unchanged gives the same bytes.
public struct IssueBody: Equatable, Sendable {
    public struct Comment: Equatable, Sendable {
        /// "2026-12-27 20:20", as in the file.
        public var stamp: String
        public var text: String { IssueBody.unescaped(raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? "") }
        /// The heading and the comment.
        fileprivate var raw: String
        /// Another section someone put below this comment. It isn't Hub's, so it stays when the comment goes.
        fileprivate var after = ""
        /// Local time.
        public var date: Date? { IssueBody.format.date(from: stamp) }
        /// The same comment, even if the space around it changed.
        public func isSame(as other: Comment) -> Bool { stamp == other.stamp && text == other.text }
    }
    private var top: String, heading: String, after = ""
    public private(set) var comments: [Comment] = []

    fileprivate static let format: DateFormatter = {
        let f = DateFormatter()
        (f.locale, f.calendar, f.dateFormat) = (Locale(identifier: "en_US_POSIX"), Calendar(identifier: .gregorian), "yyyy-MM-dd HH:mm")
        return f
    }()
    private static func isHeading(_ line: String) -> Bool { line.trimmingCharacters(in: .whitespacesAndNewlines) == "## Comments" && line.hasPrefix("#") }
    private static func stamp(_ line: String) -> String? { line.prefixMatch(of: /### ([0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2})\s*$/).map { String($0.1) } }

    /// Steps through lines and knows which are inside a code block, where a # is only a character.
    private struct Fence {
        var mark: String?
        /// True if the line is ordinary text.
        mutating func step(_ line: String) -> Bool {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if let open = mark { if t.hasPrefix(open), t.allSatisfy({ $0 == open.first }) { mark = nil }; return false }
            guard let open = ["```", "~~~"].first(where: t.hasPrefix), open == "~~~" || !t.drop(while: { $0 == "`" }).contains("`") else { return true }
            mark = open
            return false
        }
    }
    private static func isSection(_ line: String) -> Bool { line.prefixMatch(of: /#{1,2}[ \t]/) != nil }

    /// Where the comments start. A code block above them may have been left open, often because it's still being typed. Then what follows the heading makes sense by itself, which it doesn't if the heading is only an example inside a finished block.
    private static func start(_ lines: [String]) -> Int? {
        var fence = Fence()
        for (n, line) in lines.enumerated() {
            let isText = fence.step(line)
            if isHeading(line), isText || isWhole(lines[(n + 1)...]) { return n }
        }
        return nil
    }
    private static func isWhole(_ lines: ArraySlice<String>) -> Bool {
        var fence = Fence()
        for line in lines { if stamp(line) != nil, fence.mark != nil { return false }; _ = fence.step(line) }
        return fence.mark == nil
    }

    public init(_ body: String) {
        let lines = MarkdownFile.lines(body)
        guard let at = Self.start(lines) else { (top, heading) = (body, ""); return }
        (top, heading) = (lines[..<at].joined(), lines[at])
        var fence = Fence(), isForeign = false
        for line in lines[(at + 1)...] {
            if let s = Self.stamp(line) { comments.append(Comment(stamp: s, raw: line)); (fence, isForeign) = (Fence(), false); continue }
            if fence.step(line), Self.isSection(line) { isForeign = true }
            switch (comments.isEmpty, isForeign) {
            case (true, false): heading += line
            case (true, true): after += line
            case (false, false): comments[comments.count - 1].raw += line
            case (false, true): comments[comments.count - 1].after += line
            }
        }
    }

    public var text: String { top + rest }
    private var rest: String { heading + after + comments.map { $0.raw + $0.after }.joined() }

    public var description: String {
        get { top.trimmingCharacters(in: .newlines) }
        set {
            guard newValue != description else { return }
            // A line that looks like the comments section would become it, so it's escaped.
            var lines = MarkdownFile.lines(newValue.trimmingCharacters(in: .newlines))
            let below = heading.isEmpty ? [] : MarkdownFile.lines("\n" + rest)
            if !lines.isEmpty, !below.isEmpty { lines[lines.count - 1] += "\n" }
            while let n = Self.start(lines + below), n < lines.count { lines[n] = "\\" + lines[n] }
            var safe = lines.joined()
            if !lines.isEmpty, !below.isEmpty { safe.removeLast() }
            top = safe.isEmpty ? "\n" : "\n" + safe + "\n" + (heading.isEmpty ? "" : "\n")
        }
    }

    private static func isStampOrSection(_ line: Substring, isText: Bool) -> Bool { stamp(String(line)) != nil || isText && isSection(String(line)) }
    /// Lines that would end the comment get a backslash, and a code block left open is closed, so it can't swallow what comes after.
    private static func raw(_ stamp: String, _ text: String) -> String {
        var fence = Fence()
        var safe = MarkdownFile.lines(text.trimmingCharacters(in: .whitespacesAndNewlines)).map { let isText = fence.step($0); return isStampOrSection($0.drop { $0 == "\\" }, isText: isText) ? "\\" + $0 : $0 }.joined()
        if let open = fence.mark { safe += "\n" + open }
        return "### \(stamp)\n\(safe)\n"
    }
    private static func unescaped(_ text: String) -> String {
        guard text.contains("\\#") else { return text }
        var fence = Fence()
        return MarkdownFile.lines(text).map { let isText = fence.step($0); return $0.hasPrefix("\\") && isStampOrSection($0.drop { $0 == "\\" }, isText: isText) ? String($0.dropFirst()) : $0 }.joined()
    }
    private static func closed(_ s: String) -> String { s.isEmpty || s.hasSuffix("\n\n") ? s : s + (s.hasSuffix("\n") ? "\n" : "\n\n") }

    public mutating func add(comment: String, at date: Date = .now) {
        if heading.isEmpty { top = Self.closed(top.isEmpty ? "\n" : top); heading = "## Comments\n\n" }
        let stamp = Self.format.string(from: date)
        var new = Comment(stamp: stamp, raw: Self.raw(stamp, comment))
        // It goes straight after the last comment, above any section that isn't Hub's.
        if let n = comments.indices.last { comments[n].raw = Self.closed(comments[n].raw); (new.after, comments[n].after) = (comments[n].after, "") }
        else { heading = Self.closed(heading); (new.after, after) = (after, "") }
        if !new.after.isEmpty { new.raw = Self.closed(new.raw) }
        comments.append(new)
    }
    /// Finds the comment by what it says, since its place can have moved. False if it's not there as it was seen.
    public mutating func replace(_ old: Comment, with text: String?) -> Bool {
        guard let n = comments.firstIndex(where: { $0.isSame(as: old) }) else { return false }
        if let text { comments[n].raw = Self.raw(old.stamp, text) + (n < comments.count - 1 || !comments[n].after.isEmpty ? "\n" : "") }
        else {
            let gone = comments.remove(at: n)
            if n > 0 { comments[n - 1].after += gone.after } else { after += gone.after }
        }
        return true
    }
}

extension MarkdownFile {
    /// This file's text with a different body.
    func text(body: String) -> String { var f = self; f.body = body; return f.text }
}

public enum IssueText {
    /// An edit that changes an issue's description or comments, or nil if nothing would change.
    public static func edit(_ path: String, _ text: String, _ change: (inout IssueBody) throws -> Void) rethrows -> Edit? {
        let file = MarkdownFile(text)
        var body = IssueBody(file.body)
        try change(&body)
        return body.text.utf8.elementsEqual(file.body.utf8) ? nil : Edit(path: path, base: text, body: body.text)
    }
    public static func description(_ text: String) -> String { IssueBody(MarkdownFile(text).body).description }
    public static func comments(_ text: String) -> [IssueBody.Comment] { IssueBody(MarkdownFile(text).body).comments }
    /// The same file with another description, to use as the starting point of a later edit.
    public static func with(_ text: String, description: String) -> String {
        let file = MarkdownFile(text)
        var body = IssueBody(file.body)
        body.description = description
        return file.text(body: body.text)
    }
    /// What someone is still typing, brought up to date with a version that has changed underneath. Nil if they touch the same lines.
    public static func rebase(_ typed: String, from old: String, onto new: String) -> String? { Merge.threeWay(base: old + "\n", a: new + "\n", b: typed + "\n").map { $0.hasSuffix("\n") ? String($0.dropLast()) : $0 } }
}

/// A starting point for new issues, kept in `Hub/Templates/`.
public struct Template: Sendable, Equatable, Identifiable {
    public var path: String, name: String, issue: NewIssue
    public var id: String { path }

    public init(_ file: MarkdownFile, path: String) {
        self.path = path
        name = file["title"].text ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        issue = NewIssue(title: file["issue_title"].text ?? "")
        issue.body = file.body.trimmingCharacters(in: .newlines)
        issue.status = file["status"].text
        issue.priority = file["priority"].text.flatMap(Priority.init(key:)) ?? .none
        issue.estimate = file["estimate"].text.flatMap(Double.init).flatMap { $0.isFinite ? $0 : nil }
        issue.labels = file["labels"].items
        issue.project = file["project"].items.first.map(linkTarget)
        issue.assignee = file["assignee"].text
    }

    /// A path made from a name, that nothing has yet.
    static func free(_ folder: String, _ name: String, _ usual: String, _ taken: Set<String>) -> String {
        let slug = name.lowercased().folding(options: .diacriticInsensitive, locale: nil).replacing(/[^\p{L}\p{N}]+/, with: "-").trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let stem = folder + (slug.isEmpty ? usual : String(slug.prefix(60))), used = Set(taken.map { $0.lowercased() })
        var path = stem + ".md", n = 2
        while used.contains(path.lowercased()) { path = "\(stem)-\(n).md"; n += 1 }
        return path
    }

    /// Where it goes and what it holds. `taken` are the paths in use.
    public static func file(name: String, _ issue: NewIssue, taken: Set<String>) -> (path: String, text: String) {
        let path = free("Hub/Templates/", name, "template", taken)
        var f = MarkdownFile(body: issue.body.isEmpty ? "\n" : "\n" + issue.body + "\n")
        f.set("type", .string("template"))
        f.set("title", .string(name))
        if !issue.title.isEmpty { f.set("issue_title", .string(issue.title)) }
        if let s = issue.status { f.set("status", .string(s)) }
        f.set("priority", .string(issue.priority.key))
        if let e = issue.estimate { f.set("estimate", .plain(e.short)) }
        f.set("labels", .list(issue.labels))
        if let p = issue.project { f.set("project", .string(link(p))) }
        if let a = issue.assignee { f.set("assignee", .string(a)) }
        return (path, f.text)
    }
}

/// One line of an issue's history.
public struct Activity: Sendable, Equatable {
    public struct Change: Sendable, Equatable { public var key: String, from: [String], to: [String] }
    public var at: Date, by: String, op: String, changes: [Change], description: Bool

    /// One line of the file, with the path it's about.
    static func parse(_ line: Data) -> (path: String, activity: Activity)? {
        guard let o = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let path = o["path"] as? String, let op = o["op"] as? String, let at = (o["at"] as? String).flatMap(Stamp.date) else { return nil }
        func list(_ v: Any?) -> [String] { (v as? [Any])?.map { "\($0)" } ?? (v is NSNull || v == nil ? [] : ["\(v!)"]) }
        let changes = (o["changes"] as? [String: [Any]] ?? [:]).sorted { $0.key < $1.key }.compactMap { $0.value.count == 2 ? Change(key: $0.key, from: list($0.value[0]), to: list($0.value[1])) : nil }
        return (path, Activity(at: at, by: o["by"] as? String ?? "me", op: op, changes: changes, description: o["body"] as? Bool == true))
    }

    /// An issue's history, oldest first. Like Linear, changes made in the first three minutes count as part of creating it.
    public static func read(vault: URL, path: String) -> [Activity] {
        let folder = vault.appending(path: "Hub/Activity"), needle = Data("\"\(path)\"".utf8)
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "jsonl" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        var out: [Activity] = []
        for file in files {
            guard let data = try? VaultWriter.read(file.path, name: file.lastPathComponent) else { continue }
            var from = data.startIndex
            while let hit = data.range(of: needle, in: from..<data.endIndex) {
                let start = data[..<hit.lowerBound].lastIndex(of: 0x0A).map { $0 + 1 } ?? data.startIndex, end = data[hit.upperBound...].firstIndex(of: 0x0A) ?? data.endIndex
                from = end
                if let (at, one) = Activity.parse(data[start..<end]), at == path { out.append(one) }
            }
        }
        let made = out.first { $0.op == "create" }?.at
        return out.filter { a in !(a.op == "edit" && (made.map { a.at.timeIntervalSince($0) < 180 } ?? false)) && (a.op != "edit" || a.description || !a.changes.isEmpty) }
    }
}

/// Something half-written, kept in local.sqlite.
public struct Draft: Sendable, Equatable, Identifiable {
    /// The new issue that was left open. There's only ever one.
    public static let open = "open"
    public static func comment(on path: String) -> String { "comment:" + path }
    public var id: String, json: String, updated: Date
    public init(id: String, json: String, updated: Date) { (self.id, self.json, self.updated) = (id, json, updated) }
    public var issue: NewIssue? { commentPath == nil ? try? JSONDecoder().decode(NewIssue.self, from: Data(json.utf8)) : nil }
    public var commentPath: String? { id.hasPrefix("comment:") ? String(id.dropFirst(8)) : nil }
}

extension LocalStore {
    /// Newest first.
    public func drafts() throws -> [Draft] {
        try db.read { try Row.fetchAll($0, sql: "SELECT id, json, updated FROM drafts ORDER BY updated DESC") }.map { Draft(id: $0["id"], json: $0["json"], updated: Date(timeIntervalSince1970: $0["updated"])) }
    }
}

/// What Return does at the end of a list item.
public enum ListItem: Equatable, Sendable {
    case none, end, more(String)
    public static func next(after line: String) -> ListItem {
        guard let m = line.firstMatch(of: /^([ \t]*)(?:([-*+])|(\d{1,9})([.)]))([ \t]+)(\[[ xX]\][ \t]+)?(.*)$/) else { return .none }
        if m.7.isEmpty { return .end }
        let mark = m.2.map(String.init) ?? "\((Int(m.3!) ?? 0) + 1)\(m.4!)"
        return .more("\(m.1)\(mark)\(m.5)\(m.6 == nil ? "" : "[ ] ")")
    }
}
