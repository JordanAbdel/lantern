import Foundation
import Testing
@testable import HubCore

private typealias Issue = HubCore.Issue // Testing has an Issue too.

@Suite(.serialized) struct Stage3b {
    static let bodies = ["", "\n", "Just text", "\nText\n", "\nText\n\n## Comments\n\n### 2026-12-27 20:20\nOne\n\n### 2026-12-28 08:00\nTwo\nlines\n", "## Comments\n", "\r\nWindows\r\n\r\n## Comments\r\n\r\n### 2026-12-27 20:20\r\nHi\r\n",
                         "\n```\n## Comments\n### 2026-12-27 20:20\n```\n", "\n## Comments\nstray words\n### not a date\n### 2026-12-27 20:20\n### 2026-12-27 20:21\n"]
    @Test(arguments: bodies) func anUnchangedBodyKeepsEveryByte(body: String) {
        #expect(IssueBody(body).text.utf8.elementsEqual(body.utf8))
        var same = IssueBody(body)
        same.description = same.description
        #expect(same.text.utf8.elementsEqual(body.utf8))
    }

    @Test(arguments: bodies) func commentsAndDescriptionDontDisturbEachOther(body: String) throws {
        var b = IssueBody(body)
        let (was, before) = (b.description, b.comments.map(\.text))
        b.add(comment: "New\n### 2020-01-01 10:00\nend", at: Date(timeIntervalSince1970: 1_800_000_000))
        var read = IssueBody(b.text)
        #expect(read.description == was && read.comments.count == before.count + 1 && Array(read.comments.map(\.text).dropLast()) == before)
        #expect(read.comments.last?.text.contains("### 2020-01-01 10:00") == true)
        read.description = "Fresh\n\n## Comments\n\ntext"
        let again = IssueBody(read.text)
        #expect(again.comments.map(\.text) == read.comments.map(\.text) && again.description.contains("text"))
        var fewer = again
        let removed = fewer.replace(again.comments.last!, with: nil)
        #expect(removed)
        #expect(IssueBody(fewer.text).comments.map(\.text) == before)
        let missing = fewer.replace(again.comments.last!, with: "x")
        #expect(!missing)
        var edited = again
        let changed = edited.replace(again.comments.last!, with: "Changed")
        #expect(changed)
        #expect(IssueBody(edited.text).comments.last?.text == "Changed")
    }

    @Test(arguments: ["```", "```swift\nlet a = 1", "~~~\ncode", "Words\n\n```\n## Comments\nin code"]) func anOpenCodeBlockLeavesTheCommentsAlone(typed: String) {
        for comment in ["Plain", "With\n```\ncode\n```\nin it", "Left open\n```\ncode"] {
            var b = IssueBody("\nText\n")
            b.add(comment: comment); b.add(comment: "Second")
            let before = b.comments.map(\.text)
            for _ in 0..<3 { b.description = typed; b = IssueBody(b.text) }
            #expect(b.comments.map(\.text) == before && b.description.replacingOccurrences(of: "\\", with: "") == typed)
            b.add(comment: "Third")
            #expect(IssueBody(b.text).comments.map(\.text) == before + ["Third"])
        }
    }

    @Test func anExampleInAFinishedCodeBlockIsNotTheComments() {
        let example = "```\n## Comments\n\n### 2026-12-27 20:20\nHi\n```"
        var b = IssueBody("\n" + example + "\n")
        #expect(b.comments.isEmpty && b.description == example)
        b.add(comment: "Real")
        b = IssueBody(b.text)
        #expect(b.comments.map(\.text) == ["Real"] && b.description == example)
    }

    @Test func aSectionBelowTheCommentsIsNeverTouched() throws {
        let notes = "## Notes\nMine\n\n### 2026 plans\nKeep\n"
        for count in 0...2 {
            let had = (0..<count).map { "### 2026-12-27 20:2\($0)\nNumber \($0)\n\n" }.joined()
            var b = IssueBody("\nText\n\n## Comments\n\n" + had + notes)
            #expect(b.comments.count == count && b.comments.allSatisfy { !$0.text.contains("Mine") })
            b.add(comment: "New")
            #expect(b.text.hasSuffix(notes) && IssueBody(b.text).comments.map(\.text) == (0..<count).map { "Number \($0)" } + ["New"])
            for _ in 0...count {
                b = IssueBody(b.text)
                let first = try #require(b.comments.last), done = b.replace(first, with: nil)
                #expect(done && b.text.hasSuffix(notes))
            }
            #expect(IssueBody(b.text).comments.isEmpty)
        }
    }

