import Foundation

/// What a filter can ask about.
public enum FilterField: String, Codable, Sendable, CaseIterable {
    case status, kind, priority, assignee, label, project, milestone, cycle, estimate, due, created, updated, completed, relation, title
    public var name: String {
        switch self { case .kind: "Status type"; case .due: "Due date"; case .created: "Created date"; case .updated: "Updated date"; case .completed: "Completed date"; case .relation: "Relations"; default: rawValue.capitalized }
    }
    public var isDate: Bool { [.due, .created, .updated, .completed].contains(self) }
    public var operators: [FilterOperator] {
        switch self { case .label: [.any, .all, .without]; case .title: [.contains, .lacks]; default: isDate ? [.before, .after, .is, .isNot] : [.is, .isNot] }
    }
    /// The one a new filter starts with.
    public var usual: FilterOperator { [.created, .updated, .completed].contains(self) ? .after : operators[0] }
}

public enum FilterOperator: String, Codable, Sendable {
    case `is`, isNot = "is_not", any, all, without = "none", before, after, contains, lacks
    public func name(_ count: Int) -> String {
        switch self {
        case .is: count > 1 ? "is any of" : "is"
        case .isNot: count > 1 ? "is none of" : "is not"
        case .any: count > 1 ? "includes any of" : "includes"
        case .all: "includes all of"
        case .without: "doesn’t include"
        case .before: "before"
        case .after: "after"
        case .contains: "contains"
        case .lacks: "doesn’t contain"
        }
    }
}

/// One test, such as "priority is any of urgent, high". An empty value stands for "none".
public struct FilterCondition: Codable, Equatable, Hashable, Sendable {
    public var field: FilterField, op: FilterOperator, values: [String]
    public init(_ field: FilterField, _ op: FilterOperator? = nil, _ values: [String]) { (self.field, self.op, self.values) = (field, op ?? field.usual, values) }

    /// "+7d" is a week from today, whenever that is. Anything else is a fixed day.
    public static func day(_ value: String, today: Day) -> Day? {
        value.wholeMatch(of: /([+-]?[0-9]{1,5})d/).flatMap { Int($0.1.replacingOccurrences(of: "+", with: "")) }.map(today.adding) ?? Day(value)
    }

    func matches(_ i: Issue, _ c: IssueContext) -> Bool {
        if field.isDate {
            let has = switch field { case .due: i.due; case .created: i.created; case .updated: i.updated; default: i.completed }
            let day = has.flatMap { Day($0) }
            switch op {
            case .before: return values.contains { v in Self.day(v, today: c.today).map { d in day.map { $0 < d } ?? false } ?? false }
            case .after: return values.contains { v in Self.day(v, today: c.today).map { d in day.map { $0 > d } ?? false } ?? false }
            default: return values.contains { $0.isEmpty ? day == nil : day != nil && Self.day($0, today: c.today) == day } == (op != .isNot)
            }
        }
        if field == .title { return values.contains { i.title.localizedStandardContains($0) || i.id.localizedStandardContains($0) } == (op != .lacks) }
        let want = values.map { $0.lowercased() }, has: [String] = switch field {
        case .status: [i.status]
        case .kind: [c.workspace.category(i.status).rawValue]
        case .priority: [i.priority.key]
        case .assignee: [i.assignee ?? ""]
        case .project: [i.project ?? ""]
        case .cycle: [i.cycle ?? ""]
        case .milestone: [i.milestone ?? ""]
        case .estimate: [i.estimate?.short ?? ""]
        case .label: i.labels.isEmpty ? [""] : i.labels
        default: [i.parent == nil ? nil : "sub", c.parents.contains(i.id) ? "parent" : nil, i.blockedBy.isEmpty && !c.named[.blocks]!.contains(i.id) ? nil : "blocked", i.blocks.isEmpty && !c.named[.blockedBy]!.contains(i.id) ? nil : "blocking", i.related.isEmpty && !c.named[.related]!.contains(i.id) ? nil : "related"].compactMap(\.self)
        }
        let lower = has.map { $0.lowercased() }
        return switch op {
        case .all: want.allSatisfy(lower.contains)
        case .isNot, .without, .lacks: !want.contains(where: lower.contains)
        default: want.contains(where: lower.contains)
        }
    }
}

