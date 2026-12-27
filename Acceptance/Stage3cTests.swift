import Foundation
import Testing
@testable import HubCore

private typealias Issue = HubCore.Issue // Testing has an Issue too.

@Suite(.serialized) struct Stage3c {
    private static let today = Day("2026-12-28")!
    private static func issue(_ n: Int, _ change: (inout Issue) -> Void = { _ in }) -> Issue { var i = Issue(id: "HUB-\(n)", path: "Hub/Issues/HUB-\(n).md"); i.title = "Issue \(n)"; i.sort = Double(n); change(&i); return i }
    private static func context(_ i: [Issue]) -> IssueContext { IssueContext(i, workspace: Workspace(), projects: ["web": "Website", "app": "App"], today: today) }

    @Test(arguments: [
        (FilterCondition(.status, .is, ["todo", "Done"]), [1, 2]), (FilterCondition(.status, .isNot, ["Todo"]), [2, 3]),
        (FilterCondition(.kind, .is, ["completed"]), [2]), (FilterCondition(.priority, .is, ["urgent", "none"]), [1, 3]),
        (FilterCondition(.label, .any, ["bug", "idea"]), [1, 2]), (FilterCondition(.label, .all, ["bug", "idea"]), [1]), (FilterCondition(.label, .without, ["idea"]), [2, 3]), (FilterCondition(.label, .any, [""]), [3]),
        (FilterCondition(.assignee, .is, [""]), [2, 3]), (FilterCondition(.project, .is, ["web"]), [2]), (FilterCondition(.estimate, .is, ["3"]), [1]), (FilterCondition(.cycle, .isNot, ["2026-12"]), [1, 3]),
        (FilterCondition(.due, .before, ["0d"]), [1]), (FilterCondition(.due, .after, ["2026-12-28"]), [2]), (FilterCondition(.due, .before, ["+8d"]), [1, 2]), (FilterCondition(.due, .is, [""]), [3]), (FilterCondition(.due, .is, ["-1d"]), [1]), (FilterCondition(.due, .isNot, ["-1d"]), [2, 3]),
        (FilterCondition(.relation, .is, ["sub"]), [3]), (FilterCondition(.relation, .is, ["parent"]), [1]), (FilterCondition(.relation, .is, ["blocked"]), [2]), (FilterCondition(.relation, .isNot, ["blocked", "sub"]), [1]),
        (FilterCondition(.title, .contains, ["ISSUE 2"]), [2]), (FilterCondition(.title, .lacks, ["2"]), [1, 3]), (FilterCondition(.status, .is, []), [1, 2, 3]),
    ]) func eachFilterFindsTheRightIssues(f: FilterCondition, want: [Int]) {
        let all = [Self.issue(1) { $0.status = "Todo"; $0.priority = .urgent; $0.labels = ["Bug", "idea"]; $0.assignee = "me"; $0.estimate = 3; $0.due = "2026-12-27" },
                   Self.issue(2) { $0.status = "Done"; $0.priority = .low; $0.labels = ["bug"]; $0.project = "web"; $0.cycle = "2026-12"; $0.due = "2027-01-04"; $0.blockedBy = ["HUB-1"] },
                   Self.issue(3) { $0.status = "In Progress"; $0.parent = "HUB-1" }]
        #expect(Arrange.filtered(all, ViewSettings(filter: .init([.one(f)])), tab: .all, Self.context(all)).map(\.number) == want)
    }

    @Test func groupsNestAndEmptyOnesDontCount() throws {
        let all = (1...4).map { n in Self.issue(n) { $0.priority = n < 3 ? .urgent : .low; $0.assignee = n.isMultiple(of: 2) ? "me" : "claude"; $0.status = n == 4 ? "Done" : "Todo" } }
        func found(_ g: FilterGroup) -> [Int] { Arrange.filtered(all, ViewSettings(filter: g), tab: .all, Self.context(all)).map(\.number) }
        let urgent = FilterNode.one(.init(.priority, .is, ["urgent"])), mine = FilterNode.one(.init(.assignee, .is, ["me"])), done = FilterNode.one(.init(.status, .is, ["Done"]))
        #expect(found(.init([urgent, mine])) == [2] && found(.init(all: false, [urgent, mine])) == [1, 2, 4])
        // Mine, and either urgent or done.
        var g = FilterGroup([mine, .group(.init(all: false, [urgent, done]))])
        #expect(found(g) == [2, 4] && g.count == 3 && g.last == [1, 1])
        #expect(found(.init(all: false, [urgent, .group(.init()), .one(.init(.status, .is, []))])) == [1, 2])
        let again = try JSONDecoder().decode(FilterGroup.self, from: JSONEncoder().encode(g))
        #expect(again == g)
        let at = g.add(.one(.init(.label, .any, ["x"])), to: [1])
        #expect(at == [1, 2] && g[at] != nil && g[[9]] == nil && g[[0, 1]] == nil)
        for _ in 0..<3 { g.put(nil, at: [1, 0]) }
        #expect(g == FilterGroup([mine])) // The group went with its last filter.
        g.put(nil, at: [5]); g.put(nil, at: [0])
        #expect(g.isEmpty && g.last == nil)
    }