    @Test(arguments: ["# Big\ntext", "a\n## Small", "\\# not a heading", "```\n# shell comment\n```", "x\n### 2020-01-01 10:00\ny"]) func headingsInACommentStayInIt(words: String) {
        var b = IssueBody("\nText\n")
        b.add(comment: words); b.add(comment: "Next")
        #expect(IssueBody(b.text).comments.map(\.text) == [words, "Next"])
    }

    @Test func aTitleChangedTwiceKeepsBoth() throws {
        let (box, daemon, i) = try make(NewIssue(title: "One"))
        defer { withExtendedLifetime(box) {} }
        let base = try box.get(i.path)
        var theirs = MarkdownFile(base); theirs.set("title", .string("Theirs"))
        try box.put(i.path, theirs.text)
        // The page keeps the old title as its starting point even when the rest of its text is newer.
        var start = theirs; start.set("title", .string("One"))
        guard case .edits(let r) = daemon.handle(.edit([Edit(path: i.path, base: start.text, properties: ["title": .some(.string("Mine"))])], by: "me")), case .conflict(_, let copy) = r[0] else { throw HubError("No conflict") }
        #expect(try MarkdownFile(box.get(i.path))["title"].text == "Theirs" && MarkdownFile(box.get(copy))["title"].text == "Mine")
    }

    private func make(_ new: NewIssue) throws -> (Sandbox, Daemon, Issue) {
        let box = try Sandbox(), daemon = try Daemon(vault: box.vault, support: box.support)
        _ = daemon.handle(.rebuild)
        guard case .issue(let i) = daemon.handle(.create(new, by: "me")) else { throw HubError("Not made") }
        return (box, daemon, i)
    }

    @Test func aCommentAndAnOutsideDescriptionEditBothSurvive() throws {
        var new = NewIssue(title: "One")
        new.body = "First line\nSecond line\n\nLast line"
        let (box, daemon, i) = try make(new)
        defer { withExtendedLifetime(box) {} } // Its folder goes when it does.
        let base = try box.get(i.path)
        try box.put(i.path, base.replacingOccurrences(of: "First line", with: "First line from Obsidian"))
        let edit = try #require(IssueText.edit(i.path, base) { $0.add(comment: "Hello") })
        guard case .edits(let r) = daemon.handle(.edit([edit], by: "me")), case .saved(_, _, let after) = r[0] else { throw HubError("Not saved") }
        #expect(IssueText.comments(after).map(\.text) == ["Hello"] && IssueText.description(after).hasPrefix("First line from Obsidian"))
        // Its undo takes the comment away and nothing else.
        _ = daemon.handle(.edit(TaskEdits.undoing(r), by: "me"))
        #expect(try IssueText.comments(box.get(i.path)).isEmpty && box.get(i.path).contains("from Obsidian"))
    }

    @Test func theSameLineChangedTwiceKeepsBoth() throws {
        var new = NewIssue(title: "One")
        new.body = "A line"
        let (box, daemon, i) = try make(new)
        defer { withExtendedLifetime(box) {} } // Its folder goes when it does.
        let base = try box.get(i.path)
        try box.put(i.path, base.replacingOccurrences(of: "A line", with: "Theirs"))
        let edit = try #require(IssueText.edit(i.path, base) { $0.description = "Mine" })
        guard case .edits(let r) = daemon.handle(.edit([edit], by: "me")), case .conflict(_, let copy) = r[0] else { throw HubError("No conflict") }
        #expect(try box.get(i.path).contains("Theirs") && box.get(copy).contains("Mine"))
    }

    @Test func typingIsBroughtUpToDate() {
        #expect(IssueText.rebase("a\nb\nc typed", from: "a\nb\nc", onto: "a new\nb\nc") == "a new\nb\nc typed")
        #expect(IssueText.rebase("mine", from: "x", onto: "theirs") == nil)
    }

