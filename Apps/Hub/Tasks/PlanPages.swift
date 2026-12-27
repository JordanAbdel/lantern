import HubCore
import SwiftUI

/// The pages that aren't lists of issues.
struct PlanPages: View {
    let model: TaskModel
    var body: some View {
        switch model.page {
        case .inbox: InboxPage(model: model)
        case .projects: ProjectsPage(model: model)
        case .cycles: CyclesPage(model: model)
        case .settings: SettingsPage(model: model)
        case .drafts: DraftsView(model: model)
        default: EmptyView()
        }
    }
}

/// A page with a title, buttons on the right and something below.
struct PlainPage<Tools: View, Content: View>: View {
    let title: String, symbol: String
    @ViewBuilder var tools: Tools
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.hub.dim)
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.hub.text)
                Spacer()
                tools
            }.padding(.leading, 20).padding(.trailing, 12).frame(height: 44).background(Color.hub.back.gesture(WindowDragGesture()))
            Color.hub.hairline.frame(height: 1)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.background(Color.hub.back)
    }
}

struct EmptyWords: View {
    let title: String, words: String
    var body: some View {
        VStack(spacing: 8) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.hub.text)
            Text(words).font(.system(size: 13)).foregroundStyle(Color.hub.dim).multilineTextAlignment(.center).frame(maxWidth: 420)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// How much is done, with what's under way behind it.
struct ProgressLine: View {
    let progress: Progress
    var width: CGFloat? = 72
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.hub.line)
                if progress.total > 0 {
                    Capsule().fill(Color.hub.accent.opacity(0.35)).frame(width: g.size.width * Double(progress.completed + progress.started) / Double(progress.total))
                    Capsule().fill(Color.hub.accent).frame(width: g.size.width * progress.fraction)
                }
            }
        }.frame(width: width, height: 4).accessibilityElement().accessibilityLabel("\(Int((progress.fraction * 100).rounded())) percent done")
    }
}

