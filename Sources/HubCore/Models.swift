import Foundation

public enum Priority: Int, Codable, Sendable, CaseIterable, Comparable {
    case none = 0, urgent, high, medium, low

    public var key: String { ["none", "urgent", "high", "medium", "low"][rawValue] }
    public var name: String { ["No priority", "Urgent", "High", "Medium", "Low"][rawValue] }
    /// Urgent first, no priority last.
    public var order: Int { self == .none ? 5 : rawValue }
    public static func < (a: Self, b: Self) -> Bool { a.order < b.order }

    public init?(key: String) {
        let k = key.lowercased()
        guard let match = Self.allCases.first(where: { $0.key == k || $0.name.lowercased() == k }) else { return nil }
        self = match
    }
}

public struct Status: Codable, Hashable, Sendable, Identifiable {
    public enum Category: String, Codable, Sendable, CaseIterable {
        case backlog, unstarted, started, completed, canceled
        public var isClosed: Bool { self == .completed || self == .canceled }
    }
    public var name: String
    public var category: Category
    public var id: String { name }
    public init(name: String, category: Category) {
        self.name = name
        self.category = category
    }
}

/// Settings that belong with the content. Kept in `Hub/Settings.md` once something is changed.
public struct Workspace: Codable, Equatable, Sendable {
    public static let path = "Hub/Settings.md"
    public var statuses: [Status] = [
        .init(name: "Backlog", category: .backlog), .init(name: "Todo", category: .unstarted),
        .init(name: "In Progress", category: .started), .init(name: "In Review", category: .started),
        .init(name: "Done", category: .completed), .init(name: "Canceled", category: .canceled),
        .init(name: "Duplicate", category: .canceled),
    ]
    public var cycleStart = "2026-12-28"
    public var cycleWeeks = 2
    public var closeParentWithLastChild = false
    public var closeChildrenWithParent = false
    /// Off until someone turns them on, since they make files by themselves.
    public var cyclesOn = false
    /// Paths of notes in the sidebar, in order.
    public var favourites: [String] = []

    public init() {}
    public init(_ file: MarkdownFile) {
        let read = file["statuses"].items.compactMap { item -> Status? in
            guard let cut = item.lastIndex(of: "|"), let category = Status.Category(rawValue: item[item.index(after: cut)...].trimmingCharacters(in: .whitespaces)) else { return nil }
            return Status(name: item[..<cut].trimmingCharacters(in: .whitespaces), category: category)
        }
        if !read.isEmpty { statuses = read }
        if let s = file["cycle_start"].text, Day(s) != nil { cycleStart = s }
        if let s = file["cycle_weeks"].text, let n = Int(s), (1...8).contains(n) { cycleWeeks = n }
        closeParentWithLastChild = file["close_parent_with_last_child"].text == "true"
        closeChildrenWithParent = file["close_children_with_parent"].text == "true"
        cyclesOn = file["cycles"].text == "true"
        favourites = file["favourites"].items.map { linkTarget($0) + ".md" }
    }

    static func favourites(_ paths: [String]) -> PropertyValue { .list(paths.map { link(($0 as NSString).deletingPathExtension) }) }

    /// All but the favourites, which are saved by themselves.
    public var properties: [String: PropertyValue?] {
        ["statuses": .list(statuses.map { "\($0.name) | \($0.category.rawValue)" }),
         "cycles": .plain("\(cyclesOn)"), "cycle_start": .plain(cycleStart), "cycle_weeks": .plain("\(cycleWeeks)"),
         "close_parent_with_last_child": .plain("\(closeParentWithLastChild)"),
         "close_children_with_parent": .plain("\(closeChildrenWithParent)")]
    }

    public func status(_ name: String) -> Status? { statuses.first { $0.name.lowercased() == name.lowercased() } }
    public func category(_ name: String) -> Status.Category { status(name)?.category ?? .backlog }
    public func first(_ category: Status.Category) -> Status? { statuses.first { $0.category == category } }
}

/// A calendar day with no time or time zone.
public struct Day: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let description: String
    private static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .gmt
        return c
    }()
    public init?(_ s: String) {
        guard let m = s.prefix(10).wholeMatch(of: /([0-9]{4})-([0-9]{2})-([0-9]{2})/), s.count == 10 || "T ".contains(s.dropFirst(10).first!),
              DateComponents(calendar: Self.calendar, year: Int(m.1), month: Int(m.2), day: Int(m.3)).isValidDate else { return nil }
        description = String(m.0)
    }
    public init(_ date: Date = .now) { description = Stamp.day(date) }
    private init(utc date: Date) {
        let p = Self.calendar.dateComponents([.year, .month, .day], from: date)
        description = String(format: "%04d-%02d-%02d", p.year!, p.month!, p.day!)
    }
    private var utc: Date {
        let p = description.split(separator: "-").map { Int($0)! }
        return Self.calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))!
    }
    /// Noon local time, for showing with a date formatter.
    public var date: Date {
        let p = description.split(separator: "-").map { Int($0)! }
        return Calendar(identifier: .gregorian).date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12))!
    }
    public func adding(_ days: Int) -> Day { Day(utc: Self.calendar.date(byAdding: .day, value: days, to: utc)!) }
    public func days(to other: Day) -> Int { Self.calendar.dateComponents([.day], from: utc, to: other.utc).day! }
    /// 1 is Sunday.
    public var weekday: Int { Self.calendar.component(.weekday, from: utc) }
    public static func < (a: Day, b: Day) -> Bool { a.description < b.description }
}

