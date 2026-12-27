import AppKit
import HubCore
import Observation
import SwiftUI

enum Shelf: String, CaseIterable, Identifiable {
    case inbox = "Inbox", later = "Later", archive = "Archive", highlights = "Highlights", review = "Daily review"
    var id: String { rawValue }
    var symbol: String { switch self { case .inbox: "tray"; case .later: "clock"; case .archive: "archivebox"; case .highlights: "highlighter"; case .review: "rectangle.on.rectangle.angled" } }
    var status: ReadingStatus? { ReadingStatus(name: rawValue) }
}

/// What the keys do in Reading. The shortcut sheet and the command menu show these too.
enum ReadingKey: String, CaseIterable {
    case down, up, open, back, save, highlight, note, issue, inbox, later, archive, original, again, details, find, soon, good, longer, remove
    var title: String {
        switch self {
        case .down: "Next"; case .up: "Previous"; case .open: "Read"; case .back: "Back"; case .save: "Save an article"
        case .highlight: "Highlight, or remove one"; case .note: "Write a note"; case .issue: "Make an issue from it"
        case .inbox: "Move to Inbox"; case .later: "Move to Later"; case .archive: "Move to Archive"; case .original: "Open the original page"; case .again: "Read the page again"
        case .details: "Show or hide details"; case .find: "Find in the article"; case .soon: "Review: soon"; case .good: "Review: good"; case .longer: "Review: much later"; case .remove: "Remove from Reading"
        }
    }
    var keys: [String] {
        switch self {
        case .down: ["j", "down"]; case .up: ["k", "up"]; case .open: ["return"]; case .back: ["esc"]; case .save: ["s"]
        case .highlight: ["h"]; case .note: ["n"]; case .issue: ["c"]; case .inbox: ["i"]; case .later: ["l"]; case .archive: ["e"]; case .original: ["o"]; case .again: ["r"]
        case .details: ["cmd+i"]; case .find: ["cmd+f"]; case .soon: ["1"]; case .good: ["2"]; case .longer: ["3"]; case .remove: ["cmd+delete"]
        }
    }
    var symbol: String {
        switch self {
        case .open: "book"; case .save: "link.badge.plus"; case .highlight: "highlighter"; case .note: "text.bubble"; case .issue: "square.and.pencil"; case .inbox: "tray"; case .later: "clock"; case .archive, .remove: "archivebox"
        case .original: "safari"; case .again: "arrow.clockwise"; case .details: "sidebar.right"; case .find: "magnifyingglass"; default: "arrow.right"
        }
    }
}

/// The article that's open.
@Observable final class OpenArticle {
    let path: String
    /// What's drawn, and the words it was drawn from.
    var page: ArticlePage?
    @ObservationIgnored var markdown = ""
    /// The paragraph the keys are on.
    var at = 0
    init(_ path: String) { self.path = path }
}

/// Reading and Today. Reads the index; changes go through the task model's queue, so undo covers both.
@Observable final class ReadingModel {
    unowned let hub: TaskModel
    private(set) var articles: [Article] = []
    private(set) var isLoaded = false
    var shelf = Shelf.inbox
    /// The highlighted article, or highlight, by its path or mark.
    var cursor: String?
    var open: OpenArticle?
    private(set) var timings: [String: ReviewTiming] = [:]
    /// Notes being typed that aren't in a file yet, by highlight.
    struct NoteDraft { var path: String, highlight: Highlight, text: String, isSaved = false }
    var notes: [String: NoteDraft] = [:]
    /// The note with the keyboard. What's in its box is never swapped for what's in the file.
    @ObservationIgnored private var editing: String?
    var hasUnsaved: Bool { notes.values.contains { !$0.isSaved } }
    private(set) var isFetching = 0
    var todayCursor: String?
    @ObservationIgnored var places: [String: Int] = [:]
    @ObservationIgnored private var timer: Task<Void, Never>?
    @ObservationIgnored private var asked = 0
    /// The text that's on screen.
    @ObservationIgnored weak var reader: ReaderText?

