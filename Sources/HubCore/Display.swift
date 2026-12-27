import Foundation

public enum Grouping: String, Codable, Sendable, CaseIterable {
    case status, assignee, project, priority, cycle, label, parent, none
    public var name: String { self == .none ? "No grouping" : self == .parent ? "Parent issue" : rawValue.capitalized }
}

public enum Ordering: String, Codable, Sendable, CaseIterable {
    case status, manual, priority, created, updated, due
    public var name: String { self == .due ? "Due date" : rawValue.capitalized }
}

/// What a row or card can show besides its title.
public enum Property: String, Codable, Sendable, CaseIterable {
    case priority, id, status, labels, project, cycle, due, estimate, assignee, created, updated
    public var name: String { self == .id ? "ID" : self == .due ? "Due date" : rawValue.capitalized }
    public static let usual: [Property] = [.priority, .id, .status, .labels, .project, .due, .estimate, .assignee]
}

public struct Display: Codable, Equatable, Sendable {
    public var isBoard = false, group = Grouping.status, sub = Grouping.none, order = Ordering.priority, isReversed = false
    public var shown = Property.usual
    /// Nil shows empty groups on a board and hides them in a list.
    public var empty: Bool?
    public var subIssues = true
    /// Board columns that are put away, by group id.
    public var hidden: [String] = []
    public init() {}
    public var showsEmpty: Bool { empty ?? isBoard }
    public func shows(_ p: Property) -> Bool { shown.contains(p) }
    public mutating func toggle(_ p: Property) { shown = Property.allCases.filter { shown.contains($0) != ($0 == p) } }
}

/// A filter and a display: everything a saved view keeps.
public struct ViewSettings: Codable, Equatable, Sendable {
    public var filter = FilterGroup(), display = Display()
    public init(filter: FilterGroup = .init(), display: Display = .init()) { (self.filter, self.display) = (filter, display) }
}

/// One heading in a list, one column on a board or one lane across it.
public struct IssueGroup: Hashable, Sendable, Identifiable {
    public enum Icon: Hashable, Sendable { case status(Status), priority(Priority), person(String?), label(String), symbol(String) }
    public var by: Grouping, value: String?, name: String, icon: Icon
    public var id: String { by.rawValue + ":" + (value ?? "") }

    /// What an issue has to change to belong here.
    public func change(for i: Issue) -> IssueChange? {
        switch by {
        case .status: value.map(IssueChange.status)
        case .priority: .priority(value.flatMap(Priority.init(key:)) ?? .none)
        case .assignee: .assignee(value)
        case .project: .project(value)
        case .cycle: .cycle(value)
        case .parent: value == i.id ? nil : .parent(value)
        case .label: .firstLabel(value)
        case .none: nil
        }
    }
}

public struct IssueSection: Equatable, Sendable, Identifiable {
    public var group: IssueGroup, issues: [Issue], subs: [IssueSection] = []
    public var id: String { group.id }
}

/// A column for each group and, if there are any, lanes across them.
public struct Board: Equatable, Sendable {
    public var columns: [IssueGroup] = [], hidden: [IssueSection] = [], lanes: [IssueGroup?] = []
    /// By column, then lane.
    public var cells: [[[Issue]]] = []
    public init() {}
    public func count(_ column: Int) -> Int { cells[column].reduce(0) { $0 + $1.count } }
    public func find(_ path: String) -> (column: Int, lane: Int, at: Int)? {
        for c in cells.indices { for l in cells[c].indices { if let n = cells[c][l].firstIndex(where: { $0.path == path }) { return (c, l, n) } } }
        return nil
    }
}

public enum Arrange {
    /// The issues a view shows, before they're grouped.
    public static func filtered(_ issues: [Issue], _ s: ViewSettings, tab: TaskTab, _ c: IssueContext) -> [Issue] {
        issues.filter { i in tab.shows(c.workspace.category(i.status)) && (s.display.subIssues || i.parent == nil) && s.filter.matches(i, c) }
    }

    public static func sections(_ issues: [Issue], _ d: Display, tab: TaskTab, _ c: IssueContext) -> [IssueSection] {
        groups(issues, d.group, d, tab, c, empty: d.showsEmpty).map { s in
            var s = s
            if d.sub != .none, d.sub != d.group { s.subs = groups(s.issues, d.sub, d, tab, c, empty: false); s.issues = s.subs.flatMap(\.issues) }
            return s
        }
    }

