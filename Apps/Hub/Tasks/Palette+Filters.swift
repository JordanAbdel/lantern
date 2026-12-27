import HubCore
import SwiftUI

extension Palette {
    /// What to filter by. The filter goes in the group at `path`, or in a new group inside it.
    static func filterFields(_ m: TaskModel, at path: [Int] = [], inGroup: Bool = false) -> Palette {
        Palette(inGroup ? "New group of filters" : "Filter", "Filter by…") { q in
            var out = FilterField.allCases.filter { fits(q, $0.name) }.map { f in
                Item(id: f.rawValue, title: f.name, icon: .symbol(f.symbol)) { m.palette = .filterValues(m, f, addingTo: path, inGroup: inGroup) }
            }
            if !inGroup, fits(q, "Group of filters and or") {
                out.append(Item(id: "\u{0}group", title: "Group of filters", detail: "For “this, and either of those”", icon: .symbol("parentheses")) { m.palette = .filterFields(m, at: path, inGroup: true) })
            }
            return out
        }.forFilters()
    }

    /// The values for a new filter, or for the one already at `path`.
    static func filterValues(_ m: TaskModel, _ field: FilterField, addingTo path: [Int], inGroup: Bool = false, isNew: Bool = true) -> Palette {
        var at = isNew ? nil : path, touched = false, lastOp: FilterOperator?
        // Where the filter goes if it was emptied and is wanted again.
        let home = isNew ? path : Array(path.dropLast())
        func now() -> FilterCondition? { if let at, case .one(let c)? = m.settings.filter[at] { c } else { nil } }
        /// Writes the values, making or dropping the filter as needed.
        func put(_ values: [String], op: FilterOperator? = nil) {
            m.set { s in
                if values.isEmpty { if let a = at { lastOp = now()?.op; s.filter.put(nil, at: a); at = nil }; return }
                if let a = at, case .one(var c)? = s.filter[a] { c.values = values; if let op { c.op = op }; s.filter.put(.one(c), at: a); return }
                let one = FilterNode.one(FilterCondition(field, op ?? lastOp, values))
                if inGroup {
                    guard case .group(let g)? = s.filter[path] else { return }
                    // The other kind from the group it's in, or it would change nothing.
                    at = s.filter.add(.group(FilterGroup(all: !g.all, [one])), to: path) + [0]
                } else {
                    // Its group goes when it's emptied, and then the filter goes with the rest.
                    let put = s.filter.add(one, to: home)
                    at = put.isEmpty ? s.filter.add(one) : put
                }
            }
        }
        func item(_ v: String, _ title: String? = nil, op: FilterOperator? = nil, several: Bool = true) -> Item {
            let c = now(), on = c?.values.contains(v) == true
            return Item(id: v.isEmpty ? "\u{0}none" : v, title: title ?? field.name(of: v, m), icon: field.icon(of: v, m), check: on ? .on : .off, run: {
                if touched || isNew && at != nil { if !on { put((c?.values ?? []) + [v], op: op) } } else if !on || (c?.values.count ?? 0) > 1 { put([v], op: op) }
            }, toggle: several ? { touched = true; put(on ? c!.values.filter { $0 != v } : (c?.values ?? []) + [v], op: op) } : nil)
        }
        return Palette(field.name, field.isDate ? "Try Friday, 8/1 or in 2 weeks" : field == .title ? "Words in the title" : "Choose \(field.name.lowercased())…") { q in
            let typed = q.trimmingCharacters(in: .whitespaces)
            if field == .title { return typed.isEmpty ? [] : [item(typed, "Title contains “\(typed)”", several: false)] }
            if field.isDate {
                // "No date" is only ever "is". Going from that to a real date goes back to before or after.
                let op: FilterOperator? = now().map { $0.values == [""] ? field.usual : $0.op }
                if !typed.isEmpty, let d = QuickAdd.date(typed, today: Day()) { return [item(d.description, op: op, several: false)] }
                let days = field == .due ? [0, 1, 7, 14, 30, -7] : [0, -1, -3, -7, -14, -30, -90]
                return (days.map { item(String(format: "%+dd", $0), op: op, several: false) } + (field == .due || field == .completed ? [item("", op: .is, several: false)] : [])).filter { fits(q, $0.title) }
            }
            return field.values(m).map { item($0) }.filter { fits(q, $0.title) }
        }.forFilters()
    }

    static func filterOperators(_ m: TaskModel, at path: [Int]) -> Palette {
        guard case .one(let c)? = m.settings.filter[path] else { return Palette("Filter", "") { _ in [] } }
        return Palette(c.field.name, "Change how it’s matched") { q in
            c.field.operators.filter { fits(q, $0.name(c.values.count)) }.map { op in
                Item(id: op.rawValue, title: op.name(c.values.count), icon: .symbol("equal"), check: op == c.op ? .on : .off) { m.set { var c = c; c.op = op; $0.filter.put(.one(c), at: path) } }
            }
        }.forFilters()
    }

