import AppKit
import HubCore
import SwiftUI

/// Not Foundation’s.
typealias Progress = HubCore.Progress

/// An issue in the inbox, with everything there is to say about it.
struct InboxRow: Identifiable, Equatable {
    var issue: Issue, items: [InboxItem]
    var id: String { issue.path }
    var isUnread: Bool { items.contains(where: \.isUnread) }
}

/// The description of a project or cycle, being written.
@Observable final class PlanDoc {
    let path: String
    var text = ""
    @ObservationIgnored var base = ""
    @ObservationIgnored var timer: Task<Void, Never>?
    init(_ path: String, _ file: String) { self.path = path; base = file; text = Self.words(file) }
    static func words(_ file: String) -> String { MarkdownFile(file).body.trimmingCharacters(in: .newlines) }
    var isDirty: Bool { text != Self.words(base) }
}

/// Projects, cycles, the inbox, favourites, sub-issues and relations.
extension TaskModel {
    var today: Day { context.today }
    var project: Project? { page == .project ? projectList.first { $0.path == viewPath } : nil }
    var cycle: Cycle? { page == .cycle ? cycleList.first { $0.path == viewPath } : nil }
    var currentCycle: Cycle? { cycleList.first { $0.phase(today) == .current } }
    /// The one the page is about, or the one highlighted in the list of projects.
    var projectInHand: Project? { project ?? (page == .projects ? projectList.first { $0.path == itemCursor } : nil) }
    func cycleName(_ name: String) -> String { cycleList.first { $0.name == name }?.title ?? name }

    /// Without what's the same on every row of this page.
    var display: Display {
        var d = settings.display
        if page == .project { d.shown.removeAll { $0 == .project } } else if page == .cycle { d.shown.removeAll { $0 == .cycle } }
        return d
    }

    static let projectOrder: [ProjectStatus] = [.started, .planned, .backlog, .completed, .canceled]
    /// What the list on this page holds, in order.
    var items: [String] {
        switch page {
        case .projects: Self.projectOrder.flatMap { s in projectList.filter { $0.status == s } }.map(\.path)
        case .cycles: cyclesInOrder.map(\.path)
        default: []
        }
    }
    /// The current one, then what's next, then the past with the latest first.
    var cyclesInOrder: [Cycle] {
        cycleList.filter { $0.phase(today) == .current } + cycleList.filter { $0.phase(today) == .upcoming } + cycleList.filter { $0.phase(today) == .past }.reversed()
    }

    func openItem(_ path: String) {
        itemCursor = path
        go(path.hasPrefix(Project.folder) ? .project : .cycle, .all, view: path)
    }

    // MARK: Changing a project or cycle

    func edit(_ path: String, _ properties: [String: PropertyValue?], _ title: String) { edit(path, title) { _ in (properties, []) } }
    /// Works the change out from the file as it is when its turn comes, so two in a row both count.
    func edit(_ path: String, _ title: String, _ change: @escaping (String) -> (properties: [String: PropertyValue?], also: [(seen: Issue, change: IssueChange)])) {
        guard helperIsUp else { return say(HubClient.down, problem: true) }
        enqueue { [self] in
            var problems: [String] = []
            do {
                guard let index, let text = try index.text(path) else { throw HubError("That isn’t there any more") }
                let (properties, also) = change(text)
                var (results, error) = await send([Edit(path: path, base: text, properties: properties)], &problems)
                // Issues follow only once the file they follow has changed.
                if error == nil, case .saved? = results.first, !also.isEmpty {
                    let prepared = try TaskEdits.prepare(also, index: index)
                    problems += prepared.refused.map(\.reason)
                    let more = await send(prepared.edits, &problems)
                    results += more.0; error = more.1
                }
                remember(results, title)
                if let error { throw error }
            } catch { problems.append("\(error)") }
            finish(problems)
            await reloadNow()
        }
    }

    func newProject(_ title: String) {
        guard helperIsUp else { return say(HubClient.down, problem: true) }
        let (path, text) = Project.file(title: title, taken: Set(projectList.map(\.path)).union(HubPaths.archived(Project.folder)))
        enqueue { [self] in
            do {
                try await client.send(.createFile(path: path, text: text, by: "me"))
                remember(.archive([path]), "create the project \(title)")
                add(Project(MarkdownFile(text), path: path))
                openItem(path)
            } catch { say("\(error)", problem: true) }
            await reloadNow()
        }
    }