    public static func board(_ issues: [Issue], _ d: Display, tab: TaskTab, _ c: IssueContext) -> Board {
        var out = Board()
        let columns = groups(issues, d.group, d, tab, c, empty: d.showsEmpty), lanes = d.sub == .none || d.sub == d.group ? [] : groups(issues, d.sub, d, tab, c, empty: false)
        out.hidden = columns.filter { d.hidden.contains($0.id) }
        let seen = columns.filter { !d.hidden.contains($0.id) }
        out.columns = seen.map(\.group)
        out.lanes = lanes.isEmpty ? [nil] : lanes.map(\.group)
        var lane: [String: Int] = [:]
        for (n, l) in lanes.enumerated() { for i in l.issues { lane[i.path] = n } }
        out.cells = seen.map { s in
            var cells = [[Issue]](repeating: [], count: out.lanes.count)
            for i in s.issues { cells[lane[i.path] ?? 0].append(i) }
            return cells
        }
        return out
    }

    /// An issue with several labels goes under its first, so it's never on screen twice.
    public static func value(_ i: Issue, _ by: Grouping, _ c: IssueContext) -> String? {
        switch by {
        case .status: c.workspace.status(i.status)?.name ?? i.status
        case .priority: i.priority.key
        case .assignee: i.assignee?.lowercased()
        case .project: i.project
        case .cycle: i.cycle
        case .label: i.labels.first.map { l in c.labels.first { $0.lowercased() == l.lowercased() } ?? l }
        case .parent: i.parent
        case .none: nil
        }
    }

    public static func group(_ by: Grouping, _ value: String?, _ c: IssueContext) -> IssueGroup {
        let icon: IssueGroup.Icon, name: String
        switch by {
        case .status: let s = c.workspace.status(value ?? "") ?? Status(name: value ?? "", category: .backlog); (icon, name) = (.status(s), s.name)
        case .priority: let p = value.flatMap(Priority.init(key:)) ?? .none; (icon, name) = (.priority(p), p.name)
        case .assignee: (icon, name) = (.person(value), value.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? "No assignee")
        case .project: (icon, name) = (.symbol("square.on.square"), value.map { c.projects[$0] ?? $0 } ?? "No project")
        case .cycle: (icon, name) = (.symbol("arrow.triangle.2.circlepath"), value ?? "No cycle")
        case .label: (icon, name) = (value.map(IssueGroup.Icon.label) ?? .symbol("tag"), value ?? "No label")
        case .parent: (icon, name) = (.symbol("list.bullet.indent"), value.map { id in c.titles[id].map { "\(id)  \($0)" } ?? id } ?? "No parent issue")
        case .none: (icon, name) = (.symbol("square.stack"), "Issues")
        }
        return IssueGroup(by: by, value: value, name: name, icon: icon)
    }

    static func groups(_ issues: [Issue], _ by: Grouping, _ d: Display, _ tab: TaskTab, _ c: IssueContext, empty: Bool) -> [IssueSection] {
        var found: [String?: [Issue]] = [:]
        for i in issues { found[value(i, by, c), default: []].append(i) }
        var keys: [String?]
        func byName(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }
        let extra = found.keys.compactMap(\.self)
        switch by {
        case .status:
            let known = d.isBoard ? c.workspace.statuses : nearestFirst(c.workspace)
            // A status that isn't in the settings still has to show somewhere.
            keys = known.filter { tab.shows($0.category) }.map(\.name) + extra.filter { c.workspace.status($0) == nil }.sorted()
        case .priority: keys = Priority.allCases.sorted().map(\.key)
        case .assignee: keys = ["me", "claude"] + extra.filter { !["me", "claude"].contains($0) }.sorted() + [nil]
        case .project: keys = Set(c.projects.keys).union(extra).sorted { byName(c.projects[$0] ?? $0, c.projects[$1] ?? $1) } + [nil]
        case .cycle: keys = Set(c.cycles).union(extra).sorted(by: >) + [nil]
        case .label: keys = Set(c.labels).union(extra).sorted(by: byName) + [nil]
        case .parent: keys = extra.sorted(by: byName) + [nil]
        case .none: keys = [nil]
        }
        if !empty || by == .parent { keys.removeAll { found[$0] == nil } }
        return keys.map { k in
            // The most recently closed come first, since that's what you look for there.
            let recent = by == .status && d.order != .manual && c.workspace.category(k ?? "").isClosed
            return IssueSection(group: group(by, k, c), issues: sorted(found[k] ?? [], d, c, recent: recent))
        }
    }

    /// Nearest to done first, then the closed ones.
    static func nearestFirst(_ w: Workspace) -> [Status] {
        let rank: [Status.Category: Int] = [.started: 0, .unstarted: 1, .backlog: 2, .completed: 3, .canceled: 4]
        return w.statuses.enumerated().sorted { a, b in
            let (x, y) = (rank[a.element.category]!, rank[b.element.category]!)
            // Among open statuses the later one is nearer to done.
            return x != y ? x < y : x < 3 ? a.offset > b.offset : a.offset < b.offset
        }.map(\.element)
    }