    // MARK: Views

    static func views(_ m: TaskModel) -> Palette {
        Palette("Views", "Open a view…") { q in m.savedViews.filter { fits(q, $0.name) }.map { v in Item(id: v.path, title: v.name, icon: .symbol(v.symbol)) { m.go(.view, .all, view: v.path) } } }
    }
    static func nameView(_ m: TaskModel) -> Palette {
        Palette("Save view", "Name this view") { q in
            let name = q.trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? [] : [Item(id: "save", title: "Save “\(name)”", detail: "Keeps this filter and display", keys: "↩", icon: .symbol("rectangle.stack")) { m.saveView(as: name) }]
        }
    }
    static func renameView(_ m: TaskModel, _ v: SavedView) -> Palette {
        Palette("Rename view", "View name", query: v.name) { q in
            let name = q.trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? [] : [Item(id: "rename", title: name == v.name ? "Keep this name" : "Save name", keys: "↩", icon: .symbol("pencil")) { if name != v.name { m.saveView(name: name) } }]
        }
    }
}

extension SavedView { var symbol: String { problem != nil ? "wrench.adjustable" : settings.display.isBoard ? "square.split.2x1" : "list.bullet" } }

extension FilterField {
    var symbol: String {
        switch self {
        case .status: "square.lefthalf.filled"
        case .kind: "circle.grid.2x1"
        case .priority: "chevron.up.2"
        case .assignee: "person"
        case .label: "tag"
        case .project: "square.on.square"
        case .cycle: "arrow.triangle.2.circlepath"
        case .milestone: "diamond"
        case .estimate: "gauge.with.dots.needle.33percent"
        case .relation: "arrow.triangle.branch"
        case .title: "textformat"
        default: "calendar"
        }
    }

    /// Everything there is to choose from.
    @MainActor func values(_ m: TaskModel) -> [String] {
        let c = m.context
        return switch self {
        case .status: m.workspace.statuses.map(\.name)
        case .kind: Status.Category.allCases.map(\.rawValue)
        case .priority: Priority.allCases.sorted().map(\.key)
        case .assignee: ["me", "claude", ""]
        case .label: c.labels + [""]
        case .project: c.projects.keys.sorted { c.projects[$0]!.localizedStandardCompare(c.projects[$1]!) == .orderedAscending } + [""]
        case .cycle: c.cycles.sorted(by: >) + [""]
        case .milestone: Set(m.issues.compactMap(\.milestone) + m.projectList.flatMap { $0.milestones.map(\.name) }).sorted() + [""]
        case .estimate: Set(m.issues.compactMap(\.estimate)).sorted().map(\.short) + [""]
        case .relation: ["parent", "sub", "blocked", "blocking", "related"]
        default: []
        }
    }

    @MainActor func name(of v: String, _ m: TaskModel) -> String {
        if isDate {
            if v.isEmpty { return "No \(name.lowercased())" }
            guard v.hasSuffix("d"), let n = Int(v.dropLast().replacingOccurrences(of: "+", with: "")) else { return Day(v).map { $0.date.formatted(.dateTime.day().month(.abbreviated).year()) } ?? v }
            let words = [0: "today", 1: "tomorrow", -1: "yesterday", 7: "a week from now", -7: "a week ago", 14: "two weeks from now", -14: "two weeks ago", 30: "30 days from now"]
            return words[n] ?? (n > 0 ? "\(n) days from now" : "\(-n) days ago")
        }
        switch self {
        case .kind: return ["backlog": "Backlog", "unstarted": "Not started", "started": "Started", "completed": "Completed", "canceled": "Canceled"][v] ?? v
        case .relation: return ["parent": "Has sub-issues", "sub": "Is a sub-issue", "blocked": "Is blocked", "blocking": "Blocks others", "related": "Has related issues"][v] ?? v
        case .milestone: return v.isEmpty ? "No milestone" : v
        case .estimate: return v.isEmpty ? "No estimate" : v == "1" ? "1 point" : "\(v) points"
        default: return grouping.map { Arrange.group($0, v.isEmpty ? nil : v, m.context).name } ?? v
        }
    }

    @MainActor func icon(of v: String, _ m: TaskModel) -> IssueGroup.Icon {
        grouping.map { Arrange.group($0, v.isEmpty ? nil : v, m.context).icon } ?? .symbol(symbol)
    }
    private var grouping: Grouping? { [.status: .status, .priority: .priority, .assignee: .assignee, .label: .label, .project: .project, .cycle: .cycle][self] }
}
