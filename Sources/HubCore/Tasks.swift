import Foundation

/// One change to an issue. The screen shows it at once with `applied`; the file gets `properties`.
public indirect enum IssueChange: Sendable, Equatable {
    case title(String), status(String), priority(Priority), estimate(Double?), assignee(String?), due(String?), project(String?)
    case addLabel(String), removeLabel(String), milestone(String?), cycle(String?), parent(String?), sort(Double)
    case relate(Relation, String), unrelate(Relation, String)
    /// Swaps the first label for another. Nil takes them all away. It's what moving between label groups does.
    case firstLabel(String?)
    case many([IssueChange])

    public func applied(to old: Issue) -> Issue {
        var i = old
        switch self {
        case .title(let v): i.title = v
        case .status(let v): i.status = v
        case .priority(let v): i.priority = v
        case .estimate(let v): i.estimate = v
        case .assignee(let v): i.assignee = v
        case .due(let v): i.due = v
        case .project(let v): i.project = v; if v != old.project { i.milestone = nil }
        case .addLabel(let v): if !i.has(label: v) { i.labels.append(v) }
        case .removeLabel(let v): i.labels.removeAll { $0.lowercased() == v.lowercased() }
        case .milestone(let v): i.milestone = v
        case .relate(let r, let v): if !i[r].contains(v) { i[r].append(v) }
        case .unrelate(let r, let v): i[r].removeAll { $0 == v }
        case .cycle(let v): i.cycle = v
        case .parent(let v): i.parent = v
        case .sort(let v): i.sort = v
        case .firstLabel(let v): i.labels = v.map { v in [v] + i.labels.dropFirst().filter { $0.lowercased() != v.lowercased() } } ?? []
        case .many(let list): for c in list { i = c.applied(to: i) }
        }
        return i
    }

    func properties(for issue: Issue) -> [String: PropertyValue?] {
        guard applied(to: issue) != issue else { return [:] }
        switch self {
        case .title(let v): return ["title": .string(v)]
        case .status(let v): return ["status": .string(v)]
        case .priority(let v): return ["priority": .string(v.key)]
        case .estimate(let v): return ["estimate": v.map { .plain($0.short) } ?? .empty]
        case .assignee(let v): return ["assignee": v.map { .string($0) } ?? .empty]
        case .due(let v): return ["due": v.map { .plain($0) } ?? .empty]
        // A milestone belongs to its project, so it goes with it.
        case .project(let v): return issue.milestone == nil ? ["project": v.map { .string(link($0)) } ?? .empty] : ["project": v.map { .string(link($0)) } ?? .empty, "milestone": .empty]
        case .addLabel, .removeLabel, .firstLabel: return ["labels": .list(applied(to: issue).labels)]
        case .milestone(let v): return ["milestone": v.map { .string($0) } ?? .empty]
        case .relate(let r, _), .unrelate(let r, _): return [r.rawValue: .list(applied(to: issue)[r].map(link))]
        case .cycle(let v): return ["cycle": v.map { .string(link($0)) } ?? .empty]
        case .parent(let v): return ["parent": v.map { .string(link($0)) } ?? .empty]
        case .sort(let v): return ["sort": .plain(v.short)]
        case .many(let list):
            var out: [String: PropertyValue?] = [:], now = issue
            for c in list { out.merge(c.properties(for: now)) { $1 }; now = c.applied(to: now) }
            return out
        }
    }

    /// Whether the value being replaced is still the one the user was looking at. Labels are added and removed one by one, so they don't mind.
    func stillFits(seen: Issue, now: Issue) -> Bool {
        switch self {
        case .title: seen.title == now.title
        case .status: seen.status == now.status
        case .priority: seen.priority == now.priority
        case .estimate: seen.estimate == now.estimate
        case .assignee: seen.assignee == now.assignee
        case .due: seen.due == now.due
        case .project: seen.project == now.project
        // The place in the list is only ever about the last drag.
        case .addLabel, .removeLabel, .sort, .relate, .unrelate: true
        case .milestone: seen.milestone == now.milestone && seen.project == now.project
        case .firstLabel: seen.labels == now.labels
        case .cycle: seen.cycle == now.cycle
        case .parent: seen.parent == now.parent
        case .many(let list): list.allSatisfy { $0.stillFits(seen: seen, now: now) }
        }
    }
}

public extension Issue {
    func has(label: String) -> Bool { labels.contains { $0.lowercased() == label.lowercased() } }
}

/// Turns changes into edits for `hubd`, and finished edits into their undo.
public enum TaskEdits {
    public struct Prepared: Sendable {
        public var edits: [Edit] = []
        /// Issues left alone, with the reason.
        public var refused: [(id: String, reason: String)] = []
    }

