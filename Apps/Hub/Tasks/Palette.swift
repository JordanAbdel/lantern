import AppKit
import HubCore
import SwiftUI

/// A box to type in with a list under it. The command menu, every property picker, rename and search are all one of these.
@Observable final class Palette {
    struct Item: Identifiable {
        typealias Icon = IssueGroup.Icon
        enum Check { case on, some, off }
        var id: String, title: String, detail = "", keys = "", icon: Icon, check = Check.off
        var run: () -> Void
        /// Ticks it without closing, where several can be chosen.
        var toggle: (() -> Void)?
    }
    let title: String, placeholder: String
    /// Chooses part of a filter, by where it is in the filter.
    @ObservationIgnored private(set) var isFilter = false
    func forFilters() -> Palette { isFilter = true; return self }
    var query: String { didSet { if query != oldValue { selected = 0; items = make(query); later?(query) } } }
    var selected = 0
    /// The text box selects everything when it opens, which would swallow letters typed before it was ready.
    @ObservationIgnored var caretPlaced = false
    private(set) var items: [Item] = []
    private let make: (String) -> [Item]
    /// Looks up slower results. They go underneath, so no row that's already there moves.
    private var later: ((String) -> Void)?

    init(_ title: String, _ placeholder: String, query: String = "", make: @escaping (String) -> [Item]) {
        (self.title, self.placeholder, self.query, self.make) = (title, placeholder, query, make)
        items = make(query)
        if let on = items.firstIndex(where: { $0.check == .on }) { selected = on }
    }

    /// After something it shows has changed.
    func refresh() { items = make(query) }
    func move(_ by: Int) { if !items.isEmpty { selected = (selected + by + items.count) % items.count } }

    static func fits(_ query: String, _ text: String) -> Bool { query.split(separator: " ").allSatisfy { text.localizedStandardContains($0) } }
    static func check(_ targets: [Issue], _ test: (Issue) -> Bool) -> Item.Check {
        let n = targets.count(where: test)
        return n == 0 ? .off : n == targets.count ? .on : .some
    }
    static func what(_ t: [Issue]) -> String { t.count == 1 ? (t[0].path == Composer.path ? "New issue" : "\(t[0].id) \(t[0].title)") : "\(t.count) issues" }

    static func commands(_ m: TaskModel) -> Palette {
        let has = !m.targets.isEmpty
        var hidden: Set<Command> = [.menu, .down, .up, .extendDown, .extendUp, .top, .bottom, .submitMore]
        if m.page != .inbox { hidden.formUnion([.markRead, .readAll, .clearOne, .clearRead]) }
        if m.projectInHand == nil { hidden.formUnion([.projectStatus, .projectStart, .projectTarget, .newMilestone, .renameProject, .archiveProject]) }
        let left = hidden
        return Palette(has ? what(m.targets) : "Commands", "Type a command") { q in
            let isTasks = m.shell.space == .tasks || m.composer != nil
            let reading: [Item] = m.shell.space != .reading || m.composer != nil ? [] : ReadingKey.allCases.filter { ![.down, .up, .back].contains($0) && fits(q, $0.title) }.map { k in Item(id: "reading:" + k.rawValue, title: k.title, keys: Command.symbols(k.keys[0]), icon: .symbol(k.symbol)) { m.reading.perform(k) } }
            return reading + Command.allCases.filter { isTasks || $0.worksAnywhere && !(m.shell.space == .reading && $0 == .saveArticle) }.filter { m.composer == nil ? m.doc == nil || !$0.isForLists : $0.worksInComposer }.sorted { a, b in (a.group == .issue ? 0 : 1) < (b.group == .issue ? 0 : 1) }.filter { !left.contains($0) && (has || !$0.needsIssue) && fits(q, $0.title) }.map { c in
                Item(id: c.rawValue, title: c.title, keys: c.keys.first.map(Command.symbols) ?? "", icon: .symbol(c.symbol)) { m.perform(c) }
            }
        }
    }