    init(_ hub: TaskModel) { self.hub = hub }

    // MARK: Reading the index

    func reload() {
        guard let index = hub.index else { return }
        asked += 1
        let mine = asked
        Task {
            let (found, times) = await Task.detached { ((try? index.articles()), (try? LocalStore(reading: HubPaths.local))?.reviewsOrNone) }.value
            guard mine == asked else { return }
            if let times, times != timings { timings = times }
            if let found, found != articles { articles = found }
            if !isLoaded { isLoaded = true }
            for (id, n) in notes where n.isSaved && id != editing { notes[id] = nil }
            follow()
        }
    }
    private func follow() {
        keepCursor()
        guard let open else { return }
        guard article(open.path) != nil else { self.open = nil; return hub.say("That article was moved or removed") }
        read(open)
    }
    /// Draws the article, and draws it again only if its words changed.
    private func read(_ open: OpenArticle) {
        guard let index = hub.index, let a = article(open.path) else { return }
        let look = ArticleLook()
        Task {
            let old = open.page == nil ? nil : open.markdown
            let (text, page) = await Task.detached { () -> (String, ArticlePage?) in
                let text = ArticleBody(MarkdownFile((try? index.text(a.path)) ?? "").body).text
                return (text, text == old ? nil : ArticlePage(a, text, look))
            }.value
            guard self.open === open else { return }
            if let page { open.markdown = text; open.page = page; open.at = min(places[a.path] ?? 0, max(0, page.paragraphs.count - 1)) }
            reader?.paint(a.highlights)
        }
    }

    func article(_ path: String) -> Article? { articles.first { $0.path == path } }
    var shown: [Article] { shelf.status.map { s in articles.filter { $0.status == s } } ?? [] }
    var allHighlights: [ReviewItem] { articles.flatMap { a in a.highlights.map { ReviewItem(highlight: $0, article: a) } } }
    var left: [ReviewItem] { DailyReview.left(articles, timings, today: hub.today) }
    var reviewedToday: Int { let t = hub.today; return allHighlights.count { timings[$0.id]?.last == t } }
    private var ids: [String] { shelf == .highlights ? allHighlights.map(\.id) : shown.map(\.path) }
    /// The one the keys act on.
    var current: Article? { open.flatMap { article($0.path) } ?? (shelf == .review ? left.first?.article : shelf == .highlights ? allHighlights.first { $0.id == cursor }?.article : cursor.flatMap(article)) }
    private func keepCursor(was: Int? = nil) { let now = ids; if cursor.map({ !now.contains($0) }) ?? true { cursor = now.isEmpty ? nil : now[min(was ?? 0, now.count - 1)] } }

    // MARK: Moving about

    func go(_ s: Shelf) { close(); shelf = s; keepCursor(); hub.focusList?() }
    func read(_ path: String, at highlight: String? = nil) {
        guard article(path) != nil else { return hub.say("That article isn’t there any more", problem: true) }
        hub.enter(.reading)
        if open?.path != path { close(); let o = OpenArticle(path); open = o; read(o) }
        guard let highlight, let o = open else { return }
        Task {
            for _ in 0..<200 where o.page == nil || reader == nil || reader?.page !== o.page { try? await Task.sleep(for: .milliseconds(10)) }
            if open === o { reader?.show(highlight) }
        }
    }
    func close() {
        guard let open else { return }
        places[open.path] = open.at
        saveNotes()
        self.open = nil
        if ids.contains(open.path) { cursor = open.path }
        hub.focusList?()
    }
    private func move(_ by: Int) {
        if open != nil { reader?.step(by); return }
        let list = ids
        guard !list.isEmpty else { return }
        cursor = list[cursor.flatMap(list.firstIndex).map { min(max($0 + by, 0), list.count - 1) } ?? 0]
    }

