import Foundation

/// Something that wants attention. Worked out from the issues and their history; only what was read, cleared or snoozed is kept.
public struct InboxItem: Equatable, Sendable, Identifiable {
    public enum Kind: Equatable, Sendable { case due, changed(Activity), reminder, conflict, problem(String) }
    /// Changes when there's something new to say, so an item that was cleared comes back then.
    public var id: String, kind: Kind, path: String, at: Date
    public var isUnread = true, snoozedTo: Date?
}

public struct InboxState: Codable, Equatable, Sendable {
    public var read: Set<String> = [], cleared: Set<String> = [], snoozed: [String: Date] = [:]
    /// When to be reminded, by issue path.
    public var reminders: [String: Date] = [:]
    public init() {}

    /// Forgets items that no longer exist, so this doesn't grow for ever.
    public mutating func prune(keeping ids: Set<String>, paths: Set<String>) {
        read.formIntersection(ids); cleared.formIntersection(ids)
        snoozed = snoozed.filter { ids.contains($0.key) }
        reminders = reminders.filter { paths.contains($0.key) }
    }
}

public enum Inbox {
    /// What others did to your issues in the last 30 days, the newest for each, plus what's due, reminders and files that need a look. Newest first.
    public static func items(_ issues: [Issue], _ w: Workspace, changes: [String: Activity], conflicts: [Note], problems: [String: String], _ state: InboxState, now: Date = .now) -> [InboxItem] {
        let today = Day(now), day = DateFormatter()
        (day.locale, day.dateFormat) = (Locale(identifier: "en_US_POSIX"), "yyyy-MM-dd")
        var out: [InboxItem] = []
        for i in issues {
            let isOpen = !w.category(i.status).isClosed
            if isOpen, i.assignee?.lowercased() != "claude", let due = i.due.flatMap({ Day($0) }), due <= today { out.append(.init(id: "due:\(i.path):\(due)", kind: .due, path: i.path, at: day.date(from: due.description) ?? now)) }
            if let at = state.reminders[i.path], at <= now { out.append(.init(id: "remind:\(i.path):\(Int(at.timeIntervalSince1970))", kind: .reminder, path: i.path, at: at)) }
            if let a = changes[i.path] { out.append(.init(id: "log:\(i.path):\(Int(a.at.timeIntervalSince1970))", kind: .changed(a), path: i.path, at: a.at)) }
            if let p = problems[i.path] { out.append(.init(id: "fix:\(i.path):\(p)", kind: .problem(p), path: i.path, at: Stamp.date(i.updated) ?? day.date(from: today.description)!)) }
        }
        for n in conflicts { out.append(.init(id: "conflict:\(n.path)", kind: .conflict, path: n.path, at: Date(timeIntervalSince1970: n.modified))) }
        for n in out.indices {
            out[n].isUnread = !state.read.contains(out[n].id)
            if let to = state.snoozed[out[n].id] { if to > now { out[n].snoozedTo = to } else { out[n].at = to } }
        }
        return out.sorted { ($0.at, $1.id) > ($1.at, $0.id) }
    }
}

extension Activity {
    /// The newest change to each file that someone other than the user made, over the last 30 days.
    public static func byOthers(vault: URL, now: Date = .now) -> [String: Activity] {
        let folder = vault.appending(path: "Hub/Activity"), from = now.addingTimeInterval(-30 * 86400), first = String(Day(from).description.prefix(7))
        var out: [String: Activity] = [:]
        for file in ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter({ $0.pathExtension == "jsonl" && $0.lastPathComponent >= first }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let data = try? VaultWriter.read(file.path, name: file.lastPathComponent) else { continue }
            let mine = Data("\"by\":\"me\"".utf8), hub = Data("\"by\":\"hub\"".utf8)
            for line in data.split(separator: 0x0A) where line.range(of: mine) == nil && line.range(of: hub) == nil {
                guard let a = Activity.parse(line), a.activity.by != "me", a.activity.by != "hub", a.activity.at >= from, ["create", "edit"].contains(a.activity.op) else { continue }
                out[a.path] = a.activity
            }
        }
        return out
    }
}
