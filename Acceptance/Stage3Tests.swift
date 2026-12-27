import Foundation
import Testing
@testable import HubCore

private typealias Issue = HubCore.Issue // Testing has an Issue too.

@Suite(.serialized) struct Stage3 {
    private func make(_ titles: [String]) throws -> (Sandbox, Daemon, [Issue]) {
        let box = try Sandbox(), daemon = try Daemon(vault: box.vault, support: box.support)
        _ = daemon.handle(.rebuild)
        let issues = titles.compactMap { t -> Issue? in if case .issue(let i) = daemon.handle(.create(NewIssue(title: t), by: "me")) { i } else { nil } }
        #expect(issues.count == titles.count)
        return (box, daemon, issues)
    }
    private func run(_ daemon: Daemon, _ edits: [Edit]) throws -> [EditResult] {
        guard case .edits(let results) = daemon.handle(.edit(edits, by: "me")) else { throw HubError("No results") }
        return results
    }

    static let changes: [IssueChange] = [.title("New: “name”"), .status("Done"), .priority(.urgent), .estimate(3), .assignee("claude"), .due("2027-01-08"), .addLabel("bug, big")]

    /// Every change a shortcut can make: written, shown the same as predicted, undone exactly, and redone.
    @Test(arguments: changes) func everyChangeCanBeUndoneAndRedone(change: IssueChange) throws {
        let (box, daemon, issues) = try make(["One", "Two", "Three"]), index = daemon.engine.index
        defer { withExtendedLifetime(box) {} } // Its folder goes when it does.
        let before = try issues.map { try box.get($0.path) }
        let prepared = try TaskEdits.prepare(change, seen: Array(issues.prefix(2)), index: index)
        #expect(prepared.refused.isEmpty && prepared.edits.count == 2)
        let done = try run(daemon, prepared.edits)
        for i in issues.prefix(2) {
            var now = try #require(try index.issue(i.id)), hoped = change.applied(to: i)
            (now.updated, now.completed, hoped.updated, hoped.completed) = ("", nil, "", nil)
            #expect(now == hoped)
        }
        let undone = try run(daemon, TaskEdits.undoing(done))
        #expect(try issues.map { try box.get($0.path) } == before)
        _ = try run(daemon, TaskEdits.undoing(undone))
        for case .saved(let path, _, let after) in done { #expect(try box.get(path) == after) }
        #expect(try box.get(issues[2].path) == before[2])
    }

    @Test func undoKeepsWhatObsidianChangedSince() throws {
        let (box, daemon, issues) = try make(["One"]), path = issues[0].path
        defer { withExtendedLifetime(box) {} } // Its folder goes when it does.
        let done = try run(daemon, TaskEdits.prepare(.priority(.high), seen: issues, index: daemon.engine.index).edits)
        try box.put(path, try box.get(path).replacingOccurrences(of: "status: Backlog", with: "status: Todo") + "\nWritten in Obsidian\n")
        _ = try run(daemon, TaskEdits.undoing(done))
        let text = try box.get(path)
        #expect(text.contains("priority: none") && text.contains("status: Todo") && text.contains("Written in Obsidian"))
    }

    @Test func aValueChangedElsewhereIsNotReplacedBlindly() throws {
        let (box, daemon, issues) = try make(["One"]), path = issues[0].path
        defer { withExtendedLifetime(box) {} } // Its folder goes when it does.
        try box.put(path, try box.get(path).replacingOccurrences(of: "status: Backlog", with: "status: In Review"))
        _ = daemon.handle(.rebuild)
        let prepared = try TaskEdits.prepare(.status("Done"), seen: issues, index: daemon.engine.index)
        #expect(prepared.edits.isEmpty && prepared.refused.count == 1)
        // A label is added to whatever is there now.
        #expect(try TaskEdits.prepare(.addLabel("x"), seen: issues, index: daemon.engine.index).edits.count == 1)
    }

    @Test func aValueHubCantReadIsNeverWrittenOver() throws {
        let (box, daemon, issues) = try make(["One"]), path = issues[0].path
        defer { withExtendedLifetime(box) {} } // Its folder goes when it does.
        let text = try box.get(path).replacingOccurrences(of: "(?m)^labels:.*$", with: "labels:\n  - [search, ui]\n  - keep-me", options: .regularExpression)
        #expect(text.contains("keep-me"))
        try box.put(path, text)
        _ = daemon.handle(.rebuild)
        let index = daemon.engine.index, seen = [try #require(try index.issue(issues[0].id))]
        let prepared = try TaskEdits.prepare(.addLabel("bug"), seen: seen, index: index)
        #expect(prepared.edits.isEmpty && prepared.refused.count == 1)
        // The helper refuses it too, whoever asks.
        guard case .failed = try run(daemon, [Edit(path: path, base: text, properties: ["labels": .list(["bug"])])])[0] else { throw HubError("It was written") }
        #expect(try box.get(path) == text)
        #expect(try index.problems().contains { $0.note.path == path })
        // Other properties can still be changed.
        _ = try run(daemon, TaskEdits.prepare(.priority(.high), seen: seen, index: index).edits)
        #expect(try box.get(path).contains("keep-me") && box.get(path).contains("priority: high"))
    }

    @Test func aChangeThatChangesNothingWritesNothing() throws {
        let (box, daemon, issues) = try make(["One"])
        defer { withExtendedLifetime(box) {} } // Its folder goes when it does.
        for c in [IssueChange.status("Backlog"), .priority(.none), .due(nil), .removeLabel("none")] {
            #expect(try TaskEdits.prepare(c, seen: issues, index: daemon.engine.index).edits.isEmpty)
        }
    }

    @Test func groupsRunFromNearlyDoneToClosed() {
        let w = Workspace()
        func issue(_ n: Int, _ status: String, _ p: Priority = .none, sort: Double = 0, completed: String? = nil) -> Issue {
            var i = Issue(id: "HUB-\(n)", path: "\(n)")
            (i.status, i.priority, i.sort, i.completed) = (status, p, sort, completed)
            return i
        }
        let all = [issue(1, "Backlog"), issue(2, "Todo", .low), issue(3, "Todo", .urgent), issue(4, "Todo"), issue(5, "Done", completed: "2026-01-01"), issue(6, "Done", completed: "2026-02-01"),
                   issue(7, "In Review"), issue(8, "In Progress"), issue(9, "Todo", .low, sort: -5), issue(10, "Canceled"), issue(11, "Someday")]
        let sections = TaskSection.byStatus(all, tab: .all, workspace: w)
        #expect(sections.map(\.id) == ["In Review", "In Progress", "Todo", "Backlog", "Done", "Canceled", "Someday"])
        #expect(sections[2].issues.map(\.number) == [3, 9, 2, 4] && sections[4].issues.map(\.number) == [6, 5])
        #expect(TaskSection.byStatus(all, tab: .active, workspace: w).map(\.id) == ["In Review", "In Progress", "Todo"])
        #expect(TaskSection.byStatus(all, tab: .backlog, workspace: w).map(\.id) == ["Backlog", "Someday"])
    }

    @Test func keysInSequence() {
        var keys = KeyMap([("s", 1), ("g i", 2), ("x", 3), ("cmd+k", 4), ("i", 5)])
        func press(_ k: String, _ t: Double, typing: Bool = false) -> Int? { if case .run(let c) = keys.press(k, at: t, typing: typing) { c } else { nil } }
        #expect(press("s", 0) == 1 && press("i", 1) == 5)
        #expect(press("g", 2) == nil && press("i", 2.5) == 2)
        #expect(press("g", 3) == nil && press("x", 3.2) == nil && press("x", 3.4) == 3)
        #expect(press("g", 4) == nil && press("i", 9) == 5)
        #expect(press("s", 10, typing: true) == nil && press("cmd+k", 11, typing: true) == 4)
        #expect(press("g", 12, typing: true) == nil && press("i", 12.1) == 5)
    }
}