    /// Issues follow a milestone to its new name, and lose one that's gone.
    func setMilestones(_ p: Project, renamed: (String, String?)? = nil, _ title: String, _ change: @escaping ([Milestone]) -> [Milestone]) {
        edit(p.path, title) { [self] text in
            let also = renamed.map { r in issues.filter { $0.project == p.name && $0.milestone == r.0 }.map { (seen: $0, change: IssueChange.milestone(r.1)) } } ?? []
            return (["milestones": .list(change(Project(MarkdownFile(text), path: p.path).milestones).map(\.line))], also)
        }
    }

    /// Opens the page's description, or keeps it in step with the file.
    func followPlan() {
        guard page == .project || page == .cycle, let path = viewPath, let file = (try? index?.text(path)).flatMap(\.self) else { leavePlan(); plan = nil; return }
        guard let old = plan, old.path == path else { leavePlan(); plan = unsavedPlans.removeValue(forKey: path) ?? PlanDoc(path, file); return }
        if !old.isDirty, file != old.base { old.base = file; old.text = PlanDoc.words(file) }
    }
    /// Words that can't be saved yet are kept until they can.
    private func leavePlan() {
        guard let plan, plan.isDirty else { return }
        unsavedPlans[plan.path] = plan
        savePlan(plan)
    }
    func typedPlan(_ doc: PlanDoc? = nil) {
        guard let plan = doc ?? plan, plan.isDirty else { return }
        plan.timer?.cancel()
        plan.timer = Task { try? await Task.sleep(for: .milliseconds(800)); if !Task.isCancelled { savePlan(plan) } }
    }
    func savePlan(_ doc: PlanDoc? = nil) {
        guard let doc = doc ?? plan, doc.isDirty else { return }
        doc.timer?.cancel()
        guard helperIsUp else { return }
        enqueue { [self] in
            guard doc.isDirty else { return }
            var problems: [String] = []
            let sent = doc.text, words = sent.trimmingCharacters(in: .newlines)
            let (results, error) = await send([Edit(path: doc.path, base: doc.base, body: words.isEmpty ? "\n" : "\n" + words + "\n")], &problems)
            switch results.first {
            case .saved(_, _, let after): doc.base = after; if doc.text == sent, sent != words { doc.text = words }; remember(results, "description", joining: true); if !doc.isDirty { unsavedPlans[doc.path] = nil }
            // Both versions are kept in files. Show the vault's.
            case .conflict: if let now = (try? String(contentsOf: HubPaths.vault.appending(path: doc.path), encoding: .utf8)) {
                let typed = doc.text != sent
                doc.base = now
                // What was typed since isn't in the copy, so it goes in a save of its own.
                if typed { typedPlan(doc) } else { doc.text = PlanDoc.words(now); unsavedPlans[doc.path] = nil }
            }
            default: break
            }
            if let error { problems.append("\(error)") }
            finish(problems)
            await reloadNow()
        }
    }

    // MARK: Settings and favourites

    func save(_ w: Workspace, from base: Workspace? = nil, renamed: [String: String], then: @escaping (Bool) -> Void) {
        guard helperIsUp else { return say(HubClient.down, problem: true) }
        enqueue { [self] in
            do {
                if case .edits(let done) = try await client.send(.settings(w, from: base ?? workspace, renamed: renamed, by: "me"), timeout: 120) { remember(done, "change the settings") }
                say("Settings saved"); then(true)
            } catch { say("\(error)", problem: true); then(false) }
            await reloadNow()
        }
    }