    @Test func templatesFillAnIssueAndNeverReplaceEachOther() throws {
        var new = NewIssue(title: "Bug: ")
        (new.body, new.priority, new.labels, new.status, new.estimate, new.project) = ("Steps:\n\n- one", .high, ["bug"], "Todo", 2, "website-refresh")
        let (box, daemon, _) = try make(NewIssue(title: "One"))
        defer { withExtendedLifetime(box) {} } // Its folder goes when it does.
        let first = Template.file(name: "Bug report: “É”", new, taken: [])
        #expect(first.path == "Hub/Templates/bug-report-e.md")
        #expect(Template.file(name: "BUG report e", new, taken: [first.path]).path == "Hub/Templates/bug-report-e-2.md")
        guard case .path = daemon.handle(.createFile(path: first.path, text: first.text, by: "me")) else { throw HubError("Not made") }
        #expect(Template.file(name: "../../x", new, taken: []).path == "Hub/Templates/x.md")
        let read = try #require(try daemon.engine.index.templates().first)
        // Spaces at the end of a title don't matter to an issue.
        #expect(read.name == "Bug report: “É”" && read.issue.title.hasPrefix("Bug:") && read.issue.body == new.body && read.issue.labels == ["bug"] && read.issue.priority == .high && read.issue.project == "website-refresh" && read.issue.estimate == 2)
    }

    @Test func draftsAreKeptAndReplaced() throws {
        let (box, daemon, _) = try make(NewIssue(title: "One"))
        defer { withExtendedLifetime(box) {} } // Its folder goes when it does.
        var new = NewIssue(title: "Half")
        for t in ["Half", "Half a thought"] { new.title = t; _ = daemon.handle(.saveDraft(id: "a", json: String(decoding: try JSONEncoder().encode(new), as: UTF8.self))) }
        _ = daemon.handle(.saveDraft(id: Draft.comment(on: "Hub/Issues/HUB-1.md"), json: "Not sent"))
        let drafts = try LocalStore(reading: box.support.appending(path: "local.sqlite")).drafts()
        #expect(drafts.count == 2 && drafts.first { $0.id == "a" }?.issue?.title == "Half a thought")
        #expect(drafts.first { $0.commentPath != nil }?.commentPath == "Hub/Issues/HUB-1.md")
        _ = daemon.handle(.deleteDraft("a"))
        #expect(try daemon.engine.local.drafts().count == 1)
    }

    @Test func historySaysWhatChanged() throws {
        let (box, daemon, i) = try make(NewIssue(title: "One"))
        defer { withExtendedLifetime(box) {} } // Its folder goes when it does.
        _ = daemon.handle(.edit(try TaskEdits.prepare(.priority(.high), seen: [i], index: daemon.engine.index).edits, by: "me"))
        // Straight after creating it, a change is part of creating it.
        #expect(Activity.read(vault: box.vault, path: i.path).map(\.op) == ["create"])
        let log = "Hub/Activity/\(Stamp.day().prefix(7)).jsonl"
        try box.put(log, try box.get(log) + #"{"at":"2099-01-01T10:00:00+11:00","by":"claude","changes":{"labels":[["a"],["a","b"]]},"op":"edit","path":"Hub/Issues/HUB-1.md"}"# + "\nnot json \"Hub/Issues/HUB-1.md\"\n" + #"{"at":"2099-01-01T10:00:00+11:00","by":"me","op":"edit","body":true,"path":"Hub/Issues/HUB-10.md"}"# + "\n")
        let read = Activity.read(vault: box.vault, path: i.path)
        #expect(read.count == 2 && read[1].by == "claude" && read[1].changes == [.init(key: "labels", from: ["a"], to: ["a", "b"])])
    }

    @Test func movingProjectDropsTheOldMilestone() throws {
        var new = NewIssue(title: "One")
        (new.project, new.milestone) = ("alpha", "Beta")
        let (box, daemon, i) = try make(new)
        defer { withExtendedLifetime(box) {} } // Its folder goes when it does.
        let before = try box.get(i.path)
        guard case .edits(let r) = daemon.handle(.edit(try TaskEdits.prepare(.project("omega"), seen: [i], index: daemon.engine.index).edits, by: "me")) else { throw HubError("No results") }
        let now = try #require(try daemon.engine.index.issue(i.id))
        #expect(now.project == "omega" && now.milestone == nil)
        _ = daemon.handle(.edit(TaskEdits.undoing(r), by: "me"))
        #expect(try box.get(i.path) == before)
    }

    @Test func returnCarriesAListOn() {
        #expect(ListItem.next(after: "- one") == .more("- ") && ListItem.next(after: "  * [x] done") == .more("  * [ ] ") && ListItem.next(after: "9. nine") == .more("10. "))
        #expect(ListItem.next(after: "- ") == .end && ListItem.next(after: "- [ ] ") == .end && ListItem.next(after: "plain - text") == .none && ListItem.next(after: "-") == .none)
    }
}