    static func status(_ m: TaskModel, _ t: [Issue]) -> Palette {
        Palette(what(t), "Change status to…") { q in
            m.workspace.statuses.filter { fits(q, $0.name) }.map { s in
                Item(id: s.name, title: s.name, icon: .status(s), check: check(t) { $0.status == s.name }) { m.change(.status(s.name), on: t) }
            }
        }
    }

    static func priority(_ m: TaskModel, _ t: [Issue]) -> Palette {
        Palette(what(t), "Set priority to…") { q in
            Priority.allCases.filter { fits(q, $0.name) }.map { p in
                Item(id: p.key, title: p.name, icon: .priority(p), check: check(t) { $0.priority == p }) { m.change(.priority(p), on: t) }
            }
        }
    }

    static func project(_ m: TaskModel, _ t: [Issue]) -> Palette {
        let known = m.projects.sorted { $0.value.localizedStandardCompare($1.value) == .orderedAscending }
        return Palette(what(t), "Add to project…") { q in
            var out = fits(q, "No project") ? [Item(id: "\u{0}none", title: "No project", icon: .symbol("minus"), check: check(t) { $0.project == nil }) { m.change(.project(nil), on: t) }] : []
            out += known.filter { fits(q, $0.value) }.map { p in Item(id: p.key, title: p.value, icon: .symbol("square.on.square"), check: check(t) { $0.project == p.key }) { m.change(.project(p.key), on: t) } }
            return out
        }
    }

    static func templates(_ m: TaskModel) -> Palette {
        Palette("Templates", "Start from…") { q in m.templates.filter { fits(q, $0.name) }.map { t in Item(id: t.path, title: t.name, detail: t.issue.title, icon: .symbol("doc.text")) { m.use(t) } } }
    }

    static func saveTemplate(_ m: TaskModel, _ issue: Issue) -> Palette {
        Palette("Save as template", "Name this template", query: "") { q in
            let name = q.trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? [] : [Item(id: "save", title: "Save “\(name)”", detail: "Keeps its properties and description", keys: "↩", icon: .symbol("doc.text")) { m.saveTemplate(name, issue) }]
        }
    }

    static func assign(_ m: TaskModel, _ t: [Issue]) -> Palette {
        Palette(what(t), "Assign to…") { q in
            [(nil, "No assignee", ""), ("me", "Me", ""), ("claude", "Claude", "Only marks the issue. Nothing starts.")].filter { fits(q, $0.1) }.map { key, name, detail in
                Item(id: name, title: name, detail: detail, icon: .person(key), check: check(t) { $0.assignee?.lowercased() == key }) { m.change(.assignee(key), on: t) }
            }
        }
    }

    static func addLabel(_ m: TaskModel, _ t: [Issue]) -> Palette {
        var count: [String: Int] = [:], name: [String: String] = [:]
        for l in m.issues.flatMap(\.labels) { count[l.lowercased(), default: 0] += 1; if name[l.lowercased()] == nil { name[l.lowercased()] = l } }
        let known = count.keys.sorted { count[$0]! != count[$1]! ? count[$0]! > count[$1]! : $0 < $1 }.map { name[$0]! }
        return Palette(what(t), "Add label…") { q in
            var out = known.filter { fits(q, $0) }.map { l in Item(id: l, title: l, icon: .label(l), check: check(t) { $0.has(label: l) }) { m.change(.addLabel(l), on: t) } }
            let new = q.trimmingCharacters(in: .whitespaces)
            if !new.isEmpty, !known.contains(where: { $0.lowercased() == new.lowercased() }) { out.append(Item(id: "\u{0}new", title: "New label “\(new)”", icon: .symbol("plus")) { m.change(.addLabel(new), on: t) }) }
            return out
        }
    }

    static func removeLabel(_ m: TaskModel, _ t: [Issue]) -> Palette {
        var seen = Set<String>()
        let labels = t.flatMap(\.labels).filter { seen.insert($0.lowercased()).inserted }
        return Palette(what(t), "Remove label…") { q in labels.filter { fits(q, $0) }.map { l in Item(id: l, title: l, icon: .label(l)) { m.change(.removeLabel(l), on: t) } } }
    }