    /// What the favourite command would mark: the open issue, or the page, or the highlighted row.
    var favouriteTarget: String? {
        if let doc { return doc.path }
        switch page {
        case .view, .project, .cycle: return selection.isEmpty ? viewPath : cursor
        case .projects, .cycles: return itemCursor
        default: return cursor
        }
    }
    func toggleFavourite(_ path: String? = nil) {
        guard let path = path ?? favouriteTarget else { return say("Nothing to add to favourites") }
        let on = !workspace.favourites.contains(path)
        guard helperIsUp else { return say(HubClient.down, problem: true) }
        enqueue { [self] in
            do { if case .edits(let done) = try await client.send(.favourite(path: path, on: on)) { remember(done, on ? "add a favourite" : "remove a favourite") }; say(on ? "Added to favourites" : "Removed from favourites") } catch { say("\(error)", problem: true) }
            await reloadNow()
        }
    }
    /// The favourites that are still there.
    var favourites: [(path: String, title: String, symbol: String)] {
        workspace.favourites.compactMap { p in
            if let v = savedViews.first(where: { $0.path == p }) { return (p, v.name, v.symbol) }
            if let v = projectList.first(where: { $0.path == p }) { return (p, v.title, "square.on.square") }
            if let v = cycleList.first(where: { $0.path == p }) { return (p, "Cycle \(v.title)", "arrow.triangle.2.circlepath") }
            return issues.first { $0.path == p }.map { (p, $0.title, "smallcircle.filled.circle") }
        }
    }
    func openFavourite(_ path: String) {
        if path.hasPrefix(Project.folder) || path.hasPrefix(Cycle.folder) { return openItem(path) }
        if savedViews.contains(where: { $0.path == path }) { return go(.view, .all, view: path) }
        openIssue(path)
    }

    // MARK: Sub-issues and relations

    /// Joins issues to another one, or parts them, on both sides at once.
    func relate(_ targets: [Issue], _ how: Relation, _ other: Issue) {
        let targets = targets.filter { $0.path != other.path }
        guard !targets.isEmpty else { return }
        let off = targets.allSatisfy { $0.linked(how, in: issues).contains(other.id) }
        // Two issues are joined in one way at a time.
        func change(_ r: Relation, _ id: String) -> [IssueChange] { Relation.allCases.filter { $0 != r || off }.map { .unrelate($0, id) } + (off ? [] : [.relate(r, id)]) }
        make(targets.map { ($0, .many(change(how, other.id))) } + [(other, .many(targets.flatMap { change(how.other, $0.id) }))], off ? "unlink \(other.id)" : "link \(other.id)")
        say(off ? "\(other.id) isn’t linked any more" : "\(how.name) \(other.id)")
    }

    // MARK: Inbox

    var inboxUnread: Int { inbox.count(where: \.isUnread) }