    /// True if the key meant something here.
    func press(_ key: String, isRepeat: Bool) -> Bool {
        if hub.shell.space == .today { return pressToday(key, isRepeat) }
        guard let k = ReadingKey.allCases.first(where: { $0.keys.contains(key) }) else { return false }
        if isRepeat, k != .down, k != .up { return true }
        // With nothing open, Esc and Find have nothing to act on.
        if open == nil, k == .find || k == .back { return k == .back }
        perform(k)
        return true
    }
    func perform(_ k: ReadingKey) {
        switch k {
        case .down: move(1)
        case .up: move(-1)
        case .open:
            if shelf == .highlights, open == nil { if let i = allHighlights.first(where: { $0.id == cursor }) { read(i.article.path, at: i.id) } } else if shelf == .review, open == nil { if let i = left.first { read(i.article.path, at: i.id) } } else if open == nil, let a = current { read(a.path) }
        case .back: close()
        case .save: hub.palette = .saveArticle(hub)
        case .inbox: put(.inbox)
        case .later: put(.later)
        case .archive: put(.archive)
        case .original: if let s = current?.source, let u = PageFetcher.address(s), !SelfTest.asked { NSWorkspace.shared.open(u) }
        case .again: if let a = current { fetchAgain(a) }
        case .details: withAnimation(.easeOut(duration: 0.16)) { hub.shell.showsDetails.toggle() }
        case .find: reader?.showFind()
        case .highlight: toggleHighlight()
        case .note: writeNote()
        case .issue: makeIssue()
        case .soon: grade(.soon)
        case .good: grade(.good)
        case .longer: grade(.later)
        case .remove: if let a = current { if open != nil { close() }; hub.archive([a.path], named: "the article \(a.title)") }
        }
    }

    // MARK: Changing

    /// Works the change out from the file as it is when its turn comes.
    private func edit(_ path: String, _ title: String, joining: Bool = false, then: @escaping () -> Void = {}, _ change: @escaping (inout MarkdownFile) throws -> Void) {
        guard hub.helperIsUp else { return hub.say(HubClient.down, problem: true) }
        hub.enqueue { [self] in
            var problems: [String] = []
            do {
                guard let index = hub.index, let text = try index.text(path) else { throw HubError("That article isn’t there any more") }
                var file = MarkdownFile(text)
                let old = file
                try change(&file)
                var e = Edit(path: path, base: text)
                if file.body != old.body { e.body = file.body }
                for k in file.keys where file[k] != old[k] { e.properties[k] = file[k] }
                if e.body != nil || !e.properties.isEmpty {
                    let (results, error) = await hub.send([e], &problems)
                    hub.remember(results, title, joining: joining)
                    if let error { throw error }
                    if results.first?.wrote == true { then() }
                } else { then() }
            } catch { problems.append("\(error)") }
            hub.finish(problems)
            await hub.reloadNow()
        }
    }
    func put(_ s: ReadingStatus) {
        guard let a = current, a.status != s else { return }
        guard hub.helperIsUp else { return hub.say(HubClient.down, problem: true) }
        let was = ids.firstIndex(of: a.path)
        // Shown at once. The next read brings back whatever the file says.
        if let n = articles.firstIndex(where: { $0.path == a.path }) { articles[n].status = s }
        if open == nil { keepCursor(was: was) }
        hub.say("Moved to \(s.rawValue)")
        edit(a.path, "move \(a.title) to \(s.rawValue)") { $0.set("status", .string(s.rawValue)) }
    }

