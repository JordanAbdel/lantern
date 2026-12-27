import Foundation

/// A stage of a project. In the file it's "Beta | 2027-03-01", or just "Beta".
public struct Milestone: Hashable, Sendable {
    public var name: String, target: Day?
    public init(_ name: String, target: Day? = nil) { (self.name, self.target) = (name, target) }
    init(line: String) {
        if let cut = line.lastIndex(of: "|"), let day = Day(line[line.index(after: cut)...].trimmingCharacters(in: .whitespaces)) {
            self.init(line[..<cut].trimmingCharacters(in: .whitespaces), target: day)
        } else { self.init(line.trimmingCharacters(in: .whitespaces)) }
    }
    public var line: String { target.map { "\(name) | \($0)" } ?? name }
}

public enum ProjectStatus: String, CaseIterable, Sendable, Codable {
    case backlog = "Backlog", planned = "Planned", started = "In Progress", completed = "Completed", canceled = "Canceled"
    public var isClosed: Bool { self == .completed || self == .canceled }
    init?(_ s: String) { guard let m = Self.allCases.first(where: { $0.rawValue.lowercased() == s.lowercased() }) else { return nil }; self = m }
}

public struct Project: Hashable, Sendable, Identifiable {
    public static let folder = "Hub/Projects/"
    public var path: String, name: String, title: String
    public var status = ProjectStatus.backlog, start: Day?, target: Day?, milestones: [Milestone] = []
    /// What needs fixing in the file, if anything.
    public var problem: String?
    public var id: String { path }

    public init(_ file: MarkdownFile, path: String) {
        self.path = path
        name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        title = file["title"].text ?? name
        var bad = [file.problem].compactMap(\.self)
        if let s = file["status"].text { if let known = ProjectStatus(s) { status = known } else { bad.append("“\(s)” isn’t a project status") } }
        func day(_ key: String) -> Day? {
            guard let s = file[key].text else { return nil }
            if Day(s) == nil { bad.append("The \(key) date “\(s)” isn’t a date") }
            return Day(s)
        }
        (start, target) = (day("start"), day("target"))
        for key in ["title", "status", "start", "target", "milestones"] where file[key] == .unsupported { bad.append("“\(key)” is written in a way Lantern can’t read") }
        var seen = Set<String>()
        milestones = file["milestones"].items.map(Milestone.init(line:)).filter { !$0.name.isEmpty && seen.insert($0.name).inserted }
        problem = bad.isEmpty ? nil : bad.joined(separator: ". ")
    }

    /// The path and text for a new project.
    public static func file(title: String, taken: Set<String>) -> (path: String, text: String) {
        var file = MarkdownFile(body: "\n")
        for (k, v) in [("type", .string("project")), ("title", .string(title)), ("status", .string(ProjectStatus.backlog.rawValue)), ("start", .empty), ("target", .empty), ("milestones", .list([]))] as [(String, PropertyValue)] { file.set(k, v) }
        return (Template.free(folder, title, "project", taken), file.text)
    }
}

public struct Cycle: Hashable, Sendable, Identifiable {
    public static let folder = "Hub/Cycles/"
    public var path: String, name: String, title: String, start: Day, end: Day
    public var id: String { path }
    public enum Phase: Int, Sendable { case current, upcoming, past }
    public func phase(_ today: Day) -> Phase { today < start ? .upcoming : today > end ? .past : .current }

    /// In order. A file with no end runs until the next one starts, and the last such file for the usual length.
    static func read(_ files: [(path: String, file: MarkdownFile)], weeks: Int) -> [Cycle] {
        let dated = files.compactMap { f in f.file["start"].text.flatMap { Day($0) }.map { (f.path, f.file, $0) } }.sorted { ($0.2, $0.0) < ($1.2, $1.0) }
        return dated.enumerated().map { n, f in
            let name = ((f.0 as NSString).lastPathComponent as NSString).deletingPathExtension
            let next = dated[(n + 1)...].first { $0.2 > f.2 }?.2
            var end = f.1["end"].text.flatMap { Day($0) } ?? next?.adding(-1) ?? f.2.adding(weeks * 7 - 1)
            if end < f.2 { end = f.2 }
            return Cycle(path: f.0, name: name, title: f.1["title"].text ?? name, start: f.2, end: end)
        }
    }
    static func text(_ name: String, _ start: Day, _ end: Day) -> String {
        var file = MarkdownFile(body: "\n")
        for (k, v) in [("type", .string("cycle")), ("title", .string(name)), ("start", .plain(start.description)), ("end", .plain(end.description))] as [(String, PropertyValue)] { file.set(k, v) }
        return file.text
    }
}

