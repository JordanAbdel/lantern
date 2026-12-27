import HubCore
import Observation
import SwiftUI

/// The open issue: its file, and whatever has been typed but not saved yet.
@Observable final class IssueDoc {
    let path: String
    /// As it was last seen, so the page can stay open if the file goes while something on it isn't saved.
    var issue: Issue
    /// Why the last save didn't work.
    var problem: String?
    /// The file as it was when the text on screen was last in step with it. Nil while iCloud is still fetching it.
    private(set) var base: String?
    var title: String
    var text = ""
    private(set) var comments: [IssueBody.Comment] = []
    var activity: [Activity] = []
    /// The comment being written.
    var comment = ""
    /// The comment being changed, and what it now says.
    var editing: (old: IssueBody.Comment, text: String)?
    var isSaving = false
    var isPosting = false
    @ObservationIgnored var timer: Task<Void, Never>?
    @ObservationIgnored private var savedTitle: String

    init(_ issue: Issue, text base: String?) {
        let name = base.flatMap(Self.title) ?? issue.title
        (path, self.issue, title, savedTitle, self.base) = (issue.path, issue, name, name, base)
        text = base.map(IssueText.description) ?? ""
        comments = base.map(IssueText.comments) ?? []
    }

    /// A file Hub can't make sense of is shown but never written.
    var canEdit: Bool { base.map { let f = MarkdownFile($0); return f.problem == nil && f.hasFrontMatter } ?? false }
    private static func trim(_ s: String) -> String { s.trimmingCharacters(in: .newlines) }
    var isDirty: Bool { base.map { Self.trim(text) != IssueText.description($0) } ?? false }
    var needsSaving: Bool { isDirty || base != nil && newTitle != nil }
    /// A comment that was opened for editing and now says something else.
    var hasEdit: Bool { editing.map { Self.trimmed($0.text) != $0.old.text && !Self.trimmed($0.text).isEmpty } ?? false }
    static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    private static func title(_ file: String) -> String? { MarkdownFile(file)["title"].text }
    var newTitle: String? {
        let t = title.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t == savedTitle ? nil : t
    }

    /// Brings the text up to date with the file. Text that's still being typed is kept, and joined with the new version where they don't touch.
    func follow(_ file: String?) {
        guard let file, file != base else { return }
        // A title being typed keeps its old starting point. If Obsidian changed the title too, saving finds that and keeps both.
        if let new = Self.title(file), newTitle == nil || newTitle == new { (title, savedTitle) = (newTitle == nil ? new : title, new) }
        comments = IssueText.comments(file)
        guard let old = base, isDirty else { base = file; text = IssueText.description(file); return }
        // If they do touch, the old starting point stays, so saving keeps both versions.
        guard let joined = IssueText.rebase(Self.trim(text), from: IssueText.description(old), onto: IssueText.description(file)) else { return }
        (base, text) = (file, joined)
    }
    /// `sent` was saved, and the file is now `file`, which may hold someone else's changes too.
    func saved(_ sent: String, _ sentTitle: String?, _ file: String) {
        if let sentTitle { savedTitle = sentTitle }
        comments = IssueText.comments(file)
        let now = IssueText.description(file)
        if now == Self.trim(sent) { base = file; return }
        if let joined = IssueText.rebase(Self.trim(text), from: Self.trim(sent), onto: now) { (base, text) = (file, joined) }
        else { base = IssueText.with(file, description: sent) }
    }
    func reset(to file: String?) {
        guard let file else { return }
        (base, text, comments) = (file, IssueText.description(file), IssueText.comments(file))
        if let new = Self.title(file) { (title, savedTitle) = (new, new) }
    }
    func putTitleBack() { title = savedTitle }
    /// The file is gone and the words are safe somewhere else, so there's nothing left to save.
    func letGo() { base = nil }
    /// What has been typed, as a change to the file it started from.
    func edit() -> Edit? {
        guard let base else { return nil }
        var file = MarkdownFile(base)
        // The text may have been brought up to date while the title kept its old starting point.
        if let t = file["title"].text, t != savedTitle { file.set("title", .string(savedTitle)) }
        let start = file.text, words = text
        var e = IssueText.edit(path, start) { $0.description = words }
        if let t = newTitle { e = e ?? Edit(path: path, base: start); e?.properties["title"] = .some(.string(t)) }
        return e
    }
}