/// A list the arrow keys move through, in named groups.
struct ItemList<Item: Identifiable, Row: View>: View where Item.ID == String {
    let model: TaskModel, groups: [(name: String, items: [Item])], cursor: String?, height: CGFloat
    let open: (Item) -> Void
    @ViewBuilder let row: (Item) -> Row
    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(groups.filter { !$0.items.isEmpty }, id: \.name) { g in
                        if !g.name.isEmpty {
                            HStack(spacing: 8) { Text(g.name).foregroundStyle(Color.hub.text); Text("\(g.items.count)").foregroundStyle(Color.hub.faint).monospacedDigit() }
                                .font(.system(size: 12.5, weight: .medium)).padding(.horizontal, 14).frame(maxWidth: .infinity, alignment: .leading).frame(height: 36).background(Color.hub.group, in: RoundedRectangle(cornerRadius: 8)).padding(.vertical, 2)
                        }
                        ForEach(g.items) { i in ItemRow(isOn: i.id == cursor, height: height, action: { open(i) }) { row(i) }.id(i.id) }
                    }
                }.padding(6)
            }.onChange(of: cursor) { if let cursor { scroll.scrollTo(cursor) } }
        }
    }
}
struct ItemRow<Content: View>: View {
    let isOn: Bool, height: CGFloat, action: () -> Void
    @ViewBuilder let content: Content
    @State private var hovered = false
    var body: some View {
        content.font(.system(size: 13, weight: .medium)).padding(.horizontal, 14).frame(height: height).background(isOn ? Color.hub.cursor : hovered ? Color.hub.hover : .clear, in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
            .onTapGesture(perform: action).onHover { hovered = $0 }
            .accessibilityElement(children: .combine).accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: Projects

struct ProjectsPage: View {
    let model: TaskModel
    var body: some View {
        let by = Dictionary(grouping: model.issues.filter { $0.project != nil }) { $0.project! }
        PlainPage(title: "Projects", symbol: "square.on.square") {
            PillButton(title: "New project") { model.perform(.newProject) }
        } content: {
            if model.projectList.isEmpty { EmptyWords(title: "No projects yet", words: "A project holds issues that lead to one outcome, with dates and milestones.") } else {
                ItemList(model: model, groups: TaskModel.projectOrder.map { s in (s.rawValue, model.projectList.filter { $0.status == s }) }, cursor: model.itemCursor, height: 44, open: { model.openItem($0.path) }) { p in
                    let progress = Progress(by[p.name] ?? [], model.workspace)
                    HStack(spacing: 12) {
                        Image(systemName: p.status.symbol).font(.system(size: 13)).foregroundStyle(p.status.color).frame(width: 18)
                        Text(p.title).foregroundStyle(Color.hub.text).lineLimit(1)
                        if let bad = p.problem { Image(systemName: "wrench.adjustable").font(.system(size: 11)).foregroundStyle(Color.hub.amber).help(bad) }
                        Spacer(minLength: 12)
                        Text(progress.total == 1 ? "1 issue" : "\(progress.total) issues").foregroundStyle(Color.hub.faint).monospacedDigit()
                        ProgressLine(progress: progress)
                        Text("\(Int((progress.fraction * 100).rounded()))%").foregroundStyle(Color.hub.dim).monospacedDigit().frame(width: 40, alignment: .trailing)
                        Text(p.target.map { TaskModel.day($0.description) } ?? "").foregroundStyle(p.target.map { $0 < model.today && !p.status.isClosed } == true ? Color.hub.red : Color.hub.dim).frame(width: 96, alignment: .trailing)
                    }.font(.system(size: 12.5, weight: .medium))
                }
            }
        }
    }
}

// MARK: Cycles

struct CyclesPage: View {
    let model: TaskModel
    var body: some View {
        let by = Dictionary(grouping: model.issues.filter { $0.cycle != nil }) { $0.cycle! }
        PlainPage(title: "Cycles", symbol: "arrow.triangle.2.circlepath") {
            if model.workspace.cyclesOn { PillButton(title: "Settings") { model.go(.settings, .all) } }
        } content: {
            VStack(spacing: 0) {
                if !model.workspace.cyclesOn {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Cycles are off").font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.hub.text)
                            Text("When they’re on, Lantern makes the next cycles for you and moves unfinished issues into the current one.").font(.system(size: 12.5)).foregroundStyle(Color.hub.dim).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        MainButton(title: "Set up cycles") { model.go(.settings, .all) }
                    }.padding(16).background(Color.hub.group, in: RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hub.line)).padding(14)
                }
                ItemList(model: model, groups: [("Current", model.cyclesInOrder.filter { $0.phase(model.today) == .current }), ("Upcoming", model.cyclesInOrder.filter { $0.phase(model.today) == .upcoming }), ("Past", model.cyclesInOrder.filter { $0.phase(model.today) == .past })], cursor: model.itemCursor, height: 44, open: { model.openItem($0.path) }) { c in
                    let progress = Progress(by[c.name] ?? [], model.workspace)
                    HStack(spacing: 12) {
                        Image(systemName: c.phase(model.today) == .current ? "play.circle.fill" : c.phase(model.today) == .past ? "checkmark.circle" : "circle.dotted").font(.system(size: 13)).foregroundStyle(c.phase(model.today) == .current ? Color.hub.accent : Color.hub.faint).frame(width: 18)
                        Text(c.title).foregroundStyle(Color.hub.text)
                        Text(CycleWords.dates(c)).foregroundStyle(Color.hub.faint)
                        Spacer(minLength: 12)
                        Text(progress.total == 1 ? "1 issue" : "\(progress.total) issues").foregroundStyle(Color.hub.faint).monospacedDigit()
                        ProgressLine(progress: progress)
                        Text("\(Int((progress.fraction * 100).rounded()))%").foregroundStyle(Color.hub.dim).monospacedDigit().frame(width: 40, alignment: .trailing)
                    }.font(.system(size: 12.5, weight: .medium))
                }
            }
        }
    }
}

// MARK: Inbox

struct InboxPage: View {
    let model: TaskModel
    var body: some View {
        PlainPage(title: "Inbox", symbol: "tray") {
            if model.inboxUnread > 0 { PillButton(title: "Mark all as read", keys: "⌥U") { model.perform(.readAll) } }
            if model.inbox.contains(where: { !$0.isUnread }) { PillButton(title: "Clear read", keys: "⇧⌫") { model.perform(.clearRead) } }
        } content: {
            if model.inbox.isEmpty { EmptyWords(title: "All clear", words: "What Claude changes, what’s due, reminders and files that need a look turn up here.") } else {
                ItemList(model: model, groups: [("", model.inbox)], cursor: model.cursor, height: 58, open: { model.cursor = $0.id; model.perform(.open) }) { r in
                    HStack(spacing: 12) {
                        Circle().fill(r.isUnread ? Color.hub.accent : .clear).frame(width: 7, height: 7).accessibilityLabel(r.isUnread ? "Unread" : "Read")
                        Image(nsImage: Icons.status(model.workspace.status(r.issue.status) ?? Status(name: r.issue.status, category: .backlog), model.workspace))
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) { Text(r.issue.title).foregroundStyle(r.isUnread ? Color.hub.text : Color.hub.dim).lineLimit(1); Text(r.issue.id).foregroundStyle(Color.hub.faint).monospacedDigit() }
                            Text(r.items.map { says($0, r.issue) }.joined(separator: "  ·  ")).font(.system(size: 12.5)).foregroundStyle(Color.hub.dim).lineLimit(1)
                        }
                        Spacer(minLength: 12)
                        Text(r.items[0].at.formatted(.relative(presentation: .named))).font(.system(size: 12)).foregroundStyle(Color.hub.faint)
                    }
                }
            }
        }
    }
    private func says(_ i: InboxItem, _ issue: Issue) -> String {
        switch i.kind {
        case .due: issue.due.flatMap { Day($0) }.map { $0 < model.today ? "Overdue since \(TaskModel.day($0.description))" : "Due today" } ?? "Due"
        case .changed(let a): Entry.says(a, model)
        case .reminder: "You asked to be reminded"
        case .conflict: "Changed in two places at once. Both versions were kept"
        case .problem(let p): "Needs fixing. \(p)"
        }
    }
}