    /// Highlights what's selected, or the paragraph the keys are on. On one that's highlighted, takes it off.
    @discardableResult private func toggleHighlight(keeping: Bool = false) -> Highlight? {
        if open == nil {
            guard !keeping, shelf == .highlights, let i = allHighlights.first(where: { $0.id == cursor }) else { return nil }
            remove(i.highlight, from: i.article.path)
            return nil
        }
        guard let open, let reader, let a = article(open.path) else { return nil }
        if let id = reader.highlightHere, let h = a.highlights.first(where: { $0.id == id }) {
            if keeping { return h }
            remove(h, from: a.path)
            return nil
        }
        guard let (quote, n) = reader.quote else { hub.say("Select some words first"); return nil }
        guard hub.helperIsUp else { hub.say(HubClient.down, problem: true); return nil }
        let h = Highlight(id: Highlight.newID(n), quote: quote)
        if let at = articles.firstIndex(where: { $0.path == a.path }) { articles[at].highlights.append(h); reader.paint(articles[at].highlights) }
        edit(a.path, "highlight") { $0.body = ArticleBody($0.body).adding(h) }
        return h
    }
    func remove(_ h: Highlight, from path: String) {
        notes[h.id] = nil
        edit(path, "remove a highlight") { f in if let b = ArticleBody(f.body).replacing(h.id, with: nil) { f.body = b } }
    }
    private func writeNote() {
        if open == nil { if let i = shelf == .review ? left.first : allHighlights.first(where: { $0.id == cursor }) { read(i.article.path, at: i.id); hub.shell.showsDetails = true; hub.focus = "note:" + i.id }; return }
        guard let h = toggleHighlight(keeping: true) else { return }
        hub.shell.showsDetails = true
        hub.focus = "note:" + h.id
    }
    func noteText(_ h: Highlight) -> String { notes[h.id]?.text ?? h.note }
    func typed(_ text: String, on h: Highlight, in path: String) {
        guard text != noteText(h) else { return }
        editing = h.id
        if notes[h.id] == nil { notes[h.id] = NoteDraft(path: path, highlight: h, text: text) } else { notes[h.id]!.text = text; notes[h.id]!.isSaved = false }
        timer?.cancel()
        timer = Task { try? await Task.sleep(for: .milliseconds(800)); if !Task.isCancelled { saveNotes() } }
    }
    func leftNote() { editing = nil; saveNotes(); reload() }
    /// Kept until they're in the file, even if the article is closed or the helper is down.
    func saveNotes() {
        guard hub.helperIsUp else { return }
        for (id, n) in notes where !n.isSaved {
            let text = n.text
            if isLoaded, let index = hub.index, (try? index.text(n.path)) == .some(.none) {
                // The article has gone, so the words go where they can be found.
                var new = NewIssue(title: "Note on “\(n.highlight.quote.prefix(60))”")
                new.body = text + "\n\n" + n.highlight.quoted
                hub.keepAsDraft(new)
                notes[id] = nil
                hub.say("The article was moved or removed. Your note is in Drafts.", problem: true)
                continue
            }
            edit(n.path, "note", joining: true, then: { [self] in notes[id]?.highlight.note = text.trimmingCharacters(in: .whitespacesAndNewlines); if notes[id]?.text == text { notes[id]?.isSaved = true } }) { f in
                let body = ArticleBody(f.body)
                var h = body.highlights.first { $0.id == id } ?? n.highlight
                // Changed in Obsidian as well: both stay.
                h.note = h.note != n.highlight.note && h.note != text && !h.note.isEmpty ? h.note + "\n\n" + text : text
                // If the highlight was taken out elsewhere, the words bring it back.
                f.body = body.replacing(id, with: h) ?? body.adding(h)
            }
        }
    }

    /// Opens a new issue that quotes the highlight and links back to it.
    private func makeIssue() {
        let item: ReviewItem? = open == nil ? (shelf == .review ? left.first : shelf == .highlights ? allHighlights.first { $0.id == cursor } : nil) : article(open!.path).flatMap { a in toggleHighlight(keeping: true).map { ReviewItem(highlight: $0, article: a) } }
        guard let item else { return hub.perform(.newIssue) }
        hub.compose(from: Self.issue(item))
    }
    static func issue(_ i: ReviewItem) -> NewIssue {
        let first = i.highlight.quote.split(separator: "\n").first.map(String.init) ?? ""
        var new = NewIssue(title: first.count <= 90 ? first : (first.prefix(90).split(separator: " ").dropLast().joined(separator: " ") + "…"))
        new.body = i.highlight.quoted + "\n\nFrom [[\(i.article.name)#^\(i.highlight.id)|\(i.article.title.filter { !"[]|".contains($0) })]]"
        return new
    }