extension Workspace {
    private var length: Int { cycleWeeks * 7 }
    private var anchor: Day { Day(cycleStart)! }
    /// The first day of a period on or after a day. Periods begin with the first one set, never before.
    func period(onOrAfter day: Day) -> Day {
        let gap = anchor.days(to: day)
        return gap <= 0 ? anchor : anchor.adding((gap + length - 1) / length * length)
    }
    func period(onOrBefore day: Day) -> Day? {
        let gap = anchor.days(to: day)
        return gap < 0 ? nil : anchor.adding(gap / length * length)
    }
}

/// How far along a group of issues is. Canceled ones don't count.
public struct Progress: Equatable, Sendable {
    public var total = 0, started = 0, completed = 0
    public init(_ issues: some Sequence<Issue>, _ w: Workspace) {
        for i in issues {
            switch w.category(i.status) { case .canceled: continue; case .started: started += 1; case .completed: completed += 1; default: break }
            total += 1
        }
    }
    public var fraction: Double { total == 0 ? 0 : Double(completed) / Double(total) }
}

public enum Relation: String, Sendable, CaseIterable, Codable {
    case blockedBy = "blocked_by", blocks, related
    public var other: Relation { switch self { case .blockedBy: .blocks; case .blocks: .blockedBy; case .related: .related } }
    public var name: String { switch self { case .blockedBy: "Blocked by"; case .blocks: "Blocking"; case .related: "Related" } }
    var key: WritableKeyPath<Issue, [String]> { switch self { case .blockedBy: \.blockedBy; case .blocks: \.blocks; case .related: \.related } }
}

public extension Issue {
    subscript(_ r: Relation) -> [String] { get { self[keyPath: r.key] } set { self[keyPath: r.key] = newValue } }
    /// Related IDs from this file, and from others that only name this one. Obsidian edits often write one side.
    func linked(_ r: Relation, in issues: [Issue]) -> [String] {
        var out = self[r]
        for i in issues where i[r.other].contains(id) && !out.contains(i.id) && i.path != path { out.append(i.id) }
        return out
    }
}

extension HubIndex {
    private func files(_ kind: NoteKind) throws -> [(path: String, file: MarkdownFile)] {
        try db.read { try Row.fetchAll($0, sql: "SELECT path, raw FROM notes WHERE kind=? ORDER BY path", arguments: [kind.rawValue]) }.map { ($0["path"], MarkdownFile($0["raw"] ?? "")) }
    }
    /// The edits that give a status its new name in views, templates and archived issues.
    func renaming(_ renamed: [String: String]) throws -> [Edit] {
        func to(_ s: String) -> String? { renamed.first { $0.key.lowercased() == s.lowercased() && $0.value != s }?.value }
        func filter(_ g: FilterGroup) -> FilterGroup {
            FilterGroup(all: g.all, g.of.map { n in
                switch n { case .group(let g): .group(filter(g)); case .one(var c): { if c.field == .status { c.values = c.values.map { to($0) ?? $0 } }; return .one(c) }() }
            })
        }
        var out: [Edit] = []
        for (path, file) in try files(.view) {
            let v = SavedView(file, path: path)
            guard !v.unreadable.contains("filter") else { continue }
            var new = v.settings
            new.filter = filter(new.filter)
            new.display.hidden = new.display.hidden.map { h in h.hasPrefix("status:") ? to(String(h.dropFirst(7))).map { "status:" + $0 } ?? h : h }
            let old = Dictionary(uniqueKeysWithValues: SavedView.properties(v.settings))
            let changed = SavedView.properties(new).filter { ["filter", "hidden"].contains($0.0) && old[$0.0] != $0.1 }
            if !changed.isEmpty { out.append(Edit(path: path, base: file.text, properties: Dictionary(uniqueKeysWithValues: changed.map { ($0.0, Optional($0.1)) }))) }
        }
        for (path, file) in try files(.template) + files(.archived) {
            guard let s = file["status"].text, let new = to(s), path.hasPrefix("Hub/Templates/") || file["type"].text == "issue" else { continue }
            out.append(Edit(path: path, base: file.text, properties: path.hasPrefix("Hub/Templates/") ? ["status": .string(new)] : ["status": .string(new), "completed": file["completed"]]))
        }
        return out
    }