    /// Reads what others did, away from the main thread, then works out the inbox.
    func readInbox() {
        inboxAsked += 1
        let mine = inboxAsked
        Task {
            let found = await Task.detached(priority: .utility) { Activity.byOthers(vault: HubPaths.vault) }.value
            guard mine == inboxAsked else { return }
            changesByOthers = found
            refreshInbox()
        }
    }
    /// Something in the inbox that isn't an issue, such as a project with two versions.
    private func stand(_ path: String) -> Issue? {
        guard !path.hasPrefix("Hub/Archive/") else { return nil }
        var i = Issue(id: path.hasPrefix(Project.folder) ? "Project" : path.hasPrefix(Cycle.folder) ? "Cycle" : path == Workspace.path ? "Settings" : "File", path: path)
        i.title = projectList.first { $0.path == path }?.title ?? cycleList.first { $0.path == path }?.title ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        return i
    }
    func openInbox(_ path: String) {
        if issues.contains(where: { $0.path == path }) { return openIssue(path) }
        if path == Workspace.path { return go(.settings, .all) }
        if projectList.contains(where: { $0.path == path }) || cycleList.contains(where: { $0.path == path }) || savedViews.contains(where: { $0.path == path }) { return openFavourite(path) }
        NSWorkspace.shared.activateFileViewerSelecting([HubPaths.vault.appending(path: path)])
    }
    func refreshInbox() {
        guard isLoaded else { return }
        let all = Inbox.items(issues, workspace, changes: changesByOthers, conflicts: conflictFiles, problems: problems, inboxState)
        let byPath = Dictionary(issues.map { ($0.path, $0) }) { a, _ in a }
        var rows: [InboxRow] = [], at: [String: Int] = [:]
        for item in all where item.snoozedTo == nil && !inboxState.cleared.contains(item.id) {
            // The copy kept from a clash belongs with the issue it came from.
            let path = item.path.replacing(#/ \(conflict [^)]*\)\.md$/#, with: ".md")
            guard let issue = byPath[path] ?? stand(path) else { continue }
            if let n = at[path] { rows[n].items.append(item) } else { at[path] = rows.count; rows.append(InboxRow(issue: issue, items: [item])) }
        }
        if rows != inbox { inbox = rows; if page == .inbox { show() } }
    }
    private func keepInbox(_ change: (inout InboxState) -> Void) {
        change(&inboxState)
        inboxState.prune(keeping: Set(Inbox.items(issues, workspace, changes: changesByOthers, conflicts: conflictFiles, problems: problems, inboxState).map(\.id)), paths: Set(issues.map(\.path)))
        refreshInbox()
        guard let json = try? JSONEncoder().encode(inboxState) else { return }
        let client = client, text = String(decoding: json, as: UTF8.self)
        enqueue { [self] in do { try await client.send(.setState(key: "inbox", value: text)) } catch { say("The inbox isn’t saved: \(error)", problem: true) } }
    }
    func mark(_ rows: [InboxRow], read: Bool) { let ids = rows.flatMap { $0.items.map(\.id) }; keepInbox { if read { $0.read.formUnion(ids) } else { $0.read.subtract(ids) } } }
    func clearInbox(_ rows: [InboxRow]) {
        let ids = rows.flatMap(\.items)
        keepInbox { s in s.cleared.formUnion(ids.map(\.id)); for i in ids where i.kind == .reminder { s.reminders[i.path] = nil } }
    }
    /// Hides a notification until then or, for an issue that has none here, puts one in the inbox then.
    func remind(_ targets: [Issue], _ when: Date?) {
        let rows = page == .inbox ? inbox.filter { r in targets.contains { $0.path == r.id } } : []
        keepInbox { s in
            if !rows.isEmpty, let when { for i in rows.flatMap(\.items) { s.snoozed[i.id] = when; s.read.remove(i.id) } } else { for t in targets { s.reminders[t.path] = when } }
        }
        say(when.map { "\(rows.isEmpty ? "You’ll be reminded" : "Snoozed until") \($0.formatted(.dateTime.weekday(.wide).day().month().hour().minute()))" } ?? "Reminder removed")
    }
    var inboxTargets: [InboxRow] { inbox.filter { r in targets.contains { $0.path == r.id } } }
}

// MARK: Pickers

extension Palette {
    static func cycle(_ m: TaskModel, _ t: [Issue]) -> Palette {
        Palette(what(t), "Add to cycle…") { q in
            var out = fits(q, "No cycle") ? [Item(id: "\u{0}none", title: "No cycle", icon: .symbol("minus"), check: check(t) { $0.cycle == nil }) { m.change(.cycle(nil), on: t) }] : []
            out += m.cyclesInOrder.filter { fits(q, $0.title + " " + CycleWords.phase($0, m.today)) }.map { c in Item(id: c.path, title: c.title, detail: "\(CycleWords.phase(c, m.today)), \(CycleWords.dates(c))", icon: .symbol("arrow.triangle.2.circlepath"), check: check(t) { $0.cycle == c.name }) { m.change(.cycle(c.name), on: t) } }
            return out
        }
    }
    static func milestone(_ m: TaskModel, _ t: [Issue]) -> Palette {
        let list = m.projectList.first { $0.name == t.first?.project }?.milestones ?? []
        return Palette(what(t), "Add to milestone…") { q in
            (fits(q, "No milestone") ? [Item(id: "\u{0}none", title: "No milestone", icon: .symbol("minus"), check: check(t) { $0.milestone == nil }) { m.change(.milestone(nil), on: t) }] : []) +
                list.filter { fits(q, $0.name) }.map { s in Item(id: s.name, title: s.name, detail: s.target.map { TaskModel.day($0.description) } ?? "", icon: .symbol("diamond"), check: check(t) { $0.milestone == s.name }) { m.change(.milestone(s.name), on: t) } }
        }
    }
    /// Finds an issue to join these to.
    private static func issue(_ m: TaskModel, _ title: String, _ placeholder: String, _ list: [Issue], first: [Item] = [], ticked: @escaping (Issue) -> Bool = { _ in false }, _ run: @escaping (Issue) -> Void) -> Palette {
        let list = list.sorted { (m.workspace.category($0.status).isClosed ? 1 : 0, $1.updated) < (m.workspace.category($1.status).isClosed ? 1 : 0, $0.updated) }
        return Palette(title, placeholder) { q in
            let id = q.trimmingCharacters(in: .whitespaces).uppercased(), exact = list.filter { $0.id == id || $0.id == "HUB-" + id }
            return first.filter { fits(q, $0.title) } + (exact + list.lazy.filter { i in !exact.contains { $0.path == i.path } && fits(q, i.title + " " + i.id) }.prefix(40)).map { i in
                Item(id: i.path, title: i.title, detail: i.id, icon: .status(m.workspace.status(i.status) ?? Status(name: i.status, category: .backlog)), check: ticked(i) ? .on : .off) { run(i) }
            }
        }
    }
    static func parent(_ m: TaskModel, _ t: [Issue]) -> Palette {
        let mine = Set(t.map(\.path)), open = m.issues.filter { i in !mine.contains(i.path) && !t.contains { Arrange.isUnder(i.id, $0.id, in: m.issues) } }
        let none = t.contains { $0.parent != nil } ? [Item(id: "\u{0}none", title: "No parent", icon: .symbol("minus")) { m.change(.parent(nil), on: t) }] : []
        return issue(m, what(t), "Make it a sub-issue of…", open, first: none, ticked: { i in t.allSatisfy { $0.parent == i.id } }) { m.change(.parent($0.id), on: t) }
    }
    static func relate(_ m: TaskModel, _ t: [Issue], _ how: Relation) -> Palette {
        let mine = Set(t.map(\.path)), now = t.map { Set($0.linked(how, in: m.issues)) }
        return issue(m, what(t), how == .blockedBy ? "Blocked by…" : how == .blocks ? "Blocking…" : "Related to…", m.issues.filter { !mine.contains($0.path) }, ticked: { i in now.allSatisfy { $0.contains(i.id) } }) { m.relate(t, how, $0) }
    }
    static func openProject(_ m: TaskModel) -> Palette {
        Palette("Projects", "Open a project…") { q in m.projectList.filter { fits(q, $0.title) }.map { p in Item(id: p.path, title: p.title, detail: p.status.rawValue, icon: .symbol("square.on.square")) { m.openItem(p.path) } } }
    }
    static func favourites(_ m: TaskModel) -> Palette {
        Palette("Favourites", "Open a favourite…") { q in m.favourites.filter { fits(q, $0.title) }.map { f in Item(id: f.path, title: f.title, icon: .symbol(f.symbol)) { m.openFavourite(f.path) } } }
    }
    static func remind(_ m: TaskModel, _ t: [Issue]) -> Palette {
        let has = t.contains { m.inboxState.reminders[$0.path] != nil }, today = Day(), cal = Calendar.current
        func morning(_ d: Day) -> Date { cal.date(bySettingHour: 9, minute: 0, second: 0, of: d.date)! }
        return Palette(what(t), m.page == .inbox ? "Snooze until… try Friday or in 2 weeks" : "Remind me… try Friday or in 2 weeks") { q in
            @MainActor func item(_ name: String, _ d: Date?) -> Item { Item(id: name, title: name, detail: d.map { $0.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute()) } ?? "", icon: .symbol(d == nil ? "bell.slash" : "bell")) { m.remind(t, d) } }
            let typed = q.trimmingCharacters(in: .whitespaces)
            if !typed.isEmpty, let d = QuickAdd.date(typed, today: today), morning(d) > .now { return [item(typed.capitalized, morning(d))] }
            let toMonday = (2 - today.weekday + 7) % 7
            let usual: [(String, Date?)] = [("In one hour", .now + 3600), ("Tomorrow", morning(today.adding(1))), ("Next Monday", morning(today.adding(toMonday == 0 ? 7 : toMonday))), ("In one month", morning(today.adding(30)))] + (has ? [("Remove the reminder", nil)] : [])
            return usual.filter { fits(typed, $0.0) }.map(item)
        }
    }

