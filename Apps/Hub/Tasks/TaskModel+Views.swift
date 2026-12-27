import HubCore
import SwiftUI

/// Filters, display options, saved views and moving issues about.
extension TaskModel {
    /// Changes the filter or the display. A saved view keeps its own until it's saved.
    func set(_ change: (inout ViewSettings) -> Void) {
        var new = settings
        change(&new)
        guard new != settings else { return }
        settings = new
        show()
        guard page != .view, !SelfTest.asked, let json = try? JSONEncoder().encode(new) else { return }
        let (client, key) = (client, "settings:" + page.rawValue)
        Task.detached { _ = try? client.call(.setState(key: key, value: String(decoding: json, as: UTF8.self))) }
    }

    var isEdited: Bool { page == .view && settings != base }

    /// Back to what the view's file says.
    func resetView() { if let now = savedView, !now.isUnread { base = now.settings }; set { $0 = base } }

    func hide(column: IssueGroup) { set { if !$0.display.hidden.contains(column.id) { $0.display.hidden.append(column.id) } } }

    // MARK: Saved views

    /// What's on screen as settings that stand by themselves. My Issues and the Active and Backlog tabs become filters.
    var wholeSettings: ViewSettings {
        var s = settings, extra: [FilterNode] = []
        if page == .mine { extra.append(.one(.init(.assignee, .is, ["me"]))) }
        if let p = project { extra.append(.one(.init(.project, .is, [p.name]))) }
        if let c = cycle { extra.append(.one(.init(.cycle, .is, [c.name]))) }
        if page != .view, tab != .all { extra.append(.one(.init(.kind, .is, tab == .active ? ["unstarted", "started"] : ["backlog"]))) }
        guard !extra.isEmpty else { return s }
        let old: [FilterNode] = s.filter.of.isEmpty ? [] : s.filter.all ? s.filter.of : [.group(s.filter)]
        s.filter = FilterGroup(extra + old)
        return s
    }

    func saveView(as name: String) {
        guard helperIsUp else { return say(HubClient.down, problem: true) }
        let whole = wholeSettings, (path, text) = SavedView.file(name: name, whole, taken: Set(savedViews.map(\.path)))
        enqueue { [self] in
            do {
                try await client.send(.createFile(path: path, text: text, by: "me"))
                remember(.archive([path]), "save the view \(name)")
                // What it came from goes back to how it was.
                if page == .view { resetView() }
                add(SavedView(MarkdownFile(text), path: path))
                go(.view, .all, view: path)
                say("Saved the view “\(name)”")
            } catch { say("\(error)", problem: true) }
            await reloadNow()
        }
    }

    /// Writes what's changed to the open view's file.
    func saveView(name: String? = nil) {
        guard let view = savedView else { return }
        guard helperIsUp else { return say(HubClient.down, problem: true) }
        let new = name == nil ? settings : base, from = base
        if view.isUnread { return say("That view’s file can’t be read just now", problem: true) }
        guard name.map({ $0 != view.name }) ?? (new != base) else { return say("Nothing to save") }
        enqueue { [self] in
            var problems: [String] = []
            do {
                guard let text = try index?.text(view.path) else { throw HubError("That view is gone") }
                var edit = try SavedView.save(view.path, text, new, from: from)
                if let name { edit = Edit(path: view.path, base: text); edit?.properties["title"] = .some(.string(name)) }
                guard let edit else { return reload() }
                let (results, error) = await send([edit], &problems)
                remember(results, name == nil ? "save the view \(view.name)" : "rename the view \(view.name)")
                if let error { throw error }
                if problems.isEmpty {
                    if name == nil { base = new }
                    say(name.map { "Renamed to “\($0)”" } ?? "Saved “\(view.name)”")
                }
            } catch { problems.append("\(error)") }
            finish(problems)
            await reloadNow()
        }
    }

    // MARK: Moving issues

