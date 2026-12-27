import AppKit
import HubCore
import notify
import Observation
import SwiftUI

enum Page: String, CaseIterable, Codable { case inbox, mine, all, view, projects, project, cycles, cycle, drafts, settings
    var title: String { switch self { case .mine: "My Issues"; case .all: "All Issues"; default: rawValue.capitalized } }
    /// Shows issues in the list or board, with filters. The rest are pages of their own.
    var isIssues: Bool { [.mine, .all, .view, .project, .cycle].contains(self) }
    /// Is about one file, so it needs to know which.
    var isOfFile: Bool { [.view, .project, .cycle].contains(self) }
}

enum Row: Equatable {
    /// `key` is the group's own id, after its parent's if it's a group within a group.
    case group(IssueGroup, key: String, count: Int, collapsed: Bool)
    case issue(Issue)
    var id: String { switch self { case .group(_, let key, _, _): "group:" + key; case .issue(let i): i.path } }
    var issue: Issue? { if case .issue(let i) = self { i } else { nil } }
}

struct Toast: Equatable { var text: String, isProblem = false, open: String?, id = UUID() }

/// A change that can be made, and so taken back.
enum Act { case edits([EditResult]), archive([String]), restore([(from: String, to: String)]), keepDraft(Draft), dropDraft(Draft) }

/// What the task window shows. Reads the index directly; every change goes to `hubd`, shown at once and put back if it fails.
@Observable final class TaskModel {
    private(set) var page = Page.all
    private(set) var tab = TaskTab.active
    /// The filter and display on screen, and for a saved view what its file says.
    var settings = ViewSettings()
    var base = ViewSettings()
    private(set) var viewPath: String?
    private(set) var savedViews: [SavedView] = []
    /// What each page was last set to.
    @ObservationIgnored var kept: [String: ViewSettings] = [:]
    /// What each saved view's file said when its settings were kept.
    @ObservationIgnored var keptBase: [String: ViewSettings] = [:]
    /// The board, if that's what is showing. Otherwise the list's rows are in `rows`.
    private(set) var board: Board?
    @ObservationIgnored private(set) var sections: [IssueSection] = []
    /// The issues on screen, in order.
    private(set) var visible: [Issue] = []
    private(set) var context = IssueContext([], workspace: Workspace())
    private(set) var cycles: [String] = []
    var showsDisplay = false { didSet { displayRow = 0 } }
    var displayRow = 0
    /// Stops a drag, if there is one.
    @ObservationIgnored var cancelDrag: (() -> Bool)?
    private(set) var issues: [Issue] = []
    /// How many open issues are mine, for the sidebar.
    private(set) var mineOpen = 0
    @ObservationIgnored let shell = Shell()
    @ObservationIgnored private(set) lazy var reading = ReadingModel(self)
    /// Goes up each time the index is read.
    private(set) var reads = 0
    private(set) var workspace = Workspace()
    private(set) var projects: [String: String] = [:]
    private(set) var projectList: [Project] = []
    private(set) var cycleList: [Cycle] = []
    /// The highlighted project or cycle in their lists.
    var itemCursor: String?
    /// The description of the project or cycle that's open.
    var plan: PlanDoc?
    @ObservationIgnored var unsavedPlans: [String: PlanDoc] = [:]
    var inbox: [InboxRow] = []
    @ObservationIgnored var inboxState = InboxState()
    @ObservationIgnored var changesByOthers: [String: Activity] = [:]
    @ObservationIgnored var inboxAsked = 0
    /// What's being looked for in this view, or nil if the box is closed.
    var find: String? { didSet { if find != oldValue { show() } } }
    var findAsked = 0
    /// What needs fixing in a file, by path.
    private(set) var problems: [String: String] = [:]
    private(set) var rows: [Row] = []
    private(set) var isLoaded = false
    private(set) var helperIsUp = true
    /// The highlighted issue and the ticked ones, by path, because two files can claim one ID.
    var cursor: String?
    var selection: Set<String> = []
    var palette: Palette? { didSet { if palette == nil, oldValue != nil { paletteClosed?() } else if palette != nil, oldValue == nil { paletteOpens?() } } }
    @ObservationIgnored var paletteOpens: (() -> Void)?
    @ObservationIgnored var paletteClosed: (() -> Void)?
    /// Gives the keyboard to the list, or to nothing.
    @ObservationIgnored var focusList: (() -> Void)?
    @ObservationIgnored var blur: (() -> Void)?
    /// The text box that should have the keyboard next, and what was typed before it could take it.
    var focus: String? { didSet { early = "" } }
    @ObservationIgnored var early = ""
    /// The issue that's open over the list, and the dialog for a new one.
    var doc: IssueDoc?
    var composer: Composer?
    /// When the preview was opened.
    var peeksSince: Double?
    @ObservationIgnored var unsaved: [String: IssueDoc] = [:]
    private(set) var templates: [Template] = []
    private(set) var conflictFiles: [Note] = []
    private(set) var drafts: [Draft] = []
    var draftCursor: String?
    @ObservationIgnored private var unsent: [String: String?] = [:]
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored var placeCaret: (() -> Void)?
    var showsHelp = false
    private(set) var toast: Toast?
    private(set) var collapsed: Set<String> = []