    /// Ties go by the manual order, then the newest. Issues without the value come last, whichever way round it is.
    static func sorted(_ issues: [Issue], _ d: Display, _ c: IssueContext, recent: Bool = false) -> [Issue] {
        func tie(_ a: Issue, _ b: Issue) -> Bool { a.sort != b.sort ? a.sort < b.sort : a.number > b.number }
        func by<V: Comparable>(_ key: (Issue) -> V?, newest: Bool = false) -> [Issue] {
            let down = newest != d.isReversed
            return issues.map { ($0, key($0)) }.sorted { a, b in
                switch (a.1, b.1) {
                case (let x?, let y?) where x != y: down ? x > y : x < y
                case (nil, _?): false
                case (_?, nil): true
                default: tie(a.0, b.0)
                }
            }.map(\.0)
        }
        if recent { return by({ $0.completed ?? $0.updated }, newest: true) }
        switch d.order {
        case .manual: return issues.sorted(by: tie)
        case .priority: return by { $0.priority.order }
        case .created: return by({ $0.created }, newest: true)
        case .updated: return by({ $0.updated }, newest: true)
        case .due: return by { $0.due }
        case .status:
            let rank = Dictionary(nearestFirst(c.workspace).enumerated().map { ($1.name, $0) }) { a, _ in a }
            return by { rank[$0.status] }
        }
    }

    /// New places in the manual order for issues dropped at `at` in a list that doesn't hold them. If there's no room between the neighbours, the whole list is numbered again.
    public static func places(_ moving: [Issue], in list: [Issue], at: Int) -> [(issue: Issue, sort: Double)] {
        guard !moving.isEmpty else { return [] }
        let at = min(max(at, 0), list.count), above = at > 0 ? list[at - 1].sort : nil, below = at < list.count ? list[at].sort : nil
        let step: Double, start: Double
        switch (above, below) {
        case (nil, nil): return moving.enumerated().map { ($1, moving[0].sort + Double($0) * 1024) }.filter { $0.0.sort != $0.1 }
        case (let a?, nil): (start, step) = (a, 1024)
        case (nil, let b?): (start, step) = (b - 1024 * Double(moving.count + 1), 1024)
        case (let a?, let b?): (start, step) = (a, (b - a) / Double(moving.count + 1))
        }
        if step > max(1, abs(start)) * 1e-9 { return moving.enumerated().map { ($1, start + step * Double($0 + 1)) } }
        let whole = list[..<at] + moving + list[at...], first = list[0].sort
        return whole.enumerated().map { ($1, first + Double($0) * 1024) }.filter { $0.0.sort != $0.1 }
    }
}

extension Arrange {
    /// Whether an issue is under another, however far down. Making it the parent would then go round in a circle.
    public static func isUnder(_ id: String, _ top: String, in issues: [Issue]) -> Bool {
        let parents = Dictionary(issues.map { ($0.id, $0.parent) }, uniquingKeysWith: { a, _ in a })
        var at: String? = id, seen: Set<String> = []
        while let now = at, seen.insert(now).inserted { if now == top { return true }; at = parents[now] ?? nil }
        return false
    }
}

/// A view kept in `Hub/Views/`. Each setting is its own property, so it can be read and merged in Obsidian.
public struct SavedView: Equatable, Sendable, Identifiable {
    public var path: String, name: String, settings = ViewSettings(), problem: String?
    /// The settings that are there but can't be read. Hub never writes over these.
    public var unreadable: [String] = []
    /// True if nothing in the file could be read, as when it's still downloading.
    public var isUnread = false
    public var id: String { path }