/// Pulls the target out of `[[folder/name#heading|label]]`.
public func linkTarget(_ s: String) -> String {
    var t = s.trimmingCharacters(in: .whitespaces)
    if t.hasPrefix("[["), t.hasSuffix("]]") { t = String(t.dropFirst(2).dropLast(2)) }
    t = String(t.prefix { $0 != "|" && $0 != "#" })
    if t.hasSuffix(".md") { t.removeLast(3) }
    return t.trimmingCharacters(in: .whitespaces)
}
public func link(_ target: String) -> String { "[[\(target)]]" }

public struct Issue: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var path: String
    public var title = ""
    public var status = "Backlog"
    public var priority = Priority.none
    public var estimate: Double?
    public var labels: [String] = []
    public var project: String?
    public var milestone: String?
    public var cycle: String?
    public var parent: String?
    public var blocks: [String] = []
    public var blockedBy: [String] = []
    public var related: [String] = []
    public var assignee: String?
    public var due: String?
    public var sort: Double = 0
    public var created = ""
    public var updated = ""
    public var completed: String?

    public init(id: String, path: String) {
        self.id = id
        self.path = path
    }

    public var number: Int { Int(id.dropFirst(4)) ?? 0 }

    /// Reads an issue, listing anything wrong with it.
    public static func read(_ file: MarkdownFile, path: String, workspace: Workspace) -> (Issue, [String]) {
        var problems: [String] = []
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        if let p = file.problem { problems.append(p) }
        if !file.hasFrontMatter, file.problem == nil { problems.append("It has no properties") }
        let id = file["id"].text ?? ""
        if id.wholeMatch(of: /HUB-[1-9][0-9]{0,8}/) == nil { problems.append(id.isEmpty ? "The id is missing" : "“\(id)” isn’t a valid id") }
        else if id != name { problems.append("The id \(id) doesn’t match the file name") }
        var issue = Issue(id: id.isEmpty ? name : id, path: path)
        for key in ["title", "status", "priority", "labels", "project", "cycle", "parent", "blocks", "blocked_by", "related", "due"]
        where file[key] == .unsupported { problems.append("“\(key)” is written in a way Lantern can’t read") }
        issue.title = file["title"].text ?? ""
        if issue.title.isEmpty { problems.append("The title is missing"); issue.title = name }
        if let s = file["status"].text {
            issue.status = workspace.status(s)?.name ?? s
            if workspace.status(s) == nil { problems.append("“\(s)” isn’t one of your statuses") }
        } else { problems.append("The status is missing") }
        if let p = file["priority"].text {
            if let priority = Priority(key: p) { issue.priority = priority } else { problems.append("“\(p)” isn’t a priority") }
        }
        if let e = file["estimate"].text {
            if let n = Double(e), n.isFinite { issue.estimate = n } else { problems.append("The estimate “\(e)” isn’t a number") }
        }
        if let d = file["due"].text {
            if let day = Day(d) { issue.due = day.description } else { problems.append("The due date “\(d)” isn’t a date") }
        }
        var seen = Set<String>()
        issue.labels = file["labels"].items.filter { seen.insert($0.lowercased()).inserted }
        func one(_ key: String) -> String? { file[key].items.first.map(linkTarget).flatMap { $0.isEmpty ? nil : $0 } }
        func many(_ key: String) -> [String] { file[key].items.map(linkTarget).filter { !$0.isEmpty } }
        issue.project = one("project")
        issue.milestone = file["milestone"].text
        issue.cycle = one("cycle")
        issue.parent = one("parent")
        issue.blocks = many("blocks")
        issue.blockedBy = many("blocked_by")
        issue.related = many("related")
        issue.assignee = file["assignee"].text
        issue.sort = file["sort"].text.flatMap(Double.init) ?? 0
        issue.created = file["created"].text ?? ""
        issue.updated = file["updated"].text ?? issue.created
        issue.completed = file["completed"].text
        return (issue, problems)
    }
}

/// What to put in a new issue. Anything left out gets a default.
public struct NewIssue: Codable, Sendable, Equatable {
    public var title: String
    public var body = ""
    public var status: String?
    public var priority = Priority.none
    public var estimate: Double?
    public var labels: [String] = []
    public var project: String?
    public var milestone: String?
    public var cycle: String?
    public var parent: String?
    public var assignee: String?
    public var due: String?
    public init(title: String) { self.title = title }
}

extension Double {
    /// 3 rather than 3.0
    public var short: String { self == rounded() && abs(self) < 1e15 ? String(Int64(self)) : String(self) }
}