    static func estimate(_ m: TaskModel, _ t: [Issue]) -> Palette {
        Palette(what(t), "Set estimate, or type a number") { q in
            @MainActor func item(_ v: Double?) -> Item { Item(id: v.map { $0.formatted() } ?? "none", title: v.map { "\($0.formatted()) \($0 == 1 ? "point" : "points")" } ?? "No estimate", icon: .symbol(v == nil ? "minus" : "gauge.with.dots.needle.33percent"), check: check(t) { $0.estimate == v }) { m.change(.estimate(v), on: t) } }
            let typed = q.trimmingCharacters(in: .whitespaces)
            if typed.isEmpty { return ([nil, 1, 2, 3, 5, 8, 13] as [Double?]).map(item) }
            if let n = Double(typed), n.isFinite, (0...10_000).contains(n) { return [item(n)] }
            return fits(typed, "No estimate") ? [item(nil)] : []
        }
    }

    static func due(_ m: TaskModel, _ t: [Issue]) -> Palette {
        let today = Day()
        return Palette(what(t), "Due date: try Friday, 8/1 or in 2 weeks") { q in
            @MainActor func item(_ name: String, _ d: Day?) -> Item { Item(id: name, title: name, detail: d.map { $0.date.formatted(.dateTime.weekday(.wide).day().month(.wide).year()) } ?? "", icon: .symbol(d == nil ? "calendar.badge.minus" : "calendar"), check: check(t) { $0.due == d?.description }) { m.change(.due(d?.description), on: t) } }
            let toFriday = (6 - today.weekday + 7) % 7
            let usual: [(String, Day?)] = [("Today", today), ("Tomorrow", today.adding(1)), ("End of this week", today.adding(toFriday)), ("In one week", today.adding(7)), ("In two weeks", today.adding(14)), ("No due date", nil)]
            let typed = q.trimmingCharacters(in: .whitespaces)
            if !typed.isEmpty, let d = QuickAdd.date(typed, today: today) { return [item(typed.capitalized, d)] }
            return usual.filter { fits(typed, $0.0) }.map(item)
        }
    }

    static func rename(_ m: TaskModel, _ issue: Issue) -> Palette {
        Palette(issue.id, "Issue title", query: issue.title) { q in
            let new = q.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return new.isEmpty ? [] : [Item(id: "rename", title: new == issue.title ? "Keep this title" : "Save title", keys: "↩", icon: .symbol("pencil")) { m.change(.title(new), on: [issue]) }]
        }
    }

    static func search(_ m: TaskModel) -> Palette {
        func item(_ i: Issue) -> Item { Item(id: i.path, title: i.title, detail: i.id, icon: .status(m.workspace.status(i.status) ?? Status(name: i.status, category: .backlog))) { m.reveal(i) } }
        let recent = m.issues.sorted { $0.updated > $1.updated }
        let p = Palette("Search issues", "Search by title, ID or text") { q in
            if q.allSatisfy(\.isWhitespace) { return recent.prefix(12).map(item) }
            // An ID in full, with or without HUB-, comes before titles and longer numbers that hold it.
            let id = q.trimmingCharacters(in: .whitespaces).uppercased(), exact = recent.filter { $0.id == id || $0.id == "HUB-" + id }
            return (exact + recent.lazy.filter { i in !exact.contains { $0.path == i.path } && fits(q, i.title + " " + i.id) }.prefix(30)).map(item)
        }
        let byPath = Dictionary(m.issues.map { ($0.path, $0) }) { a, _ in a }
        p.later = { [weak p] q in
            guard let index = m.index, !q.allSatisfy(\.isWhitespace) else { return }
            Task {
                let hits = (try? await Task.detached { try index.search(q, kinds: [.issue], limit: 30) }.value) ?? []
                guard let p, p.query == q else { return }
                let have = Set(p.items.map(\.id))
                p.items += hits.compactMap { byPath[$0.note.path] }.filter { !have.contains($0.path) }.map(item)
            }
        }
        return p
    }
}