    /// By name. Ones that need fixing are there too.
    public func projects() throws -> [Project] {
        try files(.project).map { Project($0.file, path: $0.path) }.sorted { ($0.title.lowercased(), $0.path) < ($1.title.lowercased(), $1.path) }
    }
    public func cycles() throws -> [Cycle] { Cycle.read(try files(.cycle), weeks: try workspace().cycleWeeks) }
}

import GRDB

// MARK: Automatic work

extension Engine {
    /// Makes the current cycle and the next two, and moves what's unfinished in a cycle that has ended into the current one. Does nothing until cycles are turned on.
    public func runCycles() throws {
        try locked {
            let w = try fresh { try $0.workspace() }
            guard w.cyclesOn else { return }
            let today = Day(clock()), since = "cycles-since:" + writer.vault.path
            if try local.state(since) == nil { try local.setState(since, today.description) }
            var list = try fresh { try $0.cycles() }
            func add(_ start: Day) throws {
                var end = start.adding(w.cycleWeeks * 7 - 1)
                if let next = list.first(where: { $0.start > start }), next.start <= end { end = next.start.adding(-1) }
                let year = String(start.description.prefix(4))
                var n = list.compactMap { $0.name.hasPrefix(year + "-") ? Int($0.name.dropFirst(5)) : nil }.max() ?? 0
                while true {
                    n += 1
                    let name = "\(year)-\(n < 10 ? "0" : "")\(n)", path = Cycle.folder + name + ".md"
                    // The name may belong to an archived cycle that issues still point to.
                    if FileManager.default.fileExists(atPath: writer.vault.appending(path: "Hub/Archive/\(name).md").path) { continue }
                    do { try createFile(path, Cycle.text(name, start, end), by: "hub") } catch VaultError.exists { continue }
                    list = try fresh { try $0.cycles() }
                    return
                }
            }
            if !list.contains(where: { $0.phase(today) == .current }), var start = w.period(onOrBefore: today) {
                if let last = list.last(where: { $0.end < today }), last.end >= start { start = last.end.adding(1) }
                try add(start)
            }
            for _ in 0..<2 where list.count(where: { $0.phase(today) == .upcoming }) < 2 { try add(w.period(onOrAfter: max(list.last?.end ?? today, today).adding(1))) }

            guard let from = try local.state(since).flatMap({ Day($0) }), let now = list.first(where: { $0.phase(today) == .current }) else { return }
            // Once each. An issue put in an old cycle later on was meant to be there.
            let rolled = "cycles-rolled:" + writer.vault.path, before = Set(try local.state(rolled)?.split(separator: "\n").map(String.init) ?? [])
            let ended = Set(list.filter { $0.phase(today) == .past && $0.end >= from }.map(\.name)).subtracting(before)
            guard !ended.isEmpty else { return }
            let left = try fresh { try $0.issues() }.filter { i in i.cycle.map(ended.contains) ?? false && w.status(i.status).map { !$0.category.isClosed } ?? false }
            let edits = try left.compactMap { i in try fresh { try $0.text(i.path) }.map { Edit(path: i.path, base: $0, properties: ["cycle": .string(link(now.name))]) } }
            if !edits.isEmpty { _ = try edit(edits, by: "hub") }
            try local.setState(rolled, before.union(ended).sorted().joined(separator: "\n"))
        }
    }

