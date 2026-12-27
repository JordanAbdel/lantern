import Foundation
import Testing
@testable import HubCore

private typealias Issue = HubCore.Issue

@Suite(.serialized) struct Stage3d {
    private final class Clock: @unchecked Sendable { var now: Date; init(_ s: String) { now = Day(s)!.date } }
    private static func engine(_ box: Sandbox, _ clock: Clock) throws -> Engine { let e = try Engine(vault: box.vault, support: box.support); e.clock = { clock.now }; return e }
    private static func put(_ box: Sandbox, _ n: Int, _ status: String, _ extra: String = "") throws {
        try box.put("Hub/Issues/HUB-\(n).md", "---\ntype: issue\nid: HUB-\(n)\ntitle: Issue \(n)\nstatus: \(status)\npriority: low\n\(extra)mystery: keep me\n---\n\nWords\n")
    }
    private static func change(_ e: Engine, _ c: IssueChange, _ ids: String...) throws -> [EditResult] {
        let seen = try ids.map { try #require(try e.index.issue($0)) }, p = try TaskEdits.prepare(c, seen: seen, index: e.index)
        #expect(p.refused.isEmpty, "\(p.refused)")
        return try e.edit(p.edits)
    }
    private static func status(_ e: Engine, _ id: String) throws -> String? { try e.index.issue(id)?.status }

    @Test func aProjectReadsAndSaysWhatsWrong() throws {
        let good = Project(MarkdownFile("---\ntitle: Site\nstatus: in progress\nstart: 2026-12-01\ntarget: 2027-02-01\nmilestones: [\"Beta | 2027-01-10\", Launch, \"A | B\", Beta]\n---\n"), path: "Hub/Projects/site.md")
        #expect(good.status == .started && good.target == Day("2027-02-01") && good.milestones == [Milestone("Beta", target: Day("2027-01-10")), Milestone("Launch"), Milestone("A | B")] && good.problem == nil)
        #expect(good.milestones.map(\.line) == ["Beta | 2027-01-10", "Launch", "A | B"])
        let bad = Project(MarkdownFile("---\nstatus: Soon\nstart: someday\n---\n"), path: "Hub/Projects/bad.md")
        #expect(bad.title == "bad" && bad.problem?.contains("Soon") == true && bad.problem?.contains("someday") == true)
        let made = Project.file(title: "Über: new site", taken: ["Hub/Projects/uber-new-site.md"])
        #expect(made.path == "Hub/Projects/uber-new-site-2.md" && Project(MarkdownFile(made.text), path: made.path).title == "Über: new site")
    }

    @Test func progressLeavesOutCanceled() {
        let i = ["Todo", "In Progress", "Done", "Done", "Canceled"].enumerated().map { n, s in var i = Issue(id: "HUB-\(n)", path: "\(n)"); i.status = s; return i }
        let p = Progress(i, Workspace())
        #expect(p.total == 4 && p.completed == 2 && p.started == 1 && p.fraction == 0.5 && Progress([Issue](), Workspace()).fraction == 0)
    }

    @Test func cyclesStayOffUntilTurnedOnThenRepeatAndRollOver() throws {
        let box = try Sandbox(), clock = Clock("2026-12-30")
        try Self.put(box, 1, "Todo"); try Self.put(box, 2, "Done")
        let e = try Self.engine(box, clock)
        try e.runCycles()
        #expect(!box.exists("Hub/Cycles"))
        var w = Workspace(); (w.cyclesOn, w.cycleStart, w.cycleWeeks) = (true, "2026-12-28", 1)
        try e.save(settings: w)
        func dates() throws -> [String] { try e.index.cycles().map { "\($0.name) \($0.start) \($0.end)" } }
        #expect(try dates() == ["2026-01 2026-12-28 2027-01-03", "2027-01 2027-01-04 2027-01-10", "2027-02 2027-01-11 2027-01-17"])
        try e.runCycles(); try e.runCycles()
        #expect(try dates().count == 3)
        _ = try Self.change(e, .cycle("2026-01"), "HUB-1", "HUB-2")
        clock.now = Day("2027-01-05")!.date
        try e.runCycles()
        #expect(try e.index.issue("HUB-1")?.cycle == "2027-01" && e.index.issue("HUB-2")?.cycle == "2026-01")
        #expect(try box.get("Hub/Issues/HUB-1.md").contains("mystery: keep me") && dates().last == "2027-03 2027-01-18 2027-01-24")
        // Rolled over once. Put back on purpose, it stays.
        _ = try Self.change(e, .cycle("2026-01"), "HUB-1"); try e.runCycles()
        #expect(try e.index.issue("HUB-1")?.cycle == "2026-01")
        _ = try Self.change(e, .cycle("2027-01"), "HUB-1")
        // A new length moves the cycles still to come and leaves this one alone.
        w.cycleWeeks = 2
        try e.save(settings: w)
        #expect(try dates() == ["2026-01 2026-12-28 2027-01-03", "2027-01 2027-01-04 2027-01-10", "2027-02 2027-01-11 2027-01-24", "2027-03 2027-01-25 2027-02-07"])
        // Asleep for months: one current cycle, and the unfinished issue comes along.
        clock.now = Day("2027-06-02")!.date
        try e.runCycles()
        let now = try #require(try e.index.cycles().first { $0.phase(Day("2027-06-02")!) == .current })
        #expect(try e.index.issue("HUB-1")?.cycle == now.name && now.start == Day("2027-05-31"))
    }

    @Test func turningCyclesOnLeavesOldOnesAlone() throws {
        let box = try Sandbox()
        try box.put("Hub/Cycles/2026-05.md", "---\ntype: cycle\ntitle: May\nstart: 2026-05-01\n---\n"); try box.put("Hub/Cycles/2026-06.md", "---\nstart: 2026-06-01\n---\n"); try box.put("Hub/Cycles/broken.md", "---\nstart: soon\n---\n")
        try Self.put(box, 1, "Todo", "cycle: \"[[2026-05]]\"\n")
        let e = try Self.engine(box, Clock("2026-12-30"))
        #expect(try e.index.cycles().map { "\($0.title) \($0.end)" } == ["May 2026-05-31", "2026-06 2026-06-14"])
        var w = Workspace(); w.cyclesOn = true
        try e.save(settings: w)
        #expect(try e.index.issue("HUB-1")?.cycle == "2026-05" && box.get("Hub/Cycles/broken.md") == "---\nstart: soon\n---\n")
    }

    @Test func theOptionalRulesFollowAChangeAndUndoWithIt() throws {
        let box = try Sandbox()
        try Self.put(box, 1, "Todo"); try Self.put(box, 2, "Todo", "parent: \"[[HUB-1]]\"\n"); try Self.put(box, 3, "Todo", "parent: \"[[HUB-2]]\"\n"); try Self.put(box, 4, "Canceled", "parent: \"[[HUB-2]]\"\n")
        let e = try Self.engine(box, Clock("2026-12-30"))
        #expect(try Self.change(e, .status("Done"), "HUB-3").count == 1 && Self.status(e, "HUB-2") == "Todo")
        _ = try Self.change(e, .status("Todo"), "HUB-3")
        var w = Workspace(); (w.closeParentWithLastChild, w.closeChildrenWithParent) = (true, true)
        try e.save(settings: w)
        // Up through two parents.
        let up = try Self.change(e, .status("Done"), "HUB-3")
        #expect(try up.count == 3 && Self.status(e, "HUB-2") == "Done" && Self.status(e, "HUB-1") == "Done")
        let back = try e.edit(TaskEdits.undoing(up))
        #expect(try back.count == 3 && ["HUB-1", "HUB-2", "HUB-3"].allSatisfy { try Self.status(e, $0) == "Todo" } && Self.status(e, "HUB-4") == "Canceled")
        // All canceled cancels the parent. A canceled parent leaves its sub-issues.
        #expect(try Self.change(e, .status("Canceled"), "HUB-3").count == 3 && Self.status(e, "HUB-1") == "Canceled")
        _ = try Self.change(e, .status("Todo"), "HUB-1", "HUB-2", "HUB-3")
        #expect(try Self.change(e, .status("Done"), "HUB-1").count == 3 && Self.status(e, "HUB-3") == "Done" && Self.status(e, "HUB-4") == "Canceled")
        #expect(try box.get("Hub/Issues/HUB-3.md").contains("mystery: keep me"))
    }

    @Test func aLoopOfParentsDoesntHang() throws {
        let box = try Sandbox()
        try Self.put(box, 1, "Todo", "parent: \"[[HUB-2]]\"\n"); try Self.put(box, 2, "Todo", "parent: \"[[HUB-1]]\"\n")
        let e = try Self.engine(box, Clock("2026-12-30"))
        var w = Workspace(); (w.closeParentWithLastChild, w.closeChildrenWithParent) = (true, true)
        try e.save(settings: w)
        #expect(try Self.change(e, .status("Done"), "HUB-1").count == 2)
    }

    @Test func relationsAreKeptOnBothSides() throws {
        let box = try Sandbox()
        for n in 1...3 { try Self.put(box, n, "Todo", n == 3 ? "blocks: [\"[[HUB-1]]\"]\n" : "") }
        let e = try Self.engine(box, Clock("2026-12-30"))
        func issue(_ n: Int) throws -> Issue { try #require(try e.index.issue("HUB-\(n)")) }
        let p = try TaskEdits.prepare([(issue(1), .relate(.blockedBy, "HUB-2")), (issue(2), .relate(.blocks, "HUB-1"))], index: e.index)
        let done = try e.edit(p.edits)
        #expect(try issue(1).blockedBy == ["HUB-2"] && issue(2).blocks == ["HUB-1"] && box.get("Hub/Issues/HUB-1.md").contains("blocked_by: [\"[[HUB-2]]\"]"))
        // HUB-3 says it blocks HUB-1, but HUB-1 doesn't say so itself.
        let all = try e.index.issues()
        #expect(try issue(1).linked(.blockedBy, in: all) == ["HUB-2", "HUB-3"] && issue(3).linked(.blocks, in: all) == ["HUB-1"])
        let c = IssueContext(all, workspace: Workspace())
        #expect(Arrange.filtered(all, ViewSettings(filter: .init([.one(.init(.relation, .is, ["blocking"]))])), tab: .all, c).map(\.number) == [2, 3])
        _ = try e.edit(TaskEdits.undoing(done))
        #expect(try issue(1).blockedBy.isEmpty && issue(2).blocks.isEmpty)
    }

    @Test func statusesCanBeRenamedAddedAndRemovedSafely() throws {
        let box = try Sandbox()
        try box.put("Hub/Settings.md", "---\ntype: settings\nmine: untouched\n---\n\nMy words\n")
        try Self.put(box, 1, "Todo"); try Self.put(box, 2, "Done", "completed: 2026-12-01T10:00:00+11:00\n")
        let e = try Self.engine(box, Clock("2026-12-30"))
        var w = Workspace()
        w.statuses.removeAll { $0.name == "Todo" }
        #expect(throws: HubError.self) { try e.save(settings: w) }
        #expect(try box.get("Hub/Settings.md") == "---\ntype: settings\nmine: untouched\n---\n\nMy words\n")
        w = Workspace(); w.statuses[1].name = "Ready"; w.statuses[4].name = "Shipped"; w.statuses.insert(Status(name: "Testing", category: .started), at: 3); w.statuses.removeAll { $0.name == "In Review" }
        try e.save(settings: w, renamed: ["Todo": "Ready", "Done": "Shipped"])
        let text = try box.get("Hub/Settings.md")
        #expect(text.contains("mine: untouched") && text.hasSuffix("My words\n"))
        #expect(try Self.status(e, "HUB-1") == "Ready" && Self.status(e, "HUB-2") == "Shipped" && box.get("Hub/Issues/HUB-2.md").contains("completed: 2026-12-01T10:00:00+11:00") && e.index.problems().isEmpty)
        for bad in [{ $0.statuses.append(Status(name: "ready", category: .started)) }, { $0.statuses.append(Status(name: "a|b", category: .started)) }, { $0.statuses.append(Status(name: " ", category: .started)) }, { $0.cycleWeeks = 9 }] as [(inout Workspace) -> Void] {
            var x = w; bad(&x)
            #expect(throws: HubError.self) { try e.save(settings: x) }
        }
    }

    @Test func aRenamedStatusIsRenamedInViewsTemplatesAndTheArchive() throws {
        let box = try Sandbox()
        try Self.put(box, 1, "Todo"); try Self.put(box, 2, "Todo")
        let view = SavedView.file(name: "Next", ViewSettings(filter: .init([.group(.init(all: false, [.one(.init(.status, .is, ["Todo", "Done"]))]))])), taken: [])
        try box.put(view.path, view.text); try box.put("Hub/Templates/bug.md", "---\ntype: template\ntitle: Bug\nstatus: Todo\n---\n")
        let e = try Self.engine(box, Clock("2026-12-30"))
        _ = try e.archive(["Hub/Issues/HUB-2.md"])
        var gone = Workspace(); gone.statuses.removeAll { $0.name == "Todo" }; gone.statuses.append(Status(name: "Soon", category: .unstarted))
        _ = try Self.change(e, .status("Backlog"), "HUB-1")
        #expect(throws: HubError.self) { try e.save(settings: gone) }
        _ = try Self.change(e, .status("Todo"), "HUB-1")
        var w = Workspace(); w.statuses[1].name = "Ready"
        let done = try e.save(settings: w, renamed: ["Todo": "Ready"])
        #expect(try box.get(view.path).contains("[\\\"Ready\\\",\\\"Done\\\"]") && box.get("Hub/Templates/bug.md").contains("status: Ready") && box.get("Hub/Archive/HUB-2.md").contains("status: Ready"))
        _ = try e.edit(TaskEdits.undoing(done))
        #expect(try Self.status(e, "HUB-1") == "Todo" && box.get(view.path) == view.text && e.index.workspace().status("Todo") != nil && box.get("Hub/Archive/HUB-2.md").contains("status: Todo"))
    }

    @Test func settingsChangedInTwoPlacesAreMergedOrRefused() throws {
        let box = try Sandbox(), e = try Self.engine(box, Clock("2026-12-30")), base = Workspace()
        var theirs = base; theirs.cycleWeeks = 3
        try e.save(settings: theirs, from: base)
        var mine = base; mine.closeParentWithLastChild = true
        try e.save(settings: mine, from: base)
        #expect(try e.index.workspace().cycleWeeks == 3 && e.index.workspace().closeParentWithLastChild)
        mine.cycleWeeks = 4
        #expect(throws: HubError.self) { try e.save(settings: mine, from: base) }
        #expect(try e.index.workspace().cycleWeeks == 3)
    }

    @Test func favouritesKeepTheirOrderAndSurviveOtherSettings() throws {
        let box = try Sandbox(); try Self.put(box, 1, "Todo")
        let e = try Self.engine(box, Clock("2026-12-30"))
        try e.favourite("Hub/Projects/site.md", true); try e.favourite("Hub/Issues/HUB-1.md", true); try e.favourite("Hub/Issues/HUB-1.md", true)
        try e.save(settings: Workspace())
        #expect(try e.index.workspace().favourites == ["Hub/Projects/site.md", "Hub/Issues/HUB-1.md"])
        try e.favourite("Hub/Projects/site.md", false)
        #expect(try e.index.workspace().favourites == ["Hub/Issues/HUB-1.md"])
    }

    @Test func theInboxShowsWhatOthersDidAndWhatsDue() throws {
        let box = try Sandbox(), clock = Clock("2026-12-30")
        for n in 1...5 { try Self.put(box, n, n == 4 ? "Done" : "Todo", n == 5 ? "assignee: claude\ndue: 2026-12-01\n" : n > 2 ? "due: 2026-12-29\n" : "") }
        let e = try Self.engine(box, clock)
        func edit(_ n: Int, _ by: String, _ s: String) throws { let t = try #require(try e.index.text("Hub/Issues/HUB-\(n).md")); _ = try e.edit([Edit(path: "Hub/Issues/HUB-\(n).md", base: t, properties: ["status": .string(s)])], by: by) }
        try edit(1, "claude", "In Progress"); clock.now += 60; try edit(1, "claude", "In Review"); try edit(2, "me", "In Progress")
        var state = InboxState()
        func items(_ now: Date) throws -> [InboxItem] { Inbox.items(try e.index.issues(), Workspace(), changes: Activity.byOthers(vault: box.vault, now: now), conflicts: [], problems: [:], state, now: now) }
        let first = try items(clock.now)
        #expect(first.map { ($0.path as NSString).lastPathComponent } == ["HUB-1.md", "HUB-3.md"] && first.allSatisfy(\.isUnread))
        if case .changed(let a) = first[0].kind { #expect(a.changes.first?.to == ["In Review"]) } else { Testing.Issue.record("not a change") }
        state.read = [first[0].id]; state.snoozed[first[1].id] = clock.now + 100; state.reminders["Hub/Issues/HUB-2.md"] = clock.now + 100
        #expect(try items(clock.now).map(\.isUnread) == [false, true] && items(clock.now)[1].snoozedTo != nil && items(clock.now + 101).count == 3 && items(clock.now + 101).allSatisfy { $0.snoozedTo == nil })
        // Something new makes it unread again.
        clock.now += 60; try edit(1, "claude", "Todo")
        #expect(try items(clock.now)[0].isUnread)
        state.prune(keeping: [], paths: [])
        #expect(state == InboxState())
    }
}