/// A line in the issue's history: a comment or a change.
enum Entry: Identifiable {
    case comment(Int, IssueBody.Comment), change(Int, Activity)
    var id: String { switch self { case .comment(let n, let c): "c\(n)\(c.stamp)"; case .change(let n, _): "a\(n)" } }

    static func timeline(_ doc: IssueDoc) -> [Entry] {
        // Comments are dated to the minute, so within one minute the changes come first.
        let changes = doc.activity.enumerated().map { (at: ($0.element.at.timeIntervalSince1970 / 60).rounded(.down), entry: Entry.change($0.offset, $0.element)) }
        var out = changes, last = -Double.infinity
        for (n, c) in doc.comments.enumerated() {
            // One with an unreadable date stays where the file has it.
            last = max(last, c.date?.timeIntervalSince1970 ?? 0).rounded(.down)
            out.append((at: (c.date?.timeIntervalSince1970).map { ($0 / 60).rounded(.down) } ?? (last / 60).rounded(.down), entry: .comment(n, c)))
        }
        return out.enumerated().sorted { $0.element.at != $1.element.at ? $0.element.at < $1.element.at : $0.offset < $1.offset }.map(\.element.entry)
    }

    static func says(_ a: Activity, _ m: TaskModel) -> String {
        let who = a.by == "me" ? "You" : a.by.prefix(1).uppercased() + a.by.dropFirst()
        func name(_ key: String, _ v: [String]) -> String {
            guard let first = v.first, !first.isEmpty else { return "none" }
            switch key {
            case "priority": return Priority(key: first)?.name ?? first
            case "assignee": return first.lowercased() == "me" ? "you" : first.prefix(1).uppercased() + first.dropFirst()
            case "due": return Day(first)?.date.formatted(.dateTime.day().month(.wide).year()) ?? first
            case "project": return m.projects[linkTarget(first)] ?? linkTarget(first)
            default: return v.map { $0.hasPrefix("[[") ? linkTarget($0) : $0 }.joined(separator: ", ")
            }
        }
        func say(_ c: Activity.Change) -> String {
            let (from, to) = (c.from.filter { !$0.isEmpty }, c.to.filter { !$0.isEmpty })
            switch c.key {
            case "title": return "renamed it to “\(name(c.key, to))”"
            case "labels":
                let added = to.filter { !from.contains($0) }, gone = from.filter { !to.contains($0) }
                return [added.isEmpty ? nil : "added \(added.joined(separator: ", "))", gone.isEmpty ? nil : "removed \(gone.joined(separator: ", "))"].compactMap(\.self).joined(separator: " and ")
            case "assignee": return to.isEmpty ? "removed the assignee" : "assigned it to \(name(c.key, to))"
            case "due": return to.isEmpty ? "removed the due date" : "set the due date to \(name(c.key, to))"
            default:
                let what = c.key.replacingOccurrences(of: "_", with: " ")
                return to.isEmpty ? "removed the \(what)" : from.isEmpty ? "set the \(what) to \(name(c.key, to))" : "changed the \(what) from \(name(c.key, from)) to \(name(c.key, to))"
            }
        }
        switch a.op {
        case "create": return "\(who) created the issue"
        case "restore": return "\(who) brought it back from the archive"
        case "archive": return "\(who) archived it"
        case "conflict": return "It was changed in two places at once, and both versions were kept"
        default:
            let parts = a.changes.filter { $0.key != "milestone" || a.changes.count == 1 }.map(say).filter { !$0.isEmpty } + (a.description ? ["edited the description"] : [])
            return "\(who) \(parts.isEmpty ? "changed the issue" : parts.joined(separator: ", "))"
        }
    }
}