public enum FilterNode: Codable, Equatable, Sendable {
    case one(FilterCondition), group(FilterGroup)
    private enum Keys: String, CodingKey { case of }
    public init(from d: Decoder) throws {
        self = try d.container(keyedBy: Keys.self).contains(.of) ? .group(FilterGroup(from: d)) : .one(FilterCondition(from: d))
    }
    public func encode(to e: Encoder) throws { switch self { case .one(let c): try c.encode(to: e); case .group(let g): try g.encode(to: e) } }
    /// Groups with nothing in them don't count either way.
    var isEmpty: Bool { switch self { case .one(let c): c.values.isEmpty; case .group(let g): g.isEmpty } }
}

/// Filters joined by "and" or "or". A group can hold other groups. A path says where something is: [2, 0] is the first thing in the third.
public struct FilterGroup: Codable, Equatable, Sendable {
    public var all = true, of: [FilterNode] = []
    public init(all: Bool = true, _ of: [FilterNode] = []) { (self.all, self.of) = (all, of) }

    public var isEmpty: Bool { of.allSatisfy(\.isEmpty) }
    public var count: Int { of.reduce(0) { $0 + { switch $0 { case .one: 1; case .group(let g): g.count } }($1) } }

    public func matches(_ i: Issue, _ c: IssueContext) -> Bool {
        let live = of.filter { !$0.isEmpty }
        func test(_ n: FilterNode) -> Bool { switch n { case .one(let f): f.matches(i, c); case .group(let g): g.matches(i, c) } }
        return live.isEmpty || (all ? live.allSatisfy(test) : live.contains(where: test))
    }

    public subscript(path: [Int]) -> FilterNode? {
        guard let n = path.first else { return .group(self) }
        guard of.indices.contains(n) else { return nil }
        if path.count == 1 { return of[n] }
        if case .group(let g) = of[n] { return g[Array(path.dropFirst())] }
        return nil
    }
    /// Changes what's at a path. Nil takes it out, along with any group that leaves empty.
    public mutating func put(_ new: FilterNode?, at path: [Int]) {
        guard let n = path.first else { if case .group(let g)? = new { self = g } else if new == nil { of = [] }; return }
        guard of.indices.contains(n) else { return }
        if path.count == 1 { if let new { of[n] = new } else { of.remove(at: n) }; return }
        guard case .group(var g) = of[n] else { return }
        g.put(new, at: Array(path.dropFirst()))
        if new == nil, g.of.isEmpty { of.remove(at: n) } else { of[n] = .group(g) }
    }
    /// Adds to the group at a path and returns where it went.
    @discardableResult public mutating func add(_ new: FilterNode, to path: [Int] = []) -> [Int] {
        guard case .group(var g)? = self[path] else { return [] }
        g.of.append(new)
        put(.group(g), at: path)
        return path + [g.of.count - 1]
    }
    /// The last filter in reading order.
    public var last: [Int]? {
        guard let end = of.indices.last else { return nil }
        if case .group(let g) = of[end], let inner = g.last { return [end] + inner }
        return [end]
    }
}

/// What grouping and filtering need to know besides the issues.
public struct IssueContext: Sendable {
    public var workspace: Workspace, projects: [String: String], cycles: [String], today: Day
    /// Every label in use, the most used first.
    public private(set) var labels: [String] = []
    /// Issues that have sub-issues.
    public private(set) var parents: Set<String> = []
    public private(set) var titles: [String: String] = [:]
    /// The issues that others name, by how. One side of a relation is enough.
    private(set) var named: [Relation: Set<String>] = [.blocks: [], .blockedBy: [], .related: []]
    public init(_ issues: [Issue], workspace: Workspace, projects: [String: String] = [:], cycles: [String] = [], today: Day = Day()) {
        (self.workspace, self.projects, self.cycles, self.today) = (workspace, projects, cycles, today)
        var count: [String: Int] = [:], name: [String: String] = [:]
        for i in issues {
            if let p = i.parent { parents.insert(p) }
            if !i.blocks.isEmpty { named[.blocks]!.formUnion(i.blocks) }
            if !i.blockedBy.isEmpty { named[.blockedBy]!.formUnion(i.blockedBy) }
            if !i.related.isEmpty { named[.related]!.formUnion(i.related) }
            for l in i.labels { let k = l.lowercased(); count[k, default: 0] += 1; if name[k] == nil { name[k] = l } }
        }
        for i in issues where parents.contains(i.id) { titles[i.id] = i.title }
        labels = count.keys.sorted { count[$0]! != count[$1]! ? count[$0]! > count[$1]! : $0 < $1 }.map { name[$0]! }
    }
}