// MARK: The pane beside a project or cycle

struct PlanPane: View {
    let model: TaskModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if let p = model.project { project(p) } else if let c = model.cycle { cycle(c) }
            }.padding(.trailing, 14).padding(.vertical, 14)
        }.scrollIndicators(.never)
    }

    @ViewBuilder private func project(_ p: Project) -> some View {
        let mine = model.issues.filter { $0.project == p.name }
        if let bad = p.problem { Label(bad + ". Fix it in Obsidian.", systemImage: "wrench.adjustable").font(.system(size: 12.5)).foregroundStyle(Color.hub.amber).fixedSize(horizontal: false, vertical: true) }
        words("Add a description…")
        PaneCard("Properties") {
            PropertyRow(title: p.status.rawValue, keys: "", isEmpty: false, icon: AnyView(Image(systemName: p.status.symbol).font(.system(size: 12.5)).foregroundStyle(p.status.color))) { model.palette = .projectStatus(model, p) }
            PropertyRow(title: p.start.map { "Starts \(TaskModel.day($0.description))" } ?? "Set start date", keys: "", isEmpty: p.start == nil, icon: icon("calendar")) { model.palette = .projectDay(model, p, "start") }
            PropertyRow(title: p.target.map { "Target \(TaskModel.day($0.description))" } ?? "Set target date", keys: "", isEmpty: p.target == nil, icon: icon("flag")) { model.palette = .projectDay(model, p, "target") }
        }
        PaneCard("Milestones") {
            ForEach(p.milestones, id: \.name) { s in
                let g = Progress(mine.filter { $0.milestone == s.name }, model.workspace)
                Menu {
                    Button("Show its issues") { model.set { $0.filter = FilterGroup([.one(.init(.milestone, .is, [s.name]))]) } }
                    Divider()
                    Button("Rename…") { model.palette = .renameMilestone(model, p, s) }
                    Button("Set date…") { model.palette = .milestoneDay(model, p, s) }
                    if s != p.milestones.first { Button("Move up") { move(p, s, -1) } }
                    if s != p.milestones.last { Button("Move down") { move(p, s, 1) } }
                    Divider()
                    Button("Remove") { model.setMilestones(p, renamed: (s.name, nil), "remove the milestone \(s.name)") { $0.filter { $0.name != s.name } } }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: g.total > 0 && g.fraction == 1 ? "diamond.fill" : "diamond").font(.system(size: 11)).foregroundStyle(g.fraction == 1 ? Color.hub.accent : Color.hub.dim).frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) { Text(s.name).foregroundStyle(Color.hub.text).lineLimit(1); if let d = s.target { Text(TaskModel.day(d.description)).font(.system(size: 11.5)).foregroundStyle(Color.hub.faint) } }
                        Spacer(minLength: 4)
                        Text("\(g.completed) / \(g.total)").monospacedDigit().foregroundStyle(Color.hub.faint)
                    }.font(.system(size: 13, weight: .medium)).padding(.horizontal, 8).frame(minHeight: 32).contentShape(Rectangle())
                }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            }
            PropertyRow(title: "Add milestone", keys: "", isEmpty: true, icon: icon("plus")) { model.palette = .newMilestone(model, p) }
        }
        ConnectionsCard(path: p.path, model: model)
        progress(mine)
    }
    private func move(_ p: Project, _ s: Milestone, _ by: Int) {
        model.setMilestones(p, "move the milestone \(s.name)") { list in
            guard let n = list.firstIndex(where: { $0.name == s.name }), list.indices.contains(n + by) else { return list }
            var list = list; list.swapAt(n, n + by); return list
        }
    }

    @ViewBuilder private func cycle(_ c: Cycle) -> some View {
        let left = model.today.days(to: c.end) + 1
        words("What’s the focus of this cycle?")
        PaneCard("Dates") {
            PropertyRow(title: CycleWords.dates(c), keys: "", isEmpty: false, icon: icon("calendar")) {}
            PropertyRow(title: c.phase(model.today) == .current ? (left == 1 ? "Last day" : "\(left) days left") : CycleWords.phase(c, model.today), keys: "", isEmpty: false, icon: icon("clock")) {}
        }
        progress(model.issues.filter { $0.cycle == c.name })
    }

    private func words(_ placeholder: String) -> some View {
        PaneCard("Description") {
            if let plan = model.plan {
                Editor(read: { plan.text }, write: { plan.text = $0; model.typedPlan() }, name: "plan", placeholder: placeholder, size: 13, leastHeight: 40, onSubmit: { model.blur?() }, onBlur: { model.savePlan(plan) }, onLink: model.open(link:)).id(plan.path).padding(.horizontal, 8).padding(.bottom, 4)
            }
        }
    }
    private func progress(_ issues: [Issue]) -> some View {
        let g = Progress(issues, model.workspace)
        return PaneCard("Progress") {
            VStack(alignment: .leading, spacing: 10) {
                HStack { Text("\(Int((g.fraction * 100).rounded()))%").foregroundStyle(Color.hub.text); Spacer(); Text("\(g.completed) of \(g.total) done").foregroundStyle(Color.hub.dim) }.font(.system(size: 13, weight: .medium)).monospacedDigit()
                ProgressLine(progress: g, width: nil)
                if g.started > 0 { Text("\(g.started) under way").font(.system(size: 12)).foregroundStyle(Color.hub.faint) }
            }.padding(.horizontal, 8).padding(.bottom, 6)
        }
    }
    private func icon(_ s: String) -> AnyView { AnyView(Image(systemName: s).font(.system(size: 12)).foregroundStyle(Color.hub.dim)) }
}