    /// A file that's there but can't be read.
    public init(unread path: String, _ problem: String) {
        (self.path, self.problem, isUnread) = (path, problem, true)
        name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    public init(_ file: MarkdownFile, path: String) {
        self.path = path
        name = file["title"].text ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        var bad: [String] = file.problem.map { [$0] } ?? []
        func one<T: RawRepresentable>(_ key: String, _ usual: T) -> T where T.RawValue == String {
            guard let s = file[key].text else { if file[key] == .unsupported { bad.append(key) }; return usual }
            guard let v = T(rawValue: s.lowercased()) else { bad.append(key); return usual }
            return v
        }
        func flag(_ key: String) -> Bool? {
            guard let s = file[key].text?.lowercased() else { return nil }
            if s != "true", s != "false", s != "auto" { bad.append(key) }
            return s == "true" ? true : s == "false" ? false : nil
        }
        var d = Display()
        if let s = file["layout"].text { if ["list", "board"].contains(s.lowercased()) { d.isBoard = s.lowercased() == "board" } else { bad.append("layout") } }
        d.group = one("group", d.group); d.sub = one("sub_group", d.sub); d.order = one("order", d.order)
        d.isReversed = flag("reversed") ?? false; d.empty = flag("empty_groups"); d.subIssues = flag("sub_issues") ?? true
        if file["show"] != .unsupported, file.keys.contains("show") {
            let words = file["show"].items
            d.shown = Property.allCases.filter { p in words.contains { $0.lowercased() == p.rawValue } }
            if words.contains(where: { Property(rawValue: $0.lowercased()) == nil }) { bad.append("show") }
        }
        d.hidden = file["hidden"].items
        settings.display = d
        if let s = file["filter"].text, !s.isEmpty {
            if let f = try? JSONDecoder().decode(FilterGroup.self, from: Data(s.utf8)) { settings.filter = f } else { bad.append("filter") }
        } else if file["filter"] == .unsupported { bad.append("filter") }
        unreadable = bad
        if !bad.isEmpty { problem = file.problem ?? "Lantern can’t read “\(bad.joined(separator: "”, “"))” in this view" }
    }

    public static func properties(_ s: ViewSettings) -> [(String, PropertyValue)] {
        let d = s.display, json = JSONEncoder()
        json.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let filter = s.filter.of.isEmpty ? "" : String(decoding: (try? json.encode(s.filter)) ?? Data(), as: UTF8.self)
        return [("layout", .plain(d.isBoard ? "board" : "list")), ("group", .plain(d.group.rawValue)), ("sub_group", .plain(d.sub.rawValue)), ("order", .plain(d.order.rawValue)), ("reversed", .plain("\(d.isReversed)")),
                ("empty_groups", .plain(d.empty.map { "\($0)" } ?? "auto")), ("sub_issues", .plain("\(d.subIssues)")), ("show", .list(d.shown.map(\.rawValue))), ("hidden", .list(d.hidden)), ("filter", filter.isEmpty ? .empty : .string(filter))]
    }

    /// Where a new view goes and what it holds. `taken` are the paths in use.
    public static func file(name: String, _ s: ViewSettings, taken: Set<String>) -> (path: String, text: String) {
        var f = MarkdownFile(body: "\n")
        f.set("type", .string("view"))
        f.set("title", .string(name))
        for (k, v) in properties(s) { f.set(k, v) }
        return (Template.free("Hub/Views/", name, "view", taken), f.text)
    }
    private static func table(_ s: ViewSettings) -> [String: PropertyValue] { Dictionary(uniqueKeysWithValues: properties(s)) }

    /// Brings settings that were changed here up to date with a file that has changed. A setting changed in both places keeps its old starting point, so `save` can tell.
    public static func rebase(_ mine: ViewSettings, from base: ViewSettings, onto now: ViewSettings) -> (settings: ViewSettings, base: ViewSettings) {
        let m = table(mine), b = table(base), n = table(now)
        if m == b || m == n { return (now, now) }
        func read(_ pick: (String) -> PropertyValue?) -> ViewSettings {
            var f = MarkdownFile(body: "\n")
            for (k, _) in properties(now) { if let v = pick(k) { f.set(k, v) } }
            return SavedView(f, path: "").settings
        }
        return (read { m[$0] == b[$0] ? n[$0] : m[$0] }, read { m[$0] == b[$0] || m[$0] == n[$0] || n[$0] == b[$0] ? n[$0] : b[$0] })
    }

    /// What was changed here since `base`, to write to the file. Refuses if any of it was changed in the file too, or can't be read there.
    public static func save(_ path: String, _ text: String, _ mine: ViewSettings, from base: ViewSettings) throws -> Edit? {
        let old = SavedView(MarkdownFile(text), path: path), m = table(mine), b = table(base), n = table(old.settings)
        var e = Edit(path: path, base: text)
        for (k, v) in properties(mine) where m[k] != b[k] && (m[k] != n[k] || old.unreadable.contains(k)) {
            if old.unreadable.contains(k) { throw HubError("Lantern can’t read “\(k)” in this view’s file, so it won’t write over it. Fix it in Obsidian, or use Save as new.") }
            if n[k] != b[k] { throw HubError("“\(k)” was changed in Obsidian too. Save as new keeps yours, and Reset goes to Obsidian’s.") }
            e.properties[k] = .some(v)
        }
        return e.properties.isEmpty ? nil : e
    }

    /// Only what differs, so a change made in Obsidian to anything else stays.
    public static func edit(_ path: String, _ text: String, _ new: ViewSettings, name: String? = nil) -> Edit? {
        let file = MarkdownFile(text), old = SavedView(file, path: path)
        var e = Edit(path: path, base: text)
        let was = Dictionary(uniqueKeysWithValues: properties(old.settings))
        for (k, v) in properties(new) where was[k] != v { e.properties[k] = .some(v) }
        if let name, name != old.name { e.properties["title"] = .some(.string(name)) }
        return e.properties.isEmpty ? nil : e
    }
}