    @ObservationIgnored let client = HubClient()
    @ObservationIgnored private(set) var index: HubIndex?
    @ObservationIgnored private var saved: [Issue] = []
    @ObservationIgnored private var pending: [(id: UUID, changes: [String: IssueChange])] = []
    /// Changes that are finished but not read back yet. They stay on screen until they are, so an old value never flashes back.
    @ObservationIgnored var landed: Set<UUID> = []
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var undos: [Step] = []
    @ObservationIgnored private var redos: [Step] = []
    @ObservationIgnored private var asked = 0
    @ObservationIgnored private var token: Int32 = 0
    @ObservationIgnored private let queue = DispatchQueue(label: "hub.read", qos: .userInitiated)
    private struct Step { var title: String, act: Act, failedBefore = false }

    // MARK: Reading

    func start() {
        readLocal()
        notify_register_dispatch(Engine.changed, &token, .main) { [weak self] _ in MainActor.assumeIsolated { self?.reload() } }
        reload()
        checkHelper()
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkHelper() } }.tolerance = 5
    }

    private func checkHelper() {
        Task {
            let up = await Helper.ensure(client, binary: Bundle.main.bundleURL.appending(path: "Contents/Helpers/hubd"), mayStart: ProcessInfo.processInfo.environment["HUB_START_HELPER"] != "0")
            if up != helperIsUp { helperIsUp = up }
            if up, !isLoaded { reload() }
            if up, !hasLocal { readLocal() }
            if up { saveLeftovers(); savePlan(); for d in unsavedPlans.values { savePlan(d) }; reading.saveNotes() }
            refreshInbox()
        }
    }

    @ObservationIgnored private var hasLocal = false
    private func readLocal() {
        guard let local = try? LocalStore(reading: HubPaths.local), let found = try? local.drafts() else { return }
        hasLocal = true
        drafts = drafts + found.filter { f in !drafts.contains { $0.id == f.id } && unsent[f.id] == nil }
        if let json = try? local.state("ui:inbox"), let s = try? JSONDecoder().decode(InboxState.self, from: Data(json.utf8)) { inboxState = s }
        if !isLoaded, let view = try? local.state("ui:view")?.split(separator: " ", maxSplits: 2).map(String.init), view.count >= 2 {
            page = Page(rawValue: view[0]) ?? page
            tab = TaskTab(rawValue: view[1]) ?? tab
            viewPath = page.isOfFile && view.count == 3 && !view[2].isEmpty ? view[2] : nil
            if page.isOfFile, viewPath == nil { page = .all }
            for p in [Page.mine, .all] { if let json = try? local.state("ui:settings:" + p.rawValue), let s = try? JSONDecoder().decode(ViewSettings.self, from: Data(json.utf8)) { kept[p.rawValue] = s } }
            settings = kept[pageKey] ?? .init()
        }
    }

    func reload() {
        asked += 1
        let mine = asked, old = index
        queue.async {
            // Opened afresh each time, because hubd replaces a deleted index with a new file.
            let index = (try? HubIndex(reading: HubPaths.index, vault: HubPaths.vault)) ?? old
            let read = Result { () throws -> ([Issue], Workspace, [String: String], [String: String], [Template], [Note], [SavedView], [Project], [Cycle]) in
                guard let index else { throw HubError("The index isn’t ready yet") }
                return (try index.issues(), try index.workspace(), [:], Dictionary(try index.problems().map { ($0.note.path, $0.reason) }) { "\($0). \($1)" }, try index.templates(), try index.notes([.conflict]), try index.views(), try index.projects(), try index.cycles())
            }
            DispatchQueue.main.async {
                self.index = index
                // Only the newest read counts, so an older one can't bring back a value that was just replaced.
                guard mine == self.asked else { return }
                defer { let all = self.readers; self.readers = []; for r in all { r.resume() } }
                switch read {
                case .success(let (issues, workspace, _, problems, templates, conflicts, views, projects, cycles)):
                    (self.saved, self.workspace, self.isLoaded) = (issues, workspace, true)
                    if projects != self.projectList { self.projectList = projects; self.projects = Dictionary(projects.map { ($0.name, $0.title) }) { a, _ in a } }
                    if problems != self.problems { self.problems = problems }
                    if templates != self.templates { self.templates = templates }
                    if conflicts != self.conflictFiles { self.conflictFiles = conflicts }
                    if cycles != self.cycleList { self.cycleList = cycles; self.cycles = cycles.map(\.name) }
                    self.follow(views)
                    self.pending.removeAll { self.landed.contains($0.id) }
                    self.landed = []
                    self.show()
                    self.followOpen()
                    self.followPlan()
                    self.readInbox()
                    self.reads += 1
                    self.reading.reload()
                case .failure(let error):
                    if index != nil { self.say("Couldn’t read the index: \(error)", problem: true) }
                }
            }
        }
    }

    @ObservationIgnored private var readers: [CheckedContinuation<Void, Never>] = []
    /// Reloads and waits for it, so the next job in the queue starts from what this one left.
    func reloadNow() async { await withCheckedContinuation { readers.append($0); reload() } }

    /// Works out the rows from what's saved plus the changes still on their way.
    func show() {
        var now = saved
        if !pending.isEmpty {
            for i in now.indices { for p in pending { if let c = p.changes[now[i].path] { now[i] = c.applied(to: now[i]) } } }
        }
        issues = now
        mineOpen = now.count { $0.assignee?.lowercased() == "me" && !workspace.category($0.status).isClosed }
        let name = viewPath.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
        let shown = page == .mine ? now.filter { $0.assignee?.lowercased() == "me" } : !page.isIssues ? [] : page == .project ? now.filter { $0.project == name } : page == .cycle ? now.filter { $0.cycle == name } : now
        let was = visible.firstIndex { $0.path == cursor }
        var next: [Row] = []
        let c = IssueContext(now, workspace: workspace, projects: projects, cycles: cycles), d = settings.display, on = page == .view ? .all : tab, words = (find ?? "").split(separator: " ")
        context = c
        var found = Arrange.filtered(shown, settings, tab: on, c)
        if !words.isEmpty { found = found.filter { i in words.allSatisfy { i.title.localizedStandardContains($0) || i.id.localizedStandardContains($0) } } }
        if d.isBoard, page.isIssues {
            let new = Arrange.board(found, d, tab: on, c)
            if new != board { board = new }
            visible = new.cells.flatMap { $0.flatMap(\.self) }
        } else {
            if board != nil { board = nil }
            sections = !page.isIssues ? [] : Arrange.sections(found, d, tab: on, c)
            for s in sections {
                let shut = collapsed.contains(s.id)
                if d.group != .none { next.append(.group(s.group, key: s.id, count: s.issues.count, collapsed: shut)) }
                if shut { continue }
                if s.subs.isEmpty { next += s.issues.map(Row.issue) }
                for sub in s.subs {
                    let key = s.id + "/" + sub.id, shut = collapsed.contains(key)
                    next.append(.group(sub.group, key: key, count: sub.issues.count, collapsed: shut))
                    if !shut { next += sub.issues.map(Row.issue) }
                }
            }
            visible = page == .inbox ? inbox.map { r in now.first { $0.path == r.id } ?? r.issue } : next.compactMap(\.issue)
        }
        if next != rows { rows = next }
        let order = visible, visible = Set(order.map(\.path))
        if !selection.isSubset(of: visible) { selection.formIntersection(visible) }
        // If the highlighted issue left the list, the one that took its place is highlighted.
        if cursor.map({ !visible.contains($0) }) ?? true {
            cursor = order.isEmpty ? nil : order[min(was ?? 0, order.count - 1)].path
        }
    }

    /// Keeps the open issue in step with its file.
    private func followOpen() {
        guard let doc else { return }
        guard let issue = issues.first(where: { $0.path == doc.path }) else {
            // Its words are saved beside where it was, and the page closes once they are.
            if doc.needsSaving { return save(doc) }
            closeIssue()
            return say("The issue you had open was moved or removed")
        }
        doc.issue = issue
        guard !doc.isSaving else { return }
        let old = doc.base
        doc.follow((try? index?.text(doc.path)).flatMap(\.self))
        checkEdit(doc)
        if doc.base != old || doc.activity.isEmpty { readActivity(doc) }
    }

    /// So a view that was just saved can open before it's read back.
    func add(_ p: Project) { if !projectList.contains(where: { $0.path == p.path }) { projectList.append(p); projects[p.name] = p.title } }
    func add(_ view: SavedView) { if !savedViews.contains(where: { $0.path == view.path }) { savedViews.append(view) } }

    /// Keeps the open view in step with its file, unless its settings were changed here and not saved.
    private func follow(_ views: [SavedView]) {
        if views != savedViews { savedViews = views }
        guard let viewPath else { return }
        if page == .project, project == nil { go(.projects, .all); return say("That project was archived or removed") }
        if page == .cycle, cycle == nil { go(.cycles, .all); return say("That cycle was archived or removed") }
        guard page == .view else { return }
        guard let now = savedView else {
            (kept[viewPath], keptBase[viewPath]) = (nil, nil)
            go(.all, .all)
            return say("That view was archived or removed")
        }
        guard !now.isUnread else { return }
        let was = settings
        (settings, base) = SavedView.rebase(settings, from: base, onto: now.settings)
        // A filter box points at a place in the filter, which may hold something else now.
        if settings != was, palette?.isFilter == true { palette = nil; say("This view was changed in Obsidian") }
    }

    // MARK: Moving about

    func go(_ page: Page, _ tab: TaskTab, view: String? = nil) {
        closeIssue()
        peeksSince = nil
        showsDisplay = false
        find = nil
        guard page != self.page || tab != self.tab || view != viewPath else { return }
        (kept[pageKey], keptBase[pageKey]) = (settings, base)
        (self.page, self.tab, viewPath, selection, cursor) = (page, tab, view, [], nil)
        base = savedView?.settings ?? .init()
        settings = kept[pageKey] ?? base
        if let old = keptBase[pageKey], let now = savedView {
            if now.isUnread { base = old } else { (settings, base) = SavedView.rebase(settings, from: old, onto: now.settings) }
        }
        if page == .drafts { draftCursor = drafts.first?.id }
        if !items.contains(itemCursor ?? "") { itemCursor = items.first }
        show()
        followPlan()
        focusList?()
        rememberPlace()
    }

    /// Kept in local.sqlite. If the helper is down the place just isn't remembered.
    private func rememberPlace() {
        guard !SelfTest.asked else { return }
        let (client, value) = (client, "\(page.rawValue) \(tab.rawValue) \(viewPath ?? "")")
        Task.detached { _ = try? client.call(.setState(key: "view", value: value)) }
    }

    func toggle(group: String) {
        if collapsed.remove(group) == nil { collapsed.insert(group) }
        show()
    }

    /// What a page's settings are kept under.
    var pageKey: String { viewPath ?? page.rawValue }
    var savedView: SavedView? { viewPath.flatMap { p in savedViews.first { $0.path == p } } }
    var title: String { page == .view ? savedView?.name ?? "View" : project?.title ?? cycle.map { "Cycle \($0.title)" } ?? page.title }

    var current: Issue? { shell.space != .tasks ? composer?.issue : composer?.issue ?? (doc?.path ?? cursor).flatMap { c in issues.first { $0.path == c } ?? (page == .inbox ? visible.first { $0.path == c } : nil) } }
    /// The ticked issues, or the highlighted one if none are ticked.
    var targets: [Issue] { shell.space != .tasks && composer == nil ? [] : selection.isEmpty || doc != nil || composer != nil ? current.map { [$0] } ?? [] : visible.filter { selection.contains($0.path) } }

    private func move(_ by: Int, extending: Bool = false) {
        if page == .drafts, doc == nil {
            guard !drafts.isEmpty else { return }
            let at = drafts.firstIndex { $0.id == draftCursor }
            draftCursor = drafts[at.map { min(max($0 + by, 0), drafts.count - 1) } ?? 0].id
            return
        }
        if !items.isEmpty, doc == nil {
            itemCursor = items[items.firstIndex(of: itemCursor ?? "").map { min(max($0 + by, 0), items.count - 1) } ?? 0]
            return
        }
        // On a board, up and down stay in the column.
        let list = doc == nil ? board.flatMap { b in cursor.flatMap(b.find).map { b.cells[$0.column].flatMap(\.self) } } ?? visible : visible
        // From an open issue, on to the next one. If it has left the list, the one in its place is next.
        if let doc {
            let to = list.firstIndex { $0.path == doc.path }.map { $0 + by } ?? list.firstIndex { $0.path == cursor }.map { by > 0 ? $0 : $0 - 1 }
            if let to, list.indices.contains(to) { openIssue(list[to].path) }
            return
        }
        guard !list.isEmpty else { return }
        guard let at = list.firstIndex(where: { $0.path == cursor }) else { cursor = list[0].path; return }
        let to = min(max(at + by, 0), list.count - 1)
        if extending {
            if to != at, selection.contains(list[to].path), selection.contains(list[at].path) { selection.remove(list[at].path) } else { selection.formUnion([list[at].path, list[to].path]) }
        }
        cursor = list[to].path
    }

    func select(through path: String) {
        let list = visible.map(\.path)
        guard let to = list.firstIndex(of: path) else { return }
        let from = cursor.flatMap(list.firstIndex) ?? to
        selection.formUnion(list[min(from, to)...max(from, to)])
        cursor = path
    }

    func reveal(_ issue: Issue) {
        if !visible.contains(where: { $0.path == issue.path }) {
            collapsed = []
            find = nil
            go(.all, .all)
            show()
        }
        cursor = issue.path
        openIssue(issue.path)
    }

    // MARK: Commands

    /// Left or right on a board: the card nearest in height in the next column that has any.
    private func across(_ by: Int) {
        guard let b = board, let at = cursor.flatMap(b.find) else { return }
        var c = at.column + by
        while b.columns.indices.contains(c) {
            let lanes = b.lanes.indices.sorted { abs($0 - at.lane) < abs($1 - at.lane) }
            if let l = lanes.first(where: { !b.cells[c][$0].isEmpty }) { cursor = b.cells[c][l][min(at.at, b.cells[c][l].count - 1)].path; return }
            c += by
        }
    }

    func perform(_ command: Command) {
        // The dialog is in front, so only what applies to it counts.
        if composer != nil, !command.worksInComposer { return }
        if composer == nil {
            switch command {
            case .goToday: return enter(.today)
            case .goReading: if shell.space == .reading, reading.open == nil { reading.go(.inbox) }; return enter(.reading)
            case .goReview: enter(.reading); return reading.go(.review)
            case .saveArticle: palette = .saveArticle(self); return
            default: break
            }
            if shell.space != .tasks { if !command.worksAnywhere { return }; if command.group == .go || command == .settings { enter(.tasks) } }
        }
        if doc != nil, command.isForLists { return }
        if page == .drafts, doc == nil, composer == nil {
            let draft = drafts.first { $0.id == draftCursor }
            if command == .open { return draft.map(resume) ?? () }
            if command == .archive { return draft.map(discard) ?? () }
            if command.group == .view { return }
        }
        if page == .projects || page == .cycles, doc == nil, composer == nil {
            let project = projectInHand
            switch command {
            case .open: return itemCursor.map(openItem) ?? ()
            case .status: return project.map { palette = .projectStatus(self, $0) } ?? ()
            case .due: return project.map { palette = .projectDay(self, $0, "target") } ?? ()
            case .rename: return project.map { palette = .renameProject(self, $0) } ?? ()
            case .archive: return project.map { archive([$0.path], named: "the project \($0.title)") } ?? say("Lantern looks after cycles by itself")
            default: if command.group == .view { return }
            }
        }
        if command.group == .view, !page.isIssues, command != .goView { return }
        if page == .inbox, doc == nil, composer == nil, command.needsIssue, ![.open, .markRead, .clearOne].contains(command), targets.contains(where: { t in !issues.contains { $0.path == t.path } }) { return say("That isn’t an issue. Press Return to open it") }
        if command.needsIssue, targets.isEmpty { return say("No issue is highlighted") }
        let targets = targets
        switch command {
        case .menu: palette = .commands(self)
        case .search: palette = .search(self)
        case .help: showsHelp = true
        case .sidebar: withAnimation(.easeOut(duration: 0.16)) { shell.showsSidebar.toggle() }
        case .undo: step(back: true)
        case .redo: step(back: false)
        case .down: move(1)
        case .up: move(-1)
        case .extendDown: move(1, extending: true)
        case .extendUp: move(-1, extending: true)
        case .left: across(-1)
        case .right: across(1)
        case .moveUp: reorder { at, _ in max(at - 1, 0) }
        case .moveDown: reorder { min($0 + 1, $1) }
        case .moveTop: reorder { _, _ in 0 }
        case .moveBottom: reorder { $1 }
        case .filter: palette = .filterFields(self)
        case .clearLastFilter: if let last = settings.filter.last { set { $0.filter.put(nil, at: last) } } else { say("No filters to clear") }
        case .clearFilters: if settings.filter.of.isEmpty { say("No filters to clear") } else { set { $0.filter = .init() } }
        case .display: showsDisplay.toggle()
        case .layout: set { $0.display.isBoard.toggle() }
        case .saveView: if savedView != nil { saveView() } else { palette = .nameView(self) }
        case .saveViewAs: palette = .nameView(self)
        case .renameView: if let v = savedView { palette = .renameView(self, v) } else { say("Open a saved view first") }
        case .archiveView: if let v = savedView { archive([v.path], named: "the view \(v.name)") } else { say("Open a saved view first") }
        case .goView: if savedViews.isEmpty { say("No saved views yet. Set up a filter, then choose “Save view”.") } else { palette = .views(self) }
        case .top: cursor = visible.first?.path
        case .bottom: cursor = visible.last?.path
        case .select: if let c = cursor, selection.remove(c) == nil { selection.insert(c) }
        case .selectAll: selection = Set(visible.map(\.path))
        case .clear: if peeksSince != nil { peeksSince = nil } else if showsDisplay { showsDisplay = false } else if doc != nil { closeIssue() } else if find != nil { closeFind() } else { selection = [] }
        case .newIssue: compose()
        case .newFromTemplate:
            if templates.isEmpty { say("No templates yet. Use “Save as template” in the command menu to make one.") } else { palette = .templates(self) }
        case .saveTemplate: if let one = current { palette = .saveTemplate(self, one) }
        case .submit: submit()
        case .submitMore: if let c = composer { c.makesMore = true; submit() }
        case .open: if let one = current { if page == .inbox { mark(inboxTargets, read: true); openInbox(one.path) } else { openIssue(one.path) } }
        case .find: find = find ?? ""; findAsked += 1
        case .cycle: if cycleList.isEmpty { say("No cycles yet. Turn them on in Settings.") } else { palette = .cycle(self, targets) }
        case .milestone:
            let on = Set(targets.map(\.project))
            if on.count == 1, let p = projectList.first(where: { $0.name == on.first! }), !p.milestones.isEmpty { palette = .milestone(self, targets) } else { say(on.count > 1 ? "Choose issues from one project" : on == [nil] ? "Add it to a project first" : "That project has no milestones") }
        case .newSubIssue: if composer == nil, let one = current { compose(under: one) }
        case .parent: palette = .parent(self, targets)
        case .removeParent: if targets.allSatisfy({ $0.parent == nil }) { say("It has no parent") } else { change(.parent(nil), on: targets) }
        case .blocked: palette = .relate(self, targets, .blockedBy)
        case .blocking: palette = .relate(self, targets, .blocks)
        case .related: palette = .relate(self, targets, .related)
        case .remind: palette = .remind(self, targets)
        case .markRead: if page == .inbox { let r = inboxTargets; mark(r, read: r.contains(where: \.isUnread)) }
        case .readAll: if page == .inbox { mark(inbox, read: true) }
        case .clearOne: if page == .inbox { clearInbox(inboxTargets) }
        case .clearRead: if page == .inbox { clearInbox(inbox.filter { !$0.isUnread }) }
        case .favourite: toggleFavourite()
        case .newProject: palette = .newProject(self)
        case .projectStatus: if let p = projectInHand { palette = .projectStatus(self, p) } else { say("Open a project first") }
        case .projectStart: if let p = projectInHand { palette = .projectDay(self, p, "start") } else { say("Open a project first") }
        case .projectTarget: if let p = projectInHand { palette = .projectDay(self, p, "target") } else { say("Open a project first") }
        case .newMilestone: if let p = projectInHand { palette = .newMilestone(self, p) } else { say("Open a project first") }
        case .renameProject: if let p = projectInHand { palette = .renameProject(self, p) } else { say("Open a project first") }
        case .archiveProject: if let p = projectInHand { archive([p.path], named: "the project \(p.title)") } else { say("Open a project first") }
        case .goInbox: go(.inbox, tab)
        case .goProjects: go(.projects, .all)
        case .goCycles: go(.cycles, .all)
        case .goCurrentCycle: if let c = currentCycle { openItem(c.path) } else { say("There’s no current cycle") }
        case .openProject: if projectList.isEmpty { say("No projects yet") } else { palette = .openProject(self) }
        case .openFavourite: if favourites.isEmpty { say("No favourites yet. ⌥F adds what’s open.") } else { palette = .favourites(self) }
        case .settings: go(.settings, .all)
        case .edit: if let one = current { openIssue(one.path, focus: "body") }
        case .peek: if doc == nil { peeksSince = peeksSince == nil ? ProcessInfo.processInfo.systemUptime : nil }
        case .details: if doc != nil || page == .project || page == .cycle { withAnimation(.easeOut(duration: 0.16)) { shell.showsDetails.toggle() } }
        case .project: palette = .project(self, targets)
        case .archive: archive(targets.map(\.path), named: targets.count == 1 ? targets[0].id : "\(targets.count) issues")
        case .goDrafts: go(.drafts, tab)
        case .collapse:
            if let b = board { if let at = cursor.flatMap(b.find) { hide(column: b.columns[at.column]) } } else {
                let at = rows.firstIndex { $0.id == cursor } ?? min(1, rows.count)
                if case .group(_, let key, _, _)? = rows[..<at].last(where: { $0.issue == nil }) { toggle(group: key) }
            }
        case .status: palette = .status(self, targets)
        case .priority: palette = .priority(self, targets)
        case .assign: palette = .assign(self, targets)
        case .assignToMe: change(.assignee("me"), on: targets)
        case .addLabel: palette = .addLabel(self, targets)
        case .removeLabel:
            if targets.allSatisfy(\.labels.isEmpty) { say("No labels to remove") } else { palette = .removeLabel(self, targets) }
        case .estimate: palette = .estimate(self, targets)
        case .due: palette = .due(self, targets)
        case .removeDue: change(.due(nil), on: targets)
        case .rename: if doc != nil { focus = "title" } else if let one = current { palette = .rename(self, one) }
        case .copyID: copy(targets.map(\.id).joined(separator: ", "))
        case .copyTitle: copy(targets.map(\.title).joined(separator: "\n"))
        case .openInObsidian: if let one = current { open(one) }
        case .goMine: go(.mine, .active)
        case .goActive: go(.all, .active)
        case .goBacklog: go(.all, .backlog)
        case .goAll: go(.all, .all)
        case .goToday, .goReading, .goReview, .saveArticle: break
        }
    }

    /// To another part of Hub. What was open there is still open.
    func enter(_ space: Space) {
        guard space != shell.space else { return }
        (peeksSince, showsDisplay, focus) = (nil, false, nil)
        reading.saveNotes()
        blur?()
        shell.space = space
        focusList?()
    }
    /// Opens whatever this file is, in the part of Hub it belongs to.
    func openAny(_ path: String) {
        if path.hasPrefix(Article.folder) { return reading.read(path) }
        enter(.tasks)
        if path.hasPrefix(Project.folder) || path.hasPrefix(Cycle.folder) { openItem(path) } else { openIssue(path) }
    }

    func closeFind() { find = nil; focusList?() }

    private(set) var lastCopied: String?
    func copy(_ text: String) {
        lastCopied = text
        // A self-test leaves the real clipboard alone.
        if !SelfTest.asked { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
        say(text.count < 60 && !text.contains("\n") ? "Copied \(text)" : "Copied")
    }

    private func open(_ issue: Issue) { obsidian(issue.path) }
    func obsidian(_ path: String) {
        var url = URLComponents(string: "obsidian://open")!
        url.queryItems = [.init(name: "path", value: HubPaths.vault.appending(path: path).path)]
        guard !SelfTest.asked else { return }
        if let url = url.url, !NSWorkspace.shared.open(url) { say("Obsidian didn’t open", problem: true) }
    }

    func say(_ text: String, problem: Bool = false, open: String? = nil) {
        let new = Toast(text: text, isProblem: problem, open: open)
        toast = new
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        Task { try? await Task.sleep(for: .seconds(problem ? 8 : open != nil ? 5 : 2.5)); if toast?.id == new.id { toast = nil } }
    }

    // MARK: Changing

    private(set) var isBusy = false
    /// Nothing is on its way to a file or still to be read back.
    var isSettled: Bool { !isBusy && pending.isEmpty && unsent.isEmpty }
    /// One at a time and in order, so each change starts from the result of the one before.
    func enqueue(_ job: @escaping () async -> Void) {
        let before = work
        isBusy = true
        let mine = Task { await before?.value; await job() }
        work = mine
        Task { await mine.value; if work == mine { isBusy = false } }
    }

    /// Shows a change before it's in the file. Its id goes in `landed` once it is.
    func expect(_ id: UUID, _ path: String, _ change: IssueChange) { pending.append((id, [path: change])); show() }

    func change(_ change: IssueChange, on targets: [Issue]) {
        if let c = composer, targets.first?.path == Composer.path { c.issue = change.applied(to: c.issue); return }
        make(targets.map { ($0, change) }, change.name(targets.count == 1 ? targets[0].id : "\(targets.count) issues"))
    }
    /// Changes several issues, each in its own way, in one step.
    func make(_ changes: [(seen: Issue, change: IssueChange)], _ title: String) {
        let changes = changes.filter { $0.change.applied(to: $0.seen) != $0.seen }
        guard !changes.isEmpty else { return }
        guard helperIsUp else { return say(HubClient.down, problem: true) }
        let id = UUID()
        pending.append((id, Dictionary(changes.map { ($0.seen.path, $0.change) }) { $1 }))
        show()
        enqueue { [self] in
            var problems: [String] = []
            do {
                guard let index else { throw HubError("The index isn’t ready yet") }
                let prepared = try await Task.detached { try TaskEdits.prepare(changes, index: index) }.value
                problems = prepared.refused.map(\.reason)
                let (results, error) = await send(prepared.edits, &problems)
                let written = results.filter(\.wrote)
                if !written.isEmpty { remember(.edits(written), title) }
                if let error { throw error }
            } catch { problems.append("\(error)") }
            finish(problems)
            landed.insert(id)
            reload()
        }
    }

    func remember(_ act: Act, _ title: String) {
        undos.append(Step(title: title, act: act))
        if undos.count > 200 { undos.removeFirst() }
        redos = []
    }
    /// `joining` makes one step of saves that follow each other while someone types.
    func remember(_ results: [EditResult], _ title: String, joining: Bool = false) {
        let written = results.filter(\.wrote)
        guard !written.isEmpty else { return }
        if joining, written.count == 1, case .saved(let path, let before, let after) = written[0], let last = undos.last, last.title == title, case .edits(let old) = last.act, old.count == 1, case .saved(path, let first, before) = old[0] {
            undos.removeLast()
            return remember(.edits([.saved(path: path, before: first, after: after)]), title)
        }
        remember(.edits(written), title)
    }

    /// Does it, and returns what would take it back. If only part of it worked, that part and what went wrong.
    func run(_ act: Act) async throws -> (Act, String?) {
        switch act {
        case .edits: throw HubError("Edits are sent with send()")
        case .keepDraft(let d):
            let page = doc.flatMap { $0.path == d.commentPath ? $0 : nil }
            if drafts.contains(where: { $0.id == d.id && $0.json != d.json }) || page?.comment.isEmpty == false { throw HubError("You’ve started another draft there, so the old one wasn’t put back") }
            page?.comment = d.json
            keep(d.id, d.json, now: true)
            return (.dropDraft(d), nil)
        case .dropDraft(let d):
            if drafts.contains(where: { $0.id == d.id && $0.json != d.json }) { throw HubError("That draft has changed since, so it was left alone") }
            if let doc, doc.path == d.commentPath { doc.comment = "" }
            keep(d.id, nil, now: true); return (.keepDraft(d), nil)
        case .archive(let paths):
            guard case .paths(let moved) = try await client.send(.archive(paths, by: "me"), timeout: 60) else { throw HubError("hubd gave an answer that wasn’t expected") }
            let left = paths.count - moved.count
            return (.restore(zip(moved, paths).map { (from: $0, to: $1) }), left == 0 ? nil : "\(left) couldn’t be archived")
        case .restore(let list):
            var done: [String] = [], failed: [String] = []
            for (from, to) in list { do { try await client.send(.restore(from: from, to: to, by: "me")); done.append(to) } catch { failed.append("\(error)") } }
            if done.isEmpty, let first = failed.first { throw HubError(first) }
            return (.archive(done), failed.first)
        }
    }

    // MARK: Drafts

    var hasUnsentDrafts: Bool { !unsent.isEmpty }
    /// Keeps a draft, or drops it if `json` is nil. It's in the list at once and in local.sqlite shortly after.
    func keep(_ id: String, _ json: String?, now: Bool = false) {
        guard json != nil || drafts.contains(where: { $0.id == id }) || unsent[id] != nil else { return }
        if json == nil || json != drafts.first(where: { $0.id == id })?.json {
            drafts.removeAll { $0.id == id }
            if let json { drafts.insert(Draft(id: id, json: json, updated: .now), at: 0) }
            unsent[id] = .some(json)
            if !drafts.contains(where: { $0.id == draftCursor }) { draftCursor = drafts.first?.id }
        }
        if now { sendDrafts() } else { draftTimer?.cancel(); draftTimer = Task { try? await Task.sleep(for: .milliseconds(400)); if !Task.isCancelled { sendDrafts() } } }
    }
    @ObservationIgnored private var draftTimer: Task<Void, Never>?

    func sendDrafts() {
        draftTimer?.cancel()
        guard !unsent.isEmpty, sending == nil else { return }
        sending = Task {
            var failed: String?
            while failed == nil, let (id, json) = unsent.first {
                do {
                    try await client.send(json.map { .saveDraft(id: id, json: $0) } ?? .deleteDraft(id))
                    if unsent[id] == .some(json) { unsent[id] = nil }
                } catch { failed = "\(error)" }
            }
            sending = nil
            // They stay in memory, and are tried again every 15 seconds.
            if let failed { say("A draft isn’t saved yet. \(failed)", problem: true) }
        }
    }

    private func step(back: Bool) {
        guard helperIsUp else { return say(HubClient.down, problem: true) }
        enqueue { [self] in
            guard let step = back ? undos.popLast() : redos.popLast() else { return say(back ? "Nothing to undo" : "Nothing to redo") }
            var problems: [String] = []
            guard case .edits(let changed) = step.act else {
                do {
                    let (inverse, problem) = try await run(step.act), other = Step(title: step.title, act: inverse)
                    if back { redos.append(other) } else { undos.append(other) }
                    if let problem { say(problem, problem: true) } else { say((back ? "Undid: " : "Redid: ") + step.title) }
                } catch {
                    say("\(error)", problem: true)
                    if !step.failedBefore { let again = Step(title: step.title, act: step.act, failedBefore: true); if back { undos.append(again) } else { redos.append(again) } }
                }
                return await reloadNow()
            }
            let edits = await Task.detached { TaskEdits.undoing(changed) }.value
            let (results, error) = await send(edits, &problems)
            let written = results.filter { $0.wrote }
            let failed = results.filter { if case .failed = $0 { true } else { false } }.map(\.path)
            let reached = Set(results.map(\.path)).subtracting(failed)
            if !written.isEmpty { let other = Step(title: step.title, act: .edits(written)); if back { redos.append(other) } else { undos.append(other) } }
            // What couldn't be put back can be tried once more. After that it's dropped, so one bad file can't block everything before it.
            let left = changed.filter { !reached.contains($0.path) }
            if !left.isEmpty, error != nil || !step.failedBefore {
                let again = Step(title: step.title, act: .edits(left), failedBefore: error == nil)
                if back { undos.append(again) } else { redos.append(again) }
            }
            if let error { problems.append("\(error)") }
            if problems.isEmpty { say((back ? "Undid: " : "Redid: ") + step.title) }
            finish(problems)
            await reloadNow()
        }
    }

    /// Sends a few hundred at a time. If one lot fails, the ones already written are still known and can be undone.
    func send(_ edits: [Edit], _ problems: inout [String]) async -> ([EditResult], Error?) {
        var all: [EditResult] = []
        for start in stride(from: 0, to: edits.count, by: 200) {
            do {
                guard case .edits(let results) = try await client.send(.edit(Array(edits[start..<min(start + 200, edits.count)]), by: "me"), timeout: 60) else { throw HubError("hubd gave an answer that wasn’t expected") }
                all += results
            } catch { return (all, error) }
        }
        for r in all {
            switch r {
            case .saved: break
            case .conflict(let path, let copy): problems.append("\(((path as NSString).lastPathComponent as NSString).deletingPathExtension) was changed in Obsidian too. Both versions are kept. Yours is “\(((copy as NSString).lastPathComponent as NSString).deletingPathExtension)”")
            case .failed(_, let reason): problems.append(reason)
            }
        }
        return (all, nil)
    }

    func finish(_ problems: [String]) {
        guard let first = problems.first else { return }
        say(problems.count == 1 ? first : "\(first) (and \(problems.count - 1) more)", problem: true)
    }
}

extension EditResult {
    var wrote: Bool { if case .saved(_, let before, let after) = self { before != after } else { false } }
}

private extension IssueChange {
    func name(_ what: String) -> String {
        switch self {
        case .title: "rename \(what)"
        case .status(let v): "\(what) to \(v)"
        case .priority(let v): "\(what) to \(v.name)"
        case .estimate: "estimate for \(what)"
        case .assignee(let v): v == nil ? "unassign \(what)" : "assign \(what)"
        case .due: "due date for \(what)"
        case .project: "project for \(what)"
        case .addLabel(let v): "label \(what) \(v)"
        case .removeLabel(let v): "remove \(v) from \(what)"
        case .cycle: "cycle for \(what)"
        case .milestone: "milestone for \(what)"
        case .relate(_, let v): "link \(what) to \(v)"
        case .unrelate(_, let v): "unlink \(what) from \(v)"
        case .parent: "parent of \(what)"
        case .firstLabel: "labels of \(what)"
        case .sort, .many: "move \(what)"
        }
    }
}