    /// Puts issues in a group and at a place in it. `cell` is what's there now, and `at` counts from its top.
    func drop(_ moving: [Issue], into groups: [IssueGroup], _ cell: [Issue], at: Int) {
        if let g = groups.first(where: { $0.by == .parent }), let to = g.value, let i = moving.first(where: { $0.id != to && Arrange.isUnder(to, $0.id, in: issues) }) {
            return say("\(to) is under \(i.id), so it can’t be its parent as well", problem: true)
        }
        let paths = Set(moving.map(\.path)), rest = cell.filter { !paths.contains($0.path) }
        var changes: [(seen: Issue, change: IssueChange)] = moving.map { i in
            // A group that already holds it changes nothing, not even the capitals of a label.
            (i, .many(groups.filter { Arrange.value(i, $0.by, context) != $0.value }.compactMap { $0.change(for: i) }))
        }
        if settings.display.order == .manual {
            for (issue, sort) in Arrange.places(moving, in: rest, at: at - cell.prefix(at).count { paths.contains($0.path) }) {
                if let n = changes.firstIndex(where: { $0.seen.path == issue.path }), case .many(let list) = changes[n].change { changes[n].change = .many(list + [.sort(sort)]) } else { changes.append((issue, .sort(sort))) }
            }
        }
        make(changes, "move \(moving.count == 1 ? moving[0].id : "\(moving.count) issues")")
    }

    /// Moves the chosen issues within their group. `to` gets how many are above them now and how many there are.
    func reorder(_ to: (Int, Int) -> Int) {
        guard settings.display.order == .manual else { return say("Set the ordering to Manual first (⇧V). Then issues can be moved by hand.") }
        guard let cursor, let cell = cells().first(where: { $0.contains { $0.path == cursor } }) else { return }
        let chosen = Set(targets.map(\.path)), moving = cell.filter { chosen.contains($0.path) }
        guard let first = cell.firstIndex(where: { chosen.contains($0.path) }), !moving.isEmpty else { return say("The selected issues are in another group") }
        let rest = cell.filter { !chosen.contains($0.path) }
        let at = to(first, rest.count)
        guard rest[..<at] + moving + rest[at...] != cell[...] else { return }
        drop(moving, into: [], rest, at: at)
    }
    private func cells() -> [[Issue]] { board.map { $0.cells.flatMap(\.self) } ?? sections.flatMap { s in s.subs.isEmpty ? [s.issues] : s.subs.map(\.issues) } }

    /// The groups a list heading stands for and what's in it. With no headings, everything.
    func group(_ key: String?) -> (groups: [IssueGroup], issues: [Issue])? {
        for s in sections {
            if key == nil || key == s.id { return (key == nil ? [] : [s.group], s.issues) }
            if let sub = s.subs.first(where: { s.id + "/" + $0.id == key }) { return ([s.group, sub.group], sub.issues) }
        }
        return nil
    }

    // MARK: Display options by keyboard

    func turn(_ by: Int) {
        func next<T: CaseIterable & Equatable>(_ v: T, not: T? = nil) -> T {
            let all = T.allCases.filter { $0 != not }
            return all[((all.firstIndex(of: v) ?? 0) + by + all.count) % all.count]
        }
        set { s in
            switch DisplayRow.all[displayRow] {
            case .layout: s.display.isBoard.toggle()
            case .group: s.display.group = next(s.display.group)
            case .sub: s.display.sub = next(s.display.sub)
            case .order: s.display.order = next(s.display.order)
            case .reversed: s.display.isReversed.toggle()
            case .subIssues: s.display.subIssues.toggle()
            case .empty: s.display.empty = !s.display.showsEmpty
            case .property(let p): s.display.toggle(p)
            }
        }
    }
}

/// Everything in the display options, in the order the arrows go through it.
enum DisplayRow: Hashable {
    case layout, group, sub, order, reversed, subIssues, empty, property(Property)
    static let all: [DisplayRow] = [.layout, .group, .sub, .order, .reversed, .subIssues, .empty] + Property.allCases.map(DisplayRow.property)
}