struct PaneCard<Content: View>: View {
    let name: String
    @ViewBuilder let content: Content
    init(_ name: String, @ViewBuilder content: () -> Content) { self.name = name; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 1) { Text(name).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.hub.faint).padding(.horizontal, 8).padding(.bottom, 5); content }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Color.hub.group, in: RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hub.hairline))
    }
}

// MARK: Settings

/// Nothing is written until Save, since renaming a status changes every issue that has it.
struct SettingsPage: View {
    let model: TaskModel
    struct Line: Identifiable { let id = UUID(); var was: String?, name: String, category: Status.Category }
    @State private var lines: [Line] = []
    @State private var draft = Workspace()
    /// What the draft started from.
    @State private var base = Workspace()
    @State private var isSaving = false

    private var new: Workspace { var w = draft; w.statuses = lines.map { Status(name: $0.name.trimmingCharacters(in: .whitespaces), category: $0.category) }; w.favourites = model.workspace.favourites; return w }
    private func load() { draft = model.workspace; base = draft; lines = draft.statuses.map { Line(was: $0.name, name: $0.name, category: $0.category) } }

    var body: some View {
        let changed = !lines.isEmpty && new != model.workspace
        PlainPage(title: "Settings", symbol: "gearshape") {
            if changed {
                PillButton(title: "Discard") { load() }
                MainButton(title: "Save", isOff: isSaving) {
                    isSaving = true
                    let renamed = Dictionary(lines.compactMap { l in l.was.flatMap { $0 == l.name.trimmingCharacters(in: .whitespaces) ? nil : ($0, l.name.trimmingCharacters(in: .whitespaces)) } }) { a, _ in a }
                    let want = new
                    model.save(want, from: base, renamed: renamed) { ok in isSaving = false; if ok { draft = want; base = want; lines = want.statuses.map { Line(was: $0.name, name: $0.name, category: $0.category) } } }
                }
            }
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    section("Statuses", "Each belongs to a type, which decides what counts as open or done. Renaming one renames it in every issue.") {
                        ForEach($lines) { $l in status($l) }
                        PropertyRow(title: "Add status", keys: "", isEmpty: true, icon: AnyView(Image(systemName: "plus").font(.system(size: 12)).foregroundStyle(Color.hub.dim))) { lines.append(Line(was: nil, name: "New status", category: .started)) }
                    }
                    section("Cycles", "Lantern makes the current cycle and the next two. Unfinished issues move on when one ends.") {
                        toggle("Use cycles", $draft.cyclesOn)
                        if draft.cyclesOn {
                            row("A cycle starts on") { DatePicker("", selection: Binding(get: { Day(draft.cycleStart)!.date }, set: { draft.cycleStart = Day($0).description }), displayedComponents: .date).labelsHidden() }
                            row("Each lasts") { Picker("", selection: $draft.cycleWeeks) { ForEach(1...8, id: \.self) { Text($0 == 1 ? "1 week" : "\($0) weeks") } }.labelsHidden().fixedSize() }
                        }
                    }
                    section("Sub-issues", "Undoing the change that set one off undoes everything that followed.") {
                        toggle("Close a parent when its last sub-issue closes", $draft.closeParentWithLastChild)
                        toggle("Close sub-issues when their parent is completed", $draft.closeChildrenWithParent)
                    }
                }.padding(.horizontal, 40).padding(.vertical, 30).frame(maxWidth: 720).frame(maxWidth: .infinity)
            }
        }
        .onAppear(perform: load)
        .onChange(of: model.workspace) { old, _ in if new.statuses == old.statuses, !isSaving { var w = old; w.favourites = model.workspace.favourites; if draft == old || draft == w { load() } } }
    }

    private func status(_ l: Binding<Line>) -> some View {
        let v = l.wrappedValue, at = lines.firstIndex { $0.id == v.id } ?? 0, w = new
        return HStack(spacing: 10) {
            Image(nsImage: Icons.status(Status(name: v.name.trimmingCharacters(in: .whitespaces), category: v.category), w))
            TextField("Name", text: l.name).textFieldStyle(.plain).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.hub.text)
            Picker("", selection: l.category) { ForEach(Status.Category.allCases, id: \.self) { Text(FilterField.kind.name(of: $0.rawValue, model)).tag($0) } }.labelsHidden().fixedSize()
            RoundButton(title: "Move up", symbol: "chevron.up") { if at > 0 { lines.swapAt(at, at - 1) } }.disabled(at == 0)
            RoundButton(title: "Move down", symbol: "chevron.down") { if at < lines.count - 1 { lines.swapAt(at, at + 1) } }.disabled(at == lines.count - 1)
            RoundButton(title: "Remove", symbol: "minus.circle") { lines.removeAll { $0.id == v.id } }
        }.padding(.horizontal, 8).frame(height: 36)
    }
    private func section(_ title: String, _ words: String, @ViewBuilder _ rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.hub.text)
            Text(words).font(.system(size: 12.5)).foregroundStyle(Color.hub.dim).fixedSize(horizontal: false, vertical: true).padding(.bottom, 6)
            VStack(alignment: .leading, spacing: 2) { rows() }.padding(8).background(Color.hub.group, in: RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hub.hairline))
        }
    }
    private func row(_ title: String, @ViewBuilder _ control: () -> some View) -> some View {
        HStack { Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.hub.text); Spacer(); control() }.padding(.horizontal, 8).frame(height: 36)
    }
    private func toggle(_ title: String, _ on: Binding<Bool>) -> some View { row(title) { Toggle(title, isOn: on).toggleStyle(.switch).controlSize(.small).labelsHidden().focusable(false) } }
}

/// Finds titles within the view that's open.
struct FindBar: View {
    @Bindable var model: TaskModel
    @FocusState private var focused: Bool
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.hub.dim)
            TextField("", text: Binding(get: { model.find ?? "" }, set: { model.find = $0 }), prompt: Text("Find in this view").foregroundStyle(Color.hub.faint)).textFieldStyle(.plain).font(.system(size: 13)).focused($focused)
            if model.find?.isEmpty == false { Text(model.visible.count.formatted()).font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.hub.faint) }
            RoundButton(title: "Close  esc", symbol: "xmark") { model.closeFind() }
        }.padding(.leading, 12).padding(.trailing, 4).frame(height: 34).background(Color.hub.fill, in: RoundedRectangle(cornerRadius: 8)).padding(.horizontal, 12).padding(.bottom, 10)
            .onAppear { focused = true }.onChange(of: model.findAsked) { focused = true }
    }
}