    /// Saves statuses, cycles and rules. A renamed status is renamed everywhere it's used, and one still in use can't be taken away.
    /// `base` is what the changes were made from: only those are saved, and one that was changed in the file too is refused.
    @discardableResult public func save(settings asked: Workspace, from base: Workspace? = nil, renamed: [String: String] = [:], by: String = "me") throws -> [EditResult] {
        try locked {
            let old = try fresh { try $0.workspace() }, issues = try fresh { try $0.issues() }
            var changes = asked.properties
            if let base {
                for (k, v) in asked.properties {
                    if v == base.properties[k] { changes[k] = nil } else if old.properties[k] != base.properties[k], old.properties[k] != v { throw HubError("The settings were changed somewhere else as well. Press Discard to see them, then make your change again") }
                }
            }
            var merged = MarkdownFile(body: "\n")
            for (k, v) in old.properties.merging(changes, uniquingKeysWith: { $1 }) { if let v { merged.set(k, v) } }
            // One with a bad value would read as its usual one, so what was asked for is checked as it is.
            let new = base == nil ? asked : Workspace(merged)
            guard (1...8).contains(asked.cycleWeeks), Day(asked.cycleStart) != nil else { throw HubError("Cycles last from 1 to 8 weeks") }
            for s in asked.statuses { guard !s.name.trimmingCharacters(in: .whitespaces).isEmpty, !s.name.contains(where: { $0 == "|" || $0.isNewline }) else { throw HubError("A status needs a name, without “|” in it") } }
            var seen = Set<String>()
            for s in new.statuses {
                guard !s.name.trimmingCharacters(in: .whitespaces).isEmpty, !s.name.contains(where: { $0 == "|" || $0.isNewline }) else { throw HubError("A status needs a name, without “|” in it") }
                guard seen.insert(s.name.lowercased()).inserted else { throw HubError("Two statuses are called “\(s.name)”") }
            }
            guard new.first(.completed) != nil, new.first(.canceled) != nil, new.first(.backlog) != nil, new.first(.unstarted) != nil, new.first(.started) != nil else { throw HubError("Each type needs at least one status") }
            guard Day(new.cycleStart) != nil, (1...8).contains(new.cycleWeeks) else { throw HubError("Cycles last from 1 to 8 weeks") }
            for s in old.statuses where new.status(s.name) == nil && renamed[s.name] == nil {
                let n = issues.count { $0.status == s.name }
                if n > 0 { throw HubError("\(n == 1 ? "1 issue is" : "\(n) issues are") still “\(s.name)”. Move \(n == 1 ? "it" : "them") to another status first") }
            }
            let templates = try fresh { try $0.templates() }
            for t in templates { if let s = t.issue.status, old.status(s) != nil, new.status(s) == nil, renamed[old.status(s)!.name] == nil { throw HubError("The template “\(t.name)” still uses “\(s)”. Change it first") } }
            var results = try write(settings: changes, by)
            if new.cyclesOn, !old.cyclesOn { try local.setState("cycles-since:" + writer.vault.path, Day(clock()).description) }
            let edits = try issues.compactMap { i -> Edit? in
                guard let to = renamed[i.status], to != i.status, let text = try fresh({ try $0.text(i.path) }) else { return nil }
                // It's the same status by another name, so the date it was closed stays.
                return Edit(path: i.path, base: text, properties: ["status": .string(to), "completed": MarkdownFile(text)["completed"]])
            }
            let more = renamed.isEmpty ? [] : try fresh { try $0.renaming(renamed) }
            if !(edits + more).isEmpty { results += try edit(edits + more, by: by) }
            let failed = results.filter { if case .saved = $0 { false } else { true } }
            if new.cyclesOn, old.cyclesOn, (old.cycleStart, old.cycleWeeks) != (new.cycleStart, new.cycleWeeks) { try moveUpcoming(new, by) }
            try runCycles()
            announce()
            if !failed.isEmpty { throw HubError("\(failed.count) \(failed.count == 1 ? "file" : "files") couldn’t be moved to the new status name. Issues like that are marked “Needs fixing”") }
            return results
        }
    }