    /// A box for a name, with one row that saves it.
    static func name(_ title: String, _ placeholder: String, _ now: String = "", _ says: @escaping (String) -> String, symbol: String, _ save: @escaping (String) -> Void) -> Palette {
        Palette(title, placeholder, query: now) { q in
            let name = q.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? [] : [Item(id: "save", title: says(name), keys: "↩", icon: .symbol(symbol)) { save(name) }]
        }
    }
    /// A box for a day, or none.
    static func day(_ title: String, _ placeholder: String, _ now: Day?, _ save: @escaping (Day?) -> Void) -> Palette {
        let today = Day()
        return Palette(title, placeholder) { q in
            @MainActor func item(_ name: String, _ d: Day?) -> Item { Item(id: name, title: name, detail: d.map { TaskModel.day($0.description) } ?? "", icon: .symbol(d == nil ? "calendar.badge.minus" : "calendar"), check: d == now ? .on : .off) { save(d) } }
            let typed = q.trimmingCharacters(in: .whitespaces)
            if !typed.isEmpty, let d = QuickAdd.date(typed, today: today) { return [item(typed.capitalized, d)] }
            return ([("No date", nil), ("Today", today), ("In two weeks", today.adding(14)), ("In one month", today.adding(30)), ("In three months", today.adding(91))] as [(String, Day?)]).filter { fits(typed, $0.0) }.map(item)
        }
    }
    static func newProject(_ m: TaskModel) -> Palette { name("New project", "Name this project", "", { "Create “\($0)”" }, symbol: "square.on.square") { m.newProject($0) } }
    static func renameProject(_ m: TaskModel, _ p: Project) -> Palette { name("Rename project", "Project name", p.title, { "Rename to “\($0)”" }, symbol: "pencil") { m.edit(p.path, ["title": .string($0)], "rename \(p.title)") } }
    static func projectStatus(_ m: TaskModel, _ p: Project) -> Palette {
        Palette(p.title, "Change project status to…") { q in ProjectStatus.allCases.filter { fits(q, $0.rawValue) }.map { s in Item(id: s.rawValue, title: s.rawValue, icon: .symbol(s.symbol), check: p.status == s ? .on : .off) { m.edit(p.path, ["status": .string(s.rawValue)], "\(p.title) to \(s.rawValue)") } } }
    }
    static func projectDay(_ m: TaskModel, _ p: Project, _ key: String) -> Palette {
        day(p.title, key == "start" ? "Start date: try Monday or 8/1" : "Target date: try Friday or 8/1", key == "start" ? p.start : p.target) { d in m.edit(p.path, [key: d.map { .plain($0.description) } ?? .empty], "\(key) date of \(p.title)") }
    }
    static func newMilestone(_ m: TaskModel, _ p: Project) -> Palette {
        name(p.title, "Name this milestone", "", { "Add “\($0)”" }, symbol: "diamond") { n in
            if p.milestones.contains(where: { $0.name == n }) { return m.say("There’s already a milestone called “\(n)”") }
            m.setMilestones(p, "add the milestone \(n)") { $0 + [Milestone(n)] }
        }
    }
    static func renameMilestone(_ m: TaskModel, _ p: Project, _ s: Milestone) -> Palette {
        name(p.title, "Milestone name", s.name, { "Rename to “\($0)”" }, symbol: "pencil") { n in
            guard n != s.name else { return }
            if p.milestones.contains(where: { $0.name == n }) { return m.say("There’s already a milestone called “\(n)”") }
            m.setMilestones(p, renamed: (s.name, n), "rename the milestone \(s.name)") { $0.map { $0.name == s.name ? Milestone(n, target: $0.target) : $0 } }
        }
    }
    static func milestoneDay(_ m: TaskModel, _ p: Project, _ s: Milestone) -> Palette {
        day(s.name, "Target date: try Friday or 8/1", s.target) { d in m.setMilestones(p, "date of \(s.name)") { $0.map { $0.name == s.name ? Milestone(s.name, target: d) : $0 } } }
    }
}

extension ProjectStatus {
    var symbol: String { switch self { case .backlog: "circle.dotted"; case .planned: "circle"; case .started: "circle.lefthalf.filled"; case .completed: "checkmark.circle.fill"; case .canceled: "xmark.circle.fill" } }
    var color: Color { switch self { case .backlog, .canceled: .hub.faint; case .planned: .hub.dim; case .started: .hub.blue; case .completed: .hub.green } }
}

enum CycleWords {
    static func phase(_ c: Cycle, _ today: Day) -> String { switch c.phase(today) { case .current: "Current"; case .upcoming: "Upcoming"; case .past: "Past" } }
    static func dates(_ c: Cycle) -> String { "\(c.start.date.formatted(.dateTime.day().month(.abbreviated))) – \(c.end.date.formatted(.dateTime.day().month(.abbreviated)))" }
}
