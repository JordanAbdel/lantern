import AppKit
import HubCore
import SwiftUI

/// Opening, writing and commenting on issues, and keeping what isn't finished.
extension TaskModel {
    static func person(_ s: String) -> String { s.prefix(1).uppercased() + s.dropFirst() }
    static func points(_ e: Double) -> String { "\(e.formatted()) \(e == 1 ? "point" : "points")" }
    static func day(_ s: String) -> String { Day(s)?.date.formatted(.dateTime.day().month(.abbreviated).year()) ?? s }

    // MARK: Opening

    func openIssue(_ path: String, focus: String? = nil) {
        guard let issue = issues.first(where: { $0.path == path }) else { return say("That issue isn’t there any more", problem: true) }
        enter(.tasks)
        peeksSince = nil
        if doc?.path != path {
            leave()
            let new = unsaved.removeValue(forKey: path) ?? IssueDoc(issue, text: (try? index?.text(path)).flatMap(\.self))
            new.follow((try? index?.text(path)).flatMap(\.self))
            new.comment = drafts.first { $0.commentPath == path }?.json ?? new.comment
            doc = new
            readActivity(new)
        }
        if rows.contains(where: { $0.id == path }) { cursor = path }
        self.focus = focus
        if focus == nil { blur?() }
    }

    func closeIssue() {
        guard doc != nil else { return }
        leave()
        doc = nil
        focus = nil
        focusList?()
    }

    /// Saves what the open issue still has to save. If it can't be, it's kept until it can.
    func leave() {
        guard let doc else { return }
        save(doc)
        settleEdit(doc)
        keepComment(doc, now: true)
        if doc.needsSaving { unsaved[doc.path] = doc }
    }

    func readActivity(_ doc: IssueDoc) {
        Task { let found = await Task.detached { Activity.read(vault: HubPaths.vault, path: doc.path) }.value; if doc.activity != found { doc.activity = found } }
    }

    /// Where the open issue is in the list it came from.
    var place: (Int, Int)? {
        let list = rows.compactMap(\.issue)
        return doc.flatMap { d in list.firstIndex { $0.path == d.path } }.map { ($0 + 1, list.count) }
    }

    func conflicts(of issue: Issue) -> [Note] {
        let stem = (issue.path as NSString).deletingPathExtension + " (conflict "
        return conflictFiles.filter { $0.path.hasPrefix(stem) }
    }