    /// `seen` is each issue as it was on screen when the user made the change.
    public static func prepare(_ change: IssueChange, seen: [Issue], index: HubIndex) throws -> Prepared { try prepare(seen.map { ($0, change) }, index: index) }
    /// The same, with a change of its own for each issue.
    public static func prepare(_ changes: [(seen: Issue, change: IssueChange)], index: HubIndex) throws -> Prepared {
        var out = Prepared()
        let workspace = try index.workspace()
        for (issue, change) in changes {
            guard let text = try index.text(issue.path) else { out.refused.append((issue.id, "\(issue.id) isn’t there any more")); continue }
            let file = MarkdownFile(text), now = Issue.read(file, path: issue.path, workspace: workspace).0
            guard change.stillFits(seen: issue, now: now) else { out.refused.append((issue.id, "\(issue.id) was just changed somewhere else, so it was left alone")); continue }
            let properties = change.properties(for: now)
            if let key = properties.keys.first(where: { file[$0] == .unsupported }) { out.refused.append((issue.id, "\(issue.id): “\(key)” is written in a way Lantern can’t read. Fix it in Obsidian first")); continue }
            if !properties.isEmpty { out.edits.append(Edit(path: issue.path, base: text, properties: properties)) }
        }
        return out
    }

    /// Edits that put back what these ones changed, and nothing else. Undoing an undo is a redo.
    public static func undoing(_ results: [EditResult]) -> [Edit] {
        results.compactMap { result in
            guard case .saved(let path, let before, let after) = result, before != after else { return nil }
            let (old, new) = (MarkdownFile(before), MarkdownFile(after))
            var properties: [String: PropertyValue?] = [:]
            for key in Set(old.keys + new.keys) where old.raw(key) != new.raw(key) {
                properties.updateValue(old.raw(key) == nil ? nil : old[key], forKey: key)
            }
            // Even if it's the same, or `hubd` would stamp a new one on what is meant to be the old file.
            if old.raw("updated") != nil { properties.updateValue(old["updated"], forKey: "updated") }
            return Edit(path: path, base: after, properties: properties, body: old.body == new.body ? nil : old.body)
        }
    }
}

public enum TaskTab: String, CaseIterable, Sendable, Codable {
    case all, active, backlog
    public var title: String { rawValue.capitalized }
    func shows(_ c: Status.Category) -> Bool {
        switch self {
        case .all: true
        case .active: c == .unstarted || c == .started
        case .backlog: c == .backlog
        }
    }
}

public struct TaskSection: Sendable, Equatable, Identifiable {
    public var status: Status
    public var issues: [Issue]
    public var id: String { status.name }

    /// Groups by status, nearest to done first, then the closed ones. Within a group: priority, then the manual order.
    public static func byStatus(_ issues: [Issue], tab: TaskTab, workspace: Workspace) -> [TaskSection] {
        let c = IssueContext(issues, workspace: workspace)
        return Arrange.sections(Arrange.filtered(issues, ViewSettings(), tab: tab, c), Display(), tab: tab, c).compactMap { s in
            guard case .status(let status) = s.group.icon else { return nil }
            return TaskSection(status: status, issues: s.issues)
        }
    }
}

/// Matches keys to commands, including two-key ones such as G then I.
public struct KeyMap<Command: Sendable>: Sendable {
    private let commands: [String: Command], firsts: Set<String>
    private var first: (key: String, at: Double)?
    public init(_ list: [(keys: String, command: Command)]) {
        commands = Dictionary(list.map { ($0.keys, $0.command) }) { a, _ in a }
        firsts = Set(list.compactMap { $0.keys.split(separator: " ").count == 2 ? String($0.keys.split(separator: " ")[0]) : nil })
    }

    /// After the first key of a pair, the next one belongs to it.
    public func isWaiting(at time: Double) -> Bool { first.map { time - $0.at < 1.5 } ?? false }
    public enum Result { case run(Command), wait, none }

    /// `typing` is true while a text box has the keyboard. Then only keys held with Command count.
    public mutating func press(_ key: String, at time: Double, typing: Bool) -> Result {
        let before = first
        first = nil
        if typing, !key.contains("cmd+") { return .none }
        // A wrong second key does nothing, so a slip after G can't change an issue.
        if !typing, let before, time - before.at < 1.5 { return commands[before.key + " " + key].map(Result.run) ?? .none }
        if firsts.contains(key) { first = (key, time); return .wait }
        return commands[key].map(Result.run) ?? .none
    }
}