    @Test(arguments: Grouping.allCases, [false, true]) func everyIssueIsShownOnceHoweverItsGrouped(by: Grouping, board: Bool) {
        let all = (1...60).map { n in Self.issue(n) { i in
            i.status = Workspace().statuses[n % 7].name; i.priority = Priority(rawValue: n % 5)!; i.labels = [["a", "b"], ["B"], []][n % 3]; i.project = ["web", nil, "gone"][n % 3]; i.cycle = n % 2 == 0 ? "2026-12" : nil; i.parent = n > 50 ? "HUB-\(n - 50)" : nil; i.assignee = ["me", "claude", nil, "Sam"][n % 4]
        } } + [Self.issue(99) { $0.status = "Invented" }]
        for sub in Grouping.allCases {
            var d = Display(); (d.group, d.sub, d.isBoard) = (by, sub, board)
            let c = Self.context(all), want = Set(all.map(\.path))
            let list = Arrange.sections(all, d, tab: .all, c), flat = list.flatMap(\.issues)
            #expect(flat.count == all.count && Set(flat.map(\.path)) == want && Set(list.map(\.id)).count == list.count)
            #expect(list.allSatisfy { $0.subs.isEmpty || $0.subs.flatMap(\.issues) == $0.issues })
            let b = Arrange.board(all, d, tab: .all, c), cards = b.cells.flatMap { $0.flatMap(\.self) }
            #expect(cards.count == all.count && Set(cards.map(\.path)) == want && b.cells.allSatisfy { $0.count == b.lanes.count })
            if let one = b.find("Hub/Issues/HUB-7.md") { #expect(b.cells[one.column][one.lane][one.at].number == 7) } else { Testing.Issue.record("HUB-7 isn’t on the board") }
        }
    }

    @Test(arguments: [Grouping.status, .assignee, .project, .priority, .cycle, .label, .parent]) func movingToAGroupPutsItThere(by: Grouping) throws {
        let all = [Self.issue(1) { $0.labels = ["x", "y"]; $0.project = "app"; $0.milestone = "Beta"; $0.assignee = "me"; $0.cycle = "2026-11"; $0.parent = "HUB-3" }, Self.issue(2) { $0.labels = ["y"]; $0.cycle = "2026-12"; $0.parent = "HUB-4" }, Self.issue(3), Self.issue(4)]
        var d = Display(); d.group = by; d.empty = true
        let c = Self.context(all)
        for s in Arrange.sections(all, d, tab: .all, c) {
            let moved = try #require(s.group.change(for: all[0])).applied(to: all[0])
            #expect(Arrange.value(moved, by, c) == s.group.value)
        }
    }

    @Test func issuesWithoutAValueComeLastEitherWay() {
        let all = [Self.issue(1), Self.issue(2) { $0.due = "2026-12-01" }, Self.issue(3) { $0.due = "2027-01-01" }]
        var d = Display(); d.order = .due
        #expect(Arrange.sorted(all, d, Self.context(all)).map(\.number) == [2, 3, 1])
        d.isReversed = true
        #expect(Arrange.sorted(all, d, Self.context(all)).map(\.number) == [3, 2, 1])
        d.order = .manual
        #expect(Arrange.sorted(all, d, Self.context(all)).map(\.number) == [1, 2, 3])
    }

    @Test func emptyAndHiddenColumns() {
        let all = [Self.issue(1) { $0.status = "Todo" }]
        var d = Display(); d.isBoard = true
        #expect(Arrange.board(all, d, tab: .all, Self.context(all)).columns.map(\.name) == Workspace().statuses.map(\.name))
        #expect(Arrange.board(all, d, tab: .active, Self.context(all)).columns.map(\.name) == ["Todo", "In Progress", "In Review"])
        d.hidden = ["status:Todo"]
        let b = Arrange.board(all, d, tab: .all, Self.context(all))
        #expect(!b.columns.map(\.name).contains("Todo") && b.hidden.map(\.issues.count) == [1])
        d.empty = false
        #expect(Arrange.board(all, d, tab: .all, Self.context(all)).columns.isEmpty)
    }

    @Test func droppingKeepsTheOrderAsked() {
        // Every length, place and number moved, with room, with none, and after halving the same gap many times.
        for sorts in [[1024.0, 2048, 3072, 4096], [5, 5, 5, 5], [0, 0, 1, 1], [1, 1.0000000000000002, 2, 3]] {
            // As it would be on screen: the newest first where the places are the same.
            let list = sorts.enumerated().map { n, s in Self.issue(9 - n) { $0.sort = s } }
            for count in 1...3 { for at in 0...list.count {
                let moving = (0..<count).map { n in Self.issue(10 + n) { $0.sort = 7 } }
                let new = Dictionary(uniqueKeysWithValues: Arrange.places(moving, in: list, at: at).map { ($0.issue.path, $0.sort) })
                let after = (list + moving).map { i in var i = i; i.sort = new[i.path] ?? i.sort; return i }
                #expect(Arrange.sorted(after, { var d = Display(); d.order = .manual; return d }(), Self.context(after)).map(\.path) == (list[..<at] + moving + list[at...]).map(\.path))
            } }
        }
        var list = [Self.issue(1) { $0.sort = 1 }, Self.issue(2) { $0.sort = 2 }]
        for n in 3...120 {
            for (i, s) in Arrange.places([Self.issue(n)], in: list, at: 1) { if let k = list.firstIndex(where: { $0.path == i.path }) { list[k].sort = s } else { var i = i; i.sort = s; list.insert(i, at: 1) } }
            #expect(zip(list, list.dropFirst()).allSatisfy { $0.sort < $1.sort } && list[1].number == n)
        }
    }

    @Test func manyChangesAreOneEditAndOneUndo() throws {
        let box = try Sandbox(), daemon = try Daemon(vault: box.vault, support: box.support)
        defer { withExtendedLifetime(box) {} }
        _ = daemon.handle(.rebuild)
        var made: [Issue] = []
        for n in 1...3 { guard case .issue(let i) = daemon.handle(.create(NewIssue(title: "N \(n)"), by: "me")) else { throw HubError("Not made") }; made.append(i) }
        let before = try made.map { try box.get($0.path) }
        let changes = made.enumerated().map { n, i in (seen: i, change: IssueChange.many([.status("Done"), .firstLabel("bug"), .sort(Double(n) + 0.5)])) }
        guard case .edits(let r) = daemon.handle(.edit(try TaskEdits.prepare(changes, index: daemon.engine.index).edits, by: "me")) else { throw HubError("Not saved") }
        let now = try daemon.engine.index.issues()
        #expect(r.count == 3 && now.allSatisfy { $0.status == "Done" && $0.labels == ["bug"] && $0.completed != nil } && Set(now.map(\.sort)) == [0.5, 1.5, 2.5])
        _ = daemon.handle(.edit(TaskEdits.undoing(r), by: "me"))
        #expect(try made.map { try box.get($0.path) } == before)
        // Only moving it isn't an update.
        guard case .edits(let moved) = daemon.handle(.edit(try TaskEdits.prepare(.sort(9), seen: [made[0]], index: daemon.engine.index).edits, by: "me")), case .saved(_, let a, let b) = moved[0] else { throw HubError("Not moved") }
        #expect(MarkdownFile(a)["updated"] == MarkdownFile(b)["updated"] && MarkdownFile(b)["sort"].text == "9")
    }

    @Test func viewsAreFilesThatKeepWhatHubDoesntKnow() throws {
        let box = try Sandbox(), daemon = try Daemon(vault: box.vault, support: box.support)
        defer { withExtendedLifetime(box) {} }
        _ = daemon.handle(.rebuild)
        var s = ViewSettings(filter: .init(all: false, [.one(.init(.label, .any, ["a “b”: #c", "é"])), .group(.init([.one(.init(.due, .before, ["+7d"]))]))]))
        (s.display.isBoard, s.display.group, s.display.sub, s.display.order, s.display.isReversed, s.display.empty, s.display.subIssues, s.display.shown, s.display.hidden) = (true, .project, .priority, .due, true, false, false, [.id], ["project:web", "project:"])
        let (path, text) = SavedView.file(name: "My: view", s, taken: [])
        guard case .path = daemon.handle(.createFile(path: path, text: text, by: "me")) else { throw HubError("Not made") }
        let one = try #require(try daemon.engine.index.views().first)
        #expect(path == "Hub/Views/my-view.md" && one.name == "My: view" && one.settings == s && one.problem == nil)
        #expect(SavedView.file(name: "MY view", s, taken: [path]).path == "Hub/Views/my-view-2.md")
        #expect(SavedView.edit(path, text, s) == nil)

        // Obsidian adds a property and some words, and changes another setting, while Hub changes the layout.
        try box.put(path, text.replacingOccurrences(of: "order: due", with: "order: manual\nmine: kept") + "Words\n")
        var new = s; new.display.isBoard = false
        guard case .edits(let r) = daemon.handle(.edit([try #require(SavedView.edit(path, text, new, name: "Renamed"))], by: "me")), case .saved(_, _, let after) = r[0] else { throw HubError("Not saved") }
        let read = SavedView(MarkdownFile(after), path: path)
        #expect(!read.settings.display.isBoard && read.settings.display.order == .manual && read.name == "Renamed" && after.contains("mine: kept") && after.hasSuffix("Words\n"))
    }

    @Test(arguments: ["filter: not json", "layout: circle", "group: mood", "show: [id, nose]", "filter: '{\"all\":true,\"of\":[{\"field\":\"mood\",\"op\":\"is\",\"values\":[]}]}'", "reversed: perhaps"]) func aViewThatCantBeReadSaysSo(line: String) {
        let v = SavedView(MarkdownFile("---\ntype: view\ntitle: Odd\n\(line)\n---\n"), path: "Hub/Views/odd.md")
        #expect(v.name == "Odd" && v.problem?.contains(String(line.prefix { $0 != ":" })) == true)
    }

    @Test func aViewChangedInBothPlacesIsNeverOverwritten() throws {
        let old = ViewSettings(), path = "Hub/Views/v.md"
        var mine = old, theirs = old
        mine.display.group = .project; mine.display.isBoard = true
        theirs.display.order = .due; theirs.display.group = .label
        let text = SavedView.file(name: "V", theirs, taken: []).text
        let (now, base) = SavedView.rebase(mine, from: old, onto: theirs)
        // What only one side changed is taken. What both changed stays as it is here, and isn't saved.
        #expect(now.display.isBoard && now.display.order == .due && now.display.group == .project)
        #expect(throws: HubError.self) { try SavedView.save(path, text, now, from: base) }
        #expect(throws: HubError.self) { try SavedView.save(path, text, mine, from: old) }
        var fine = theirs; fine.display.isBoard = true
        #expect(try SavedView.save(path, text, fine, from: theirs)?.properties.keys.sorted() == ["layout"])
        // Untouched here, so the file's version is taken.
        #expect(SavedView.rebase(old, from: old, onto: theirs) == (theirs, theirs))
        // Settings that can't be read are left alone.
        let odd = "---\ntype: view\ntitle: Odd\nfilter: not json\n---\n", was = SavedView(MarkdownFile(odd), path: path).settings
        var new = was; new.filter = FilterGroup([.one(.init(.priority, .is, ["high"]))])
        #expect(throws: HubError.self) { try SavedView.save(path, odd, new, from: was) }
        var board = was; board.display.isBoard = true
        #expect(try SavedView.save(path, odd, board, from: was)?.properties.keys.sorted() == ["layout"])
    }

    @Test func aViewThatIsntTextStillAppears() throws {
        let box = try Sandbox(), daemon = try Daemon(vault: box.vault, support: box.support)
        defer { withExtendedLifetime(box) {} }
        try box.put("Hub/Views/fine.md", "---\ntype: view\n---\n")
        try Data([0xff, 0xfe, 0xfd, 0x80]).write(to: box.vault.appending(path: "Hub/Views/bad.md"))
        _ = daemon.handle(.rebuild)
        let views = try daemon.engine.index.views()
        #expect(views.map(\.name).sorted() == ["bad", "fine"] && views.first { $0.name == "bad" }?.problem != nil)
    }

    @Test func aParentCantBeUnderItsOwnChild() {
        func issue(_ id: String, _ parent: String?) -> Issue { var i = Issue(id: id, path: id); i.parent = parent; return i }
        let all = [issue("A", nil), issue("B", "A"), issue("C", "B"), issue("X", "Y"), issue("Y", "X")]
        #expect(Arrange.isUnder("C", "A", in: all) && !Arrange.isUnder("A", "C", in: all) && !Arrange.isUnder("X", "A", in: all))
    }
}