struct PaletteView: View {
    @Bindable var palette: Palette
    let model: TaskModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(palette.title).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.hub.dim).lineLimit(1)
                .padding(.horizontal, 8).frame(height: 22).background(Color.hub.fillOn, in: RoundedRectangle(cornerRadius: 6)).padding([.top, .horizontal], 14)
            TextField("", text: $palette.query, prompt: Text(palette.placeholder).foregroundStyle(Color.hub.faint)).textFieldStyle(.plain).font(.system(size: 17)).focused($focused).padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 14)
            Color.hub.line.frame(height: 1)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(palette.items.enumerated()), id: \.element.id) { n, item in
                            row(item, chosen: n == palette.selected).id(n)
                                .onTapGesture { palette.selected = n; model.choose() }
                        }
                        if palette.items.isEmpty { Text(palette.query.isEmpty ? "Type a name" : "Nothing matches").foregroundStyle(Color.hub.dim).font(.system(size: 13)).frame(maxWidth: .infinity, alignment: .leading).padding(12) }
                    }.padding(8)
                }
                .scrollIndicators(.never)
                .frame(maxHeight: 376).fixedSize(horizontal: false, vertical: true)
                .onChange(of: palette.selected) { scroll.scrollTo(palette.selected) }
                .onAppear { scroll.scrollTo(palette.selected) }
            }
            if palette.items.contains(where: { $0.toggle != nil }) {
                Color.hub.line.frame(height: 1)
                HStack(spacing: 6) { Keys("↩"); Text("Choose").padding(.trailing, 10); Keys("⇧↩"); Text("Choose several"); Spacer() }
                    .font(.system(size: 12)).foregroundStyle(Color.hub.dim).padding(.horizontal, 16).frame(height: 40)
            }
        }
        .frame(width: 640)
        .modifier(Raised(radius: 14))
        .onAppear { focused = true }
        .onChange(of: focused) { DispatchQueue.main.async { model.placeCaret?() } }
    }

    private func row(_ item: Palette.Item, chosen: Bool) -> some View {
        HStack(spacing: 12) {
            IconView(icon: item.icon, workspace: model.workspace, isLit: chosen).frame(width: 18)
            Text(item.title).foregroundStyle(Color.hub.text).lineLimit(1)
            if !item.detail.isEmpty { Text(item.detail).foregroundStyle(Color.hub.faint).lineLimit(1) }
            Spacer(minLength: 8)
            if item.check != .off { Image(systemName: item.check == .on ? "checkmark" : "minus").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.hub.dim).accessibilityLabel(item.check == .on ? "Set" : "Set on some") }
            if item.toggle != nil, item.check == .off { Image(systemName: "circle").font(.system(size: 11)).foregroundStyle(Color.hub.faint).accessibilityLabel("Not set") }
            if !item.keys.isEmpty { Keys(item.keys) }
        }
        .font(.system(size: 13)).padding(.horizontal, 10).frame(height: 36)
        .background(chosen ? Color.hub.fillOn : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine).accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
    }
}

extension TaskModel {
    /// Runs the chosen row. The palette goes first, since a command may open another.
    /// Ticks the chosen row and leaves the list open.
    func toggleChoice() {
        guard let p = palette, p.items.indices.contains(p.selected) else { return }
        guard let toggle = p.items[p.selected].toggle else { return choose() }
        toggle()
        // Ready for the next one to be typed.
        if p.query.isEmpty { p.refresh() } else { p.query = "" }
    }

    func choose() {
        guard let p = palette, p.items.indices.contains(p.selected) else { return }
        palette = nil
        p.items[p.selected].run()
    }
}

/// The icon for a status, priority, person, label or anything else an issue can be grouped by.
struct IconView: View {
    let icon: IssueGroup.Icon, workspace: Workspace
    var isLit = false
    var body: some View {
        switch icon {
        case .symbol(let s): Image(systemName: s).font(.system(size: 12.5, weight: .medium)).foregroundStyle(isLit ? Color.hub.text : Color.hub.dim)
        case .status(let s): Image(nsImage: Icons.status(s, workspace))
        case .priority(let p): Image(nsImage: Icons.priority(p))
        case .person(let p): Image(nsImage: Icons.person(p))
        case .label(let l): Circle().fill(Color(nsColor: Theme.label(l))).frame(width: 9, height: 9)
        }
    }
}