    func save(_ url: URL) {
        isFetching += 1
        hub.say("Saving \(url.host() ?? "the page")…")
        let client = hub.client
        Task {
            defer { isFetching -= 1 }
            do {
                guard case .article(let a) = try await client.send(.saveArticle(url: url.absoluteString, by: "me"), timeout: 60) else { throw HubError("hubd gave an answer that wasn’t expected") }
                if a.isNew { hub.remember(.archive([a.path]), "save \(a.title)") }
                await hub.reloadNow()
                hub.say(!a.isNew ? "Already saved: \(a.title)" : a.incomplete.map { "Saved the link only. \($0)." } ?? "Saved \(a.title)", problem: a.isNew && a.incomplete != nil)
            } catch { hub.say("\(error)", problem: true) }
        }
    }
    func fetchAgain(_ a: Article) {
        guard a.incomplete != nil else { return hub.say("The whole article is here already") }
        isFetching += 1
        hub.say("Reading the page again…")
        let client = hub.client
        Task {
            defer { isFetching -= 1 }
            do { try await client.send(.refetchArticle(path: a.path, by: "me"), timeout: 60); await hub.reloadNow(); hub.say("Read the page") } catch { hub.say("\(error)", problem: true) }
        }
    }

    // MARK: Review

    func grade(_ g: ReviewTiming.Grade) {
        guard shelf == .review, open == nil, let i = left.first else { return }
        guard hub.helperIsUp else { return hub.say(HubClient.down, problem: true) }
        let t = ReviewTiming.next(timings[i.id], g, today: hub.today)
        timings[i.id] = t
        let client = hub.client
        hub.enqueue { [self] in
            do { try await client.send(.review(highlight: i.id, due: t.due.description, interval: t.interval, ease: t.ease)) } catch { hub.say("\(error)", problem: true); reload() }
        }
    }

    // MARK: Today

    var today: DailyNote.Lists { DailyNote.Lists(issues: hub.issues, workspace: hub.workspace, review: left, today: hub.today) }
    private func pressToday(_ key: String, _ isRepeat: Bool) -> Bool {
        let l = today, list = (l.due + l.inProgress + l.stalled).map(\.path) + (l.review.isEmpty ? [] : ["review"])
        // An issue can be due and in progress. The first place it shows is the one the keys stop at.
        var seen: Set<String> = []
        let stops = list.filter { seen.insert($0).inserted }
        switch key {
        case "j", "down", "k", "up":
            guard !stops.isEmpty else { return true }
            let by = key == "j" || key == "down" ? 1 : -1
            todayCursor = stops[todayCursor.flatMap(stops.firstIndex).map { min(max($0 + by, 0), stops.count - 1) } ?? 0]
        case "return": if !isRepeat, let c = todayCursor, stops.contains(c) { openToday(c) }
        case "o": if !isRepeat { openNote() }
        default: return false
        }
        return true
    }
    func openToday(_ id: String) { if id == "review" { hub.enter(.reading); go(.review) } else { hub.openIssue(id) } }
    /// Makes today's note if there isn't one, or brings it up to date.
    func openNote() {
        let client = hub.client
        Task {
            do {
                guard case .path(let path) = try await client.send(.daily) else { throw HubError("hubd gave an answer that wasn’t expected") }
                hub.obsidian(path)
            } catch { hub.say("\(error)", problem: true) }
        }
    }
}

extension Highlight {
    /// As a Markdown quote.
    var quoted: String { Article.quoted(quote) }
}
private extension LocalStore { nonisolated var reviewsOrNone: [String: ReviewTiming]? { try? reviews() } }

extension Palette {
    static func saveArticle(_ m: TaskModel) -> Palette {
        Palette("Save an article", "Paste a web address") { q in
            guard let url = PageFetcher.address(q) else { return [] }
            return [Item(id: "save", title: "Save \(url.host() ?? q)", detail: url.path, keys: "↩", icon: .symbol("link.badge.plus")) { m.reading.save(url) }]
        }
    }
}