    func open(link: String) {
        if link.hasPrefix("[[") {
            let target = linkTarget(link)
            if let i = issues.first(where: { $0.id.caseInsensitiveCompare(target) == .orderedSame }) { return openIssue(i.path) }
            if let note = (try? index?.resolve(target)).flatMap(\.self), note.kind == .reading { return reading.read(note.path, at: link.firstMatch(of: /#\^(h[a-z0-9-]+)/).map { String($0.1) }) }
            guard let note = (try? index?.resolve(target)).flatMap(\.self) else { return say("There’s no note called “\(target)”") }
            if issues.contains(where: { $0.path == note.path }) { openIssue(note.path) } else if projectList.contains(where: { $0.path == note.path }) || cycleList.contains(where: { $0.path == note.path }) { openItem(note.path) } else { obsidian(note.path) }
        } else if let url = URL(string: link), ["http", "https"].contains(url.scheme?.lowercased()) {
            if !SelfTest.asked { NSWorkspace.shared.open(url) }
        } else { say("Lantern can’t open that link") }
    }

    // MARK: Saving what's typed

    func typed(in doc: IssueDoc) {
        guard doc.needsSaving else { return }
        doc.timer?.cancel()
        doc.timer = Task { try? await Task.sleep(for: .milliseconds(800)); if !Task.isCancelled { save(doc) } }
    }

    func save(_ doc: IssueDoc) {
        doc.timer?.cancel()
        if doc.title.allSatisfy(\.isWhitespace) { doc.putTitleBack() }
        // The page says it isn't saved. It's tried again when the helper is back.
        guard helperIsUp, doc.needsSaving, !doc.isSaving else { return }
        doc.isSaving = true
        enqueue { [self] in
            var problems: [String] = []
            let (sent, title, name, id) = (doc.text, doc.newTitle, doc.issue.id, UUID())
            if let title { expect(id, doc.path, .title(title)) }
            if let edit = doc.edit() {
                let (results, error) = await send([edit], &problems)
                switch results.first {
                case .saved(_, _, let after):
                    doc.saved(sent, title, after)
                    let words = edit.body != nil
                    remember(results, title == nil ? "description of \(name)" : words ? "changes to \(name)" : "rename \(name)", joining: title == nil)
                // More was typed meanwhile, so that has to be kept too before the vault's version is shown.
                case .conflict(_, let copy) where doc.text == sent && doc.newTitle == title:
                    if FileManager.default.fileExists(atPath: HubPaths.vault.appending(path: doc.path).path) { doc.reset(to: (try? index?.text(doc.path)).flatMap(\.self)) } else {
                        doc.letGo()
                        problems = ["\(name) was moved or removed. What you typed is in “\(((copy as NSString).lastPathComponent as NSString).deletingPathExtension)”"]
                        if self.doc === doc { closeIssue() }
                    }
                default: break
                }
                if let error { problems.append("\(error)") }
            }
            if title != nil { landed.insert(id) }
            doc.isSaving = false
            // It's tried again every 15 seconds, but said only once. The page goes on showing it.
            if problems.first != doc.problem { finish(problems) }
            doc.problem = doc.needsSaving ? problems.first : nil
            if !doc.needsSaving { if unsaved[doc.path] === doc { unsaved[doc.path] = nil } } else if problems.isEmpty { typed(in: doc) }
            await reloadNow()
        }
    }

    /// Anything that couldn't be saved while the helper was down.
    func saveLeftovers() {
        for d in unsaved.values { save(d) }
        if let doc { save(doc) }
        sendDrafts()
    }

    // MARK: Comments

    func post(_ doc: IssueDoc) {
        let words = doc.comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !doc.isPosting else { return }
        guard helperIsUp else { return say(HubClient.down, problem: true) }
        doc.isPosting = true
        let now = Date.now
        editBody(doc, "comment on") { $0.add(comment: words, at: now) } then: { [self] saved in
            doc.isPosting = false
            guard saved else { return }
            doc.comment = ""
            keepComment(doc, now: true)
            focus = "comment"
        }
    }
    func saveEditedComment(_ doc: IssueDoc) {
        guard let (old, text) = doc.editing else { return }
        let new = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if new.isEmpty { return say("Use Delete to remove a comment") }
        change(old, to: new, in: doc)
    }
    /// Nil deletes it.
    func change(_ comment: IssueBody.Comment, to text: String?, in doc: IssueDoc) {
        editBody(doc, text == nil ? "delete a comment on" : "edit a comment on") {
            if !$0.replace(comment, with: text) { throw HubError("That comment was just changed somewhere else, so it was left alone") }
        } then: { if $0, doc.editing?.old.isSame(as: comment) == true { doc.editing = nil } }
    }
    /// Leaving a comment that was being changed saves the change. If it can't be, the words go in the comment box, which is kept as a draft.
    func settleEdit(_ doc: IssueDoc) {
        guard doc.hasEdit, let (old, text) = doc.editing else { doc.editing = nil; return }
        doc.editing = nil
        let new = IssueDoc.trimmed(text)
        editBody(doc, "edit a comment on") { if !$0.replace(old, with: new) { throw HubError("That comment was just changed somewhere else") } } then: { [self] in if !$0 { putInBox(new, doc) } }
    }
    /// The comment being changed was itself changed or removed in Obsidian.
    func checkEdit(_ doc: IssueDoc) {
        guard !isBusy, let (old, text) = doc.editing, !doc.comments.contains(where: { $0.isSame(as: old) }) else { return }
        let keep = doc.hasEdit
        doc.editing = nil
        if keep { putInBox(IssueDoc.trimmed(text), doc) }
    }
    private func putInBox(_ words: String, _ doc: IssueDoc) {
        // The page may have been closed and opened again since.
        let page = self.doc.flatMap { $0.path == doc.path ? $0 : nil } ?? doc
        let had = page === self.doc ? page.comment : drafts.first { $0.commentPath == doc.path }?.json ?? ""
        page.comment = had.isEmpty ? words : had + "\n\n" + words
        keepComment(page, now: true)
        say("The comment you were changing couldn’t be saved, so your words are in the comment box on \(doc.issue.id)", problem: true)
    }
    /// Starts from the file as it is now, since a comment doesn't depend on what the rest says.
    private func editBody(_ doc: IssueDoc, _ name: String, _ body: @escaping (inout IssueBody) throws -> Void, then: @escaping (Bool) -> Void) {
        enqueue { [self] in
            var problems: [String] = [], saved = false
            do {
                guard let text = try index?.text(doc.path) else { throw HubError("That issue isn’t there any more") }
                if let edit = try IssueText.edit(doc.path, text, body) {
                    let (results, error) = await send([edit], &problems)
                    if case .saved? = results.first { saved = true; remember(results, "\(name) \(issues.first { $0.path == doc.path }?.id ?? "an issue")") }
                    if let error { throw error }
                }
            } catch { problems.append("\(error)") }
            finish(problems)
            if !doc.isSaving { doc.follow((try? index?.text(doc.path)).flatMap(\.self)) }
            then(saved)
            await reloadNow()
        }
    }

    // MARK: Drafts

    func keepComment(_ doc: IssueDoc, now: Bool = false) {
        let id = Draft.comment(on: doc.path), empty = doc.comment.allSatisfy(\.isWhitespace)
        guard empty ? drafts.contains(where: { $0.id == id }) : drafts.first(where: { $0.id == id })?.json != doc.comment else { if now { sendDrafts() }; return }
        keep(id, empty ? nil : doc.comment, now: now)
    }

    private static func json(_ new: NewIssue) -> String { String(decoding: (try? JSONEncoder().encode(new)) ?? Data(), as: UTF8.self) }

    /// Called as the dialog changes, so quitting or a crash loses nothing.
    func keepComposer(now: Bool = false) {
        guard let c = composer, !c.isSending else { return }
        keep(c.draft ?? Draft.open, c.isEmpty ? nil : Self.json(c.new), now: now)
    }

    func resume(_ draft: Draft) {
        if let path = draft.commentPath { return openIssue(path, focus: "comment") }
        guard let issue = draft.issue else { return say("This draft can’t be read", problem: true) }
        show(Composer(issue, draft: draft.id == Draft.open ? nil : draft.id, status: startingStatus))
    }
    func discard(_ draft: Draft) {
        let at = drafts.firstIndex(of: draft) ?? 0
        keep(draft.id, nil, now: true)
        if let path = draft.commentPath { unsaved[path]?.comment = ""; if doc?.path == path { doc?.comment = "" } }
        remember(.keepDraft(draft), "discard a draft")
        draftCursor = drafts.indices.contains(at) ? drafts[at].id : drafts.last?.id
        say("Draft discarded. ⌘Z brings it back.")
    }

    // MARK: New issues

    /// New issues join the list that's open, so they don't vanish as soon as they're made.
    private var startingStatus: String {
        let first = page.isIssues && tab == .active ? workspace.first(.unstarted) : workspace.first(.backlog)
        return (first ?? workspace.statuses.first)?.name ?? "Backlog"
    }

    func compose(in groups: [IssueGroup] = [], template: Template? = nil, under parent: Issue? = nil) {
        guard composer == nil else { return }
        var left = drafts.first { $0.id == Draft.open }?.issue
        // An issue that was left half-written is for something else, so it joins the drafts.
        if let old = left, let parent, old.parent != parent.id { keep(UUID().uuidString, Self.json(old), now: true); keep(Draft.open, nil, now: true); left = nil }
        var new = left ?? NewIssue(title: "")
        if left == nil {
            if page == .mine { new.assignee = "me" }
            if let project { new.project = project.name }
            if let cycle, cycle.phase(today) != .past { new.cycle = cycle.name }
        }
        if left == nil, let parent {
            // Like Linear: not the labels, and the cycle only for work that's planned or under way.
            (new.parent, new.priority, new.project) = (parent.id, parent.priority, parent.project)
            (new.assignee, new.cycle) = (parent.assignee?.lowercased() == "me" ? "me" : nil, tab == .active || workspace.category(startingStatus) != .backlog ? parent.cycle : nil)
        }
        let c = Composer(new, status: startingStatus)
        if parent != nil { c.makesMore = true }
        for g in groups { if let change = g.change(for: c.issue) { c.issue = change.applied(to: c.issue) } }
        if let template { c.apply(template) }
        show(c)
    }
    func keepAsDraft(_ new: NewIssue) { keep(UUID().uuidString, Self.json(new), now: true) }
    /// With something already in it. One that was left half-written joins the drafts.
    func compose(from new: NewIssue) {
        guard composer == nil else { return }
        if let old = drafts.first(where: { $0.id == Draft.open })?.issue { keep(UUID().uuidString, Self.json(old), now: true); keep(Draft.open, nil, now: true) }
        show(Composer(new, status: workspace.first(.backlog)?.name ?? "Backlog"))
    }
    private func show(_ c: Composer) { peeksSince = nil; showsHelp = false; composer = c; focus = "title" }

    /// Clicking away. What's written is there again next time.
    func hideComposer() {
        keepComposer(now: true)
        composer = nil
        focusList?()
    }
    /// Esc and the close button.
    func leaveComposer() {
        guard let c = composer, !c.isSending else { return }
        if c.isEmpty || c.draft != nil { hideComposer() } else { blur?(); c.asks = true }
    }
    func saveAsDraft() {
        guard let c = composer, !c.isEmpty else { return }
        if c.draft == nil { keep(UUID().uuidString, Self.json(c.new), now: true); keep(Draft.open, nil, now: true) } else { keepComposer(now: true) }
        composer = nil
        focusList?()
        say("Saved in Drafts")
    }
    func discardComposer() {
        guard let c = composer else { return }
        let old = Draft(id: c.draft ?? UUID().uuidString, json: Self.json(c.new), updated: .now)
        keep(c.draft ?? Draft.open, nil, now: true)
        composer = nil
        focusList?()
        remember(.keepDraft(old), "discard a draft")
        say("Draft discarded. ⌘Z brings it back.")
    }

    /// Cmd+Enter: whichever box is being written in, or the dialog.
    func submit() {
        guard let c = composer else { if let doc { post(doc) }; return }
        guard !c.isSending, !c.asks else { return }
        guard !c.issue.title.allSatisfy(\.isWhitespace) else { focus = "title"; return say("Give it a title first") }
        guard helperIsUp else { return say(HubClient.down, problem: true) }
        // Before sending, so a crash straight after leaves a draft and not nothing.
        keepComposer(now: true)
        c.isSending = true
        enqueue { [self] in
            do {
                guard case .issue(let made) = try await client.send(.create(c.new, by: "me")) else { throw HubError("hubd gave an answer that wasn’t expected") }
                remember(.archive([made.path]), "create \(made.id)")
                keep(c.draft ?? Draft.open, nil, now: true)
                if c.makesMore {
                    let next = Composer(c.new, status: c.issue.status)
                    (next.issue.title, next.text, next.makesMore, next.isWide) = ("", "", true, c.isWide)
                    composer = next
                    focus = "title"
                } else if composer === c { composer = nil; focusList?() }
                say("\(made.id) created", open: made.path)
            } catch { c.isSending = false; say("\(error)", problem: true) }
            await reloadNow()
        }
    }

    func use(_ t: Template) { if let c = composer { c.apply(t); focus = c.issue.title.isEmpty ? "title" : "body" } else { compose(template: t) } }

    func saveTemplate(_ name: String, _ issue: Issue) {
        var new = NewIssue(title: issue.title)
        if let c = composer { new = c.new } else {
            (new.status, new.priority, new.estimate, new.labels, new.project, new.assignee) = (issue.status, issue.priority, issue.estimate, issue.labels, issue.project, issue.assignee)
            new.body = (try? index?.text(issue.path)).flatMap(\.self).map(IssueText.description) ?? ""
        }
        let (path, text) = Template.file(name: name, new, taken: Set(templates.map(\.path)))
        guard helperIsUp else { return say(HubClient.down, problem: true) }
        enqueue { [self] in
            do { try await client.send(.createFile(path: path, text: text, by: "me")); remember(.archive([path]), "save the template \(name)"); say("Saved the template “\(name)”") } catch { say("\(error)", problem: true) }
            await reloadNow()
        }
    }

    func archive(_ paths: [String], named: String) {
        guard helperIsUp else { return say(HubClient.down, problem: true) }
        if let doc, paths.contains(doc.path) { closeIssue() }
        enqueue { [self] in
            do { let (back, problem) = try await run(.archive(paths)); remember(back, "archive \(named)"); if let problem { say(problem, problem: true) } else { say("Archived \(named). ⌘Z brings it back.") } } catch { say("\(error)", problem: true) }
            await reloadNow()
        }
    }

    // MARK: Quitting

    var hasLoose: Bool { doc.map { $0.needsSaving || $0.hasEdit } ?? false || !unsaved.isEmpty || hasUnsentDrafts || isBusy || plan?.isDirty == true || !unsavedPlans.isEmpty || reading.hasUnsaved }
    /// What to say when quitting would lose something.
    var looseReason: String { !helperIsUp ? "The background helper isn’t answering." : ([doc].compactMap(\.self) + unsaved.values).lazy.compactMap(\.problem).first ?? "Lantern is still saving." }
    /// Saves everything that's still on its way. False if something couldn't be.
    func saveEverything() async -> Bool {
        leave()
        savePlan()
        for d in unsavedPlans.values { savePlan(d) }
        reading.saveNotes()
        keepComposer(now: true)
        sendDrafts()
        for _ in 0..<500 where hasLoose { try? await Task.sleep(for: .milliseconds(10)) }
        return !hasLoose
    }
}

extension TaskModel {
    /// A text box has taken the keyboard. Hands it whatever was typed on the way.
    func tookFocus() -> String {
        let typed = early
        focus = nil
        return typed
    }
}