    /// Keeps upcoming cycles, and the issues planned in them, on the new schedule.
    private func moveUpcoming(_ w: Workspace, _ by: String) throws {
        let today = Day(clock()), list = try fresh { try $0.cycles() }
        var after = list.last { $0.phase(today) != .upcoming }?.end ?? today
        var edits: [Edit] = []
        for c in list where c.phase(today) == .upcoming {
            let start = w.period(onOrAfter: max(after, today).adding(1)), end = start.adding(w.cycleWeeks * 7 - 1)
            if let text = try fresh({ try $0.text(c.path) }) { edits.append(Edit(path: c.path, base: text, properties: ["start": .plain(start.description), "end": .plain(end.description)])) }
            after = end
        }
        if !edits.isEmpty { _ = try edit(edits, by: by) }
    }

    /// Adds something to the favourites, or takes it off.
    @discardableResult public func favourite(_ path: String, _ on: Bool) throws -> [EditResult] {
        try locked {
            var list = try fresh { try $0.workspace() }.favourites
            guard list.contains(path) != on else { return [] }
            if on { list.append(path) } else { list.removeAll { $0 == path } }
            defer { announce() }
            return try write(settings: ["favourites": Workspace.favourites(list)], "me")
        }
    }

    private func write(settings properties: [String: PropertyValue?], _ by: String) throws -> [EditResult] {
        guard !properties.isEmpty else { return [] }
        if try fresh({ try $0.text(Workspace.path) }) == nil {
            var file = MarkdownFile(body: "\n")
            file.set("type", .string("settings"))
            try createFile(Workspace.path, file.text, by: by)
        }
        guard let text = try fresh({ try $0.text(Workspace.path) }) else { throw HubError("Hub/Settings.md can’t be read. Check it in Obsidian") }
        let results = try edit([Edit(path: Workspace.path, base: text, properties: properties)], by: by)
        guard case .saved? = results.first else { throw HubError("Hub/Settings.md couldn’t be saved. Check it in Obsidian") }
        return results
    }

    /// The optional rules: a parent closes with its last sub-issue, and sub-issues close with their parent. Returns the edits they lead to.
    func followRules(_ done: [(edit: Edit, result: EditResult)], _ w: Workspace) throws -> [Edit] {
        guard w.closeParentWithLastChild || w.closeChildrenWithParent else { return [] }
        // An undo says when each issue was closed. It puts back only what it changed.
        let closed = Set(done.compactMap { d -> String? in
            guard case .saved(let path, let before, let after) = d.result, d.edit.properties["completed"] == nil || d.edit.isFromRule else { return nil }
            func isClosed(_ t: String) -> Bool { MarkdownFile(t)["status"].text.map { w.category($0).isClosed } ?? false }
            return isClosed(after) && !isClosed(before) ? path : nil
        })
        guard !closed.isEmpty else { return [] }
        let issues = try fresh { try $0.issues() }, children = Dictionary(grouping: issues.filter { $0.parent != nil }) { $0.parent! }
        var to: [String: (Issue, Status)] = [:]
        for i in issues where closed.contains(i.path) {
            if w.closeChildrenWithParent, w.category(i.status) == .completed, let s = w.status(i.status) {
                for c in children[i.id] ?? [] where !w.category(c.status).isClosed { to[c.path] = (c, s) }
            }
            if w.closeParentWithLastChild, let p = i.parent, let parent = issues.first(where: { $0.id == p }), !w.category(parent.status).isClosed, let all = children[p], all.allSatisfy({ w.category($0.status).isClosed }) {
                let kind: Status.Category = all.contains { w.category($0.status) == .completed } ? .completed : .canceled
                if let s = w.first(kind) { to[parent.path] = (parent, s) }
            }
        }
        return try to.values.sorted { $0.0.number < $1.0.number }.compactMap { i, s in
            guard let text = try fresh({ try $0.text(i.path) }), MarkdownFile(text).problem == nil else { return nil }
            var e = Edit(path: i.path, base: text, properties: ["status": .string(s.name)])
            e.isFromRule = true
            return e
        }
    }
}
