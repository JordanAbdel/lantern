import Foundation
import GRDB
import notify

public enum EditResult: Codable, Sendable, Equatable {
    /// `before` and `after` are the file's full text, which is what undo needs.
    case saved(path: String, before: String, after: String)
    /// The vault version was kept, and the edit was saved in `copy`.
    case conflict(path: String, copy: String)
    case failed(path: String, reason: String)
    public var path: String { switch self { case .saved(let p, _, _), .conflict(let p, _), .failed(let p, _): p } }
}

/// Performs every write. Lives inside `hubd`; one call runs at a time.
public final class Engine: @unchecked Sendable {
    public static let changed = "com.jordanabdel.hub.changed"

    public private(set) var index: HubIndex
    public let local: LocalStore
    public let writer: VaultWriter
    private let support: URL
    private let lock = NSRecursiveLock()
    public var clock: @Sendable () -> Date = { .now }

    public init(vault: URL, support: URL) throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let limbo = support.appending(path: "Replaced", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: limbo, withIntermediateDirectories: true)
        var writer = try VaultWriter(vault: vault)
        writer.limbo = limbo
        self.writer = writer
        local = try LocalStore(writing: support.appending(path: "local.sqlite"))
        index = try HubIndex(writing: support.appending(path: "index.sqlite"), vault: vault)
        self.support = support
        try writer.recoverTemporaries(into: support.appending(path: "Recovered"))
        // Anything still waiting from last time can't be matched to its note, so keep it where it can be found.
        for old in try FileManager.default.contentsOfDirectory(at: limbo, includingPropertiesForKeys: nil) {
            if let data = try? Data(contentsOf: old), old.lastPathComponent.hasPrefix(contentHash(data)) { try FileManager.default.removeItem(at: old); continue }
            try FileManager.default.createDirectory(at: support.appending(path: "Recovered"), withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: old, to: support.appending(path: "Recovered/" + old.lastPathComponent))
        }
        // First run on this vault: keep a copy of Hub as it was found.
        let key = "backed-up:" + writer.vault.path
        if try local.state(key) == nil {
            try backup()
            try local.setState(key, Stamp.iso(clock()))
        }
        try index.scan()
        try raiseCounter()
    }

    func announce() { notify_post(Self.changed) }

    // MARK: Index

    /// `index.sqlite` is safe to delete at any time, so notice when it has gone and build a new one.
    /// Runs under the same lock as every write, so no write is ever under way while the index is swapped.
    func locked<T>(_ body: () throws -> T) throws -> T {
        try lock.withLock {
            let file = support.appending(path: "index.sqlite")
            if !FileManager.default.fileExists(atPath: file.path) { try reopen() }
            return try body()
        }
    }

    private func reopen() throws {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(at: support.appending(path: "index.sqlite" + suffix)) }
        index = try HubIndex(writing: support.appending(path: "index.sqlite"), vault: writer.vault)
        try index.scan()
    }

    /// Uses the index, and builds a new one if it breaks. It only mirrors the vault, so a broken index must never stop a save.
    func fresh<T>(_ body: (HubIndex) throws -> T) throws -> T {
        for _ in 0..<5 {
            do { return try body(index) } catch is DatabaseError { try? reopen() }
        }
        return try body(index)
    }

    /// Catches the index up after a save. The save has happened, so trouble here isn't reported as a failed save.
    private func reindex(_ paths: [String]) {
        do { try fresh { _ = try $0.update(paths) } } catch {
            FileHandle.standardError.write(Data("hubd: the index will catch up later: \(error)\n".utf8))
        }
    }

    /// Saves anything another app wrote to a file in the instant Hub replaced it.
    public func keepLateWrites(olderThan seconds: Double = 5) throws {
        try locked {
            for (path, data) in writer.lateWrites(olderThan: seconds) {
                if (try? writer.read(path)) != data {
                    guard let text = String(validating: data, as: UTF8.self) else { continue }
                    let copy = try saveConflict(Edit(path: path, base: text), text, "obsidian")
                    reindex([copy])
                    announce()
                }
                writer.settle(path, data)
            }
        }
    }

    public func scan() throws { try locked { if try !index.scan().isEmpty { announce() } } }
    public func filesChanged(_ paths: [String]) throws { try locked { if try !index.update(paths).isEmpty { announce() } } }
    public func rebuild() throws -> Int { try locked { let n = try index.rebuild(); announce(); return n } }

    /// Copies `Hub/` and local.sqlite. Keeps the newest 30, and always the first, which holds Hub as it was found.
    @discardableResult
    public func backup() throws -> URL {
        try lock.withLock {
            let folder = support.appending(path: "Backups")
            let made = try writer.backup(into: folder, now: clock())
            try local.copy(to: made.appending(path: "local.sqlite"))
            let all = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { $0.lastPathComponent.hasPrefix("Hub ") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            for old in all.dropFirst().dropLast(30) { try FileManager.default.removeItem(at: old) }
            return made
        }
    }

    // MARK: IDs

    /// The highest number ever used. Remembered separately because someone could delete the newest issue in Obsidian.
    private func raiseCounter() throws {
        var top = max(try index.highestNumber(), try local.state(counterKey).flatMap(Int.init) ?? 0)
        let folder = writer.vault.appending(path: "Hub/Activity")
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "jsonl" {
            guard let data = try? writer.read("Hub/Activity/" + file.lastPathComponent) else { continue }
            for match in String(decoding: data, as: UTF8.self).matches(of: /Hub\\?\/Issues\\?\/HUB-([0-9]{1,9})/) { top = max(top, Int(match.1)!) }
        }
        try local.setState(counterKey, String(top))
    }
    private var counterKey: String { "last-id:" + writer.vault.path }

    // MARK: Writing

    private func log(_ op: String, _ path: String, by: String, _ extra: [String: Any] = [:]) {
        let now = clock()
        var entry: [String: Any] = ["at": Stamp.iso(now), "op": op, "path": path, "by": by]
        entry.merge(extra) { a, _ in a }
        do {
            let line = try JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes])
            try writer.append("Hub/Activity/\(Stamp.day(now).prefix(7)).jsonl", line: String(decoding: line, as: UTF8.self))
        } catch {
            // The change itself is saved, so don't report it as failed.
            FileHandle.standardError.write(Data("hubd: couldn't record activity for \(path): \(error)\n".utf8))
        }
    }

    private func current(_ path: String) throws -> (Data, String) {
        let data = try writer.read(path)
        guard let text = String(validating: data, as: UTF8.self) else { throw VaultError.notText(path) }
        return (data, text)
    }

    public func create(_ new: NewIssue, by: String = "me") throws -> Issue {
        try locked {
            let workspace = try fresh { try $0.workspace() }, now = clock()
            var status = new.status ?? workspace.first(.backlog)?.name ?? workspace.statuses[0].name
            guard let known = workspace.status(status) else { throw HubError("“\(status)” isn’t one of your statuses") }
            status = known.name
            let title = new.title.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { throw HubError("An issue needs a title") }
            if let due = new.due, Day(due) == nil { throw HubError("“\(due)” isn’t a date") }
            // New issues go to the top of a manually ordered list.
            let sort = (try fresh { try $0.issues().map(\.sort).min() } ?? 1024) - 1024
            func ref(_ s: String?) -> PropertyValue { s.map { .string(link($0)) } ?? .empty }
            var file = MarkdownFile(body: new.body.isEmpty ? "\n" : "\n" + new.body + (new.body.hasSuffix("\n") ? "" : "\n"))
            let stamp = PropertyValue.plain(Stamp.iso(now))
            var number = max(try fresh { try $0.highestNumber() }, try local.state(counterKey).flatMap(Int.init) ?? 0)
            while true {
                number += 1
                let id = "HUB-\(number)", path = "Hub/Issues/\(id).md"
                let properties: [(String, PropertyValue)] = [
                    ("type", .string("issue")), ("id", .string(id)), ("title", .string(title)), ("aliases", .list([title])),
                    ("status", .string(status)), ("priority", .string(new.priority.key)),
                    ("estimate", new.estimate.map { .plain($0.short) } ?? .empty), ("labels", .list(new.labels)),
                    ("project", ref(new.project)), ("milestone", new.milestone.map { .string($0) } ?? .empty),
                    ("cycle", ref(new.cycle)), ("parent", ref(new.parent)), ("blocks", .list([])), ("blocked_by", .list([])), ("related", .list([])),
                    ("assignee", new.assignee.map { .string($0) } ?? .empty), ("due", new.due.map { .plain($0) } ?? .empty),
                    ("sort", .plain(sort.short)), ("created", stamp), ("updated", stamp),
                    ("completed", known.category.isClosed ? stamp : .empty),
                ]
                for (key, value) in properties { file.set(key, value) }
                try local.setState(counterKey, String(number))
                do { try writer.create(path, file.text) } catch VaultError.exists { continue }
                log("create", path, by: by, ["title": title])
                reindex([path])
                announce()
                return Issue.read(file, path: path, workspace: workspace).0
            }
        }
    }

    /// Creates any other kind of file in Hub.
    public func createFile(_ path: String, _ text: String, by: String = "me") throws {
        try locked {
            guard path.hasPrefix("Hub/"), path.hasSuffix(".md"), !path.hasPrefix("Hub/Issues/") else { throw VaultError.outsideHub(path) }
            try writer.create(path, text)
            log("create", path, by: by)
            reindex([path])
            announce()
        }
    }

    public func edit(_ edits: [Edit], by: String = "me") throws -> [EditResult] {
        try locked {
            let workspace = try fresh { try $0.workspace() }
            var results: [EditResult] = [], next = edits
            // What the rules lead to is part of the same change, so it's undone with it.
            for round in 0..<50 where !next.isEmpty {
                let some = next.map { edit -> EditResult in
                    do { return try apply(edit, workspace, round == 0 ? by : "hub") } catch { return .failed(path: edit.path, reason: "\(error)") }
                }
                if workspace.closeParentWithLastChild || workspace.closeChildrenWithParent { reindex(some.map(\.path)) }
                results += some
                next = try followRules(Array(zip(next, some)).map { (edit: $0, result: $1) }, workspace)
            }
            let touched = results.flatMap { result -> [String] in
                switch result {
                case .saved(let path, _, _): [path]
                case .conflict(let path, let copy): [path, copy]
                case .failed(let path, _): [path]
                }
            }
            reindex(touched)
            announce()
            return results
        }
    }

    private func apply(_ original: Edit, _ workspace: Workspace, _ by: String) throws -> EditResult {
        var edit = original
        let isIssue = HubIndex.kind(of: edit.path) == .issue
        let base = MarkdownFile(edit.base)
        if base.problem != nil || isIssue && !base.hasFrontMatter { throw HubError("This file needs fixing in Obsidian first") }
        // Writing over a value Hub can't read would lose it, and an undo couldn't bring it back.
        if let key = edit.properties.keys.sorted().first(where: { $0 != "aliases" && base[$0] == .unsupported }) { throw HubError("“\(key)” is written in a way Lantern can’t read. Fix it in Obsidian first") }
        if isIssue {
            try refuseDuplicate(edit.path)
            // An undo brings its own aliases.
            if edit.properties["aliases"] == nil, case .string(let title)?? = edit.properties["title"] { edit.properties["aliases"] = aliases(base, title) }
            if case .string(let name)?? = edit.properties["status"], edit.properties["completed"] == nil {
                guard let status = workspace.status(name) else { throw HubError("“\(name)” isn’t one of your statuses") }
                let wasClosed = base["status"].text.map(workspace.category)?.isClosed ?? false
                if status.category.isClosed != wasClosed, base["completed"] != .unsupported { edit.properties["completed"] = .some(status.category.isClosed ? .plain(Stamp.iso(clock())) : .empty) }
            }
            // Moving an issue in the list isn't a change to it.
            if edit.properties.keys.contains(where: { $0 != "sort" }) || edit.body != nil, edit.properties["updated"] == nil, base["updated"] != .unsupported { edit.properties["updated"] = .some(.plain(Stamp.iso(clock()))) }
        }
        for _ in 0..<20 {
            let data: Data, text: String
            do { (data, text) = try current(edit.path) } catch VaultError.missing {
                return .conflict(path: edit.path, copy: try saveConflict(edit, mine(edit), by))
            }
            switch Merge.apply(edit, to: text) {
            case .conflict(let mine): return .conflict(path: edit.path, copy: try saveConflict(edit, mine, by))
            case .write(let new):
                if new.utf8.elementsEqual(text.utf8) { return .saved(path: edit.path, before: text, after: text) }
                do { try writer.replace(edit.path, with: new, expecting: data) } catch VaultError.changed { continue }
                logEdit(edit.path, MarkdownFile(text), MarkdownFile(new), by)
                return .saved(path: edit.path, before: text, after: new)
            }
        }
        throw VaultError.changed(edit.path)
    }

    /// Two files with one ID: the plan says change neither.
    private func refuseDuplicate(_ path: String) throws {
        if let other = try fresh { try $0.sharesID(path) } { throw HubError("\(other) uses the same ID. Fix one of them in Obsidian first") }
    }

    private func mine(_ edit: Edit) -> String {
        guard case .write(let text) = Merge.apply(edit, to: edit.base) else { return edit.base }
        return text
    }

    /// Keeps aliases the user added, and swaps only the one that mirrors the title.
    private func aliases(_ file: MarkdownFile, _ title: String) -> PropertyValue? {
        guard file["aliases"] != .unsupported else { return .unsupported }
        let old = file["title"].text
        return .list([title] + file["aliases"].items.filter { $0 != old && $0 != title })
    }

    private func logEdit(_ path: String, _ old: MarkdownFile, _ new: MarkdownFile, _ by: String) {
        var changes: [String: [Any]] = [:]
        func plain(_ v: PropertyValue) -> Any {
            if case .list(let items) = v { return items }
            return v.text ?? NSNull()
        }
        for key in Set(old.keys + new.keys) where !["updated", "completed", "aliases", "sort"].contains(key) && old.raw(key) != new.raw(key) {
            changes[key] = [plain(old[key]), plain(new[key])]
        }
        // Comments carry their own dates, so only the description counts here.
        let body = HubIndex.kind(of: path) == .issue ? IssueBody(old.body).description != IssueBody(new.body).description : !old.body.utf8.elementsEqual(new.body.utf8)
        guard !changes.isEmpty || body else { return }
        log("edit", path, by: by, body ? ["changes": changes, "body": true] : ["changes": changes])
    }

    private func saveConflict(_ edit: Edit, _ text: String, _ by: String) throws -> String {
        let stem = (edit.path as NSString).deletingPathExtension
        for n in 1...1000 {
            let path = "\(stem) (conflict \(Stamp.file(clock()))\(n == 1 ? "" : " \(n)")).md"
            do { try writer.create(path, text) } catch VaultError.exists { continue }
            log("conflict", edit.path, by: by, ["copy": path])
            return path
        }
        throw VaultError.exists(edit.path)
    }

    /// Moves files to the archive. Returns where each went, in order.
    public func archive(_ paths: [String], by: String = "me") throws -> [String] {
        try locked {
            var moved: [String] = []
            defer { announce() }
            // Checked before anything moves, so a bad one stops all of them.
            for path in paths {
                guard !path.hasPrefix("Hub/Archive/") else { throw HubError("“\(path)” is already archived") }
                try refuseDuplicate(path)
            }
            for path in paths {
                // If one can't be moved, the caller still learns where the others went.
                let to: String
                do { to = try writer.archive(path) } catch { if moved.isEmpty { throw error }; break }
                log("archive", path, by: by, ["to": to])
                moved.append(to)
                reindex([path, to])
            }
            return moved
        }
    }

    public func restore(_ from: String, to: String, by: String = "me") throws {
        try locked {
            guard from.hasPrefix("Hub/Archive/") else { throw HubError("“\(from)” isn’t archived") }
            try writer.move(from, to: to)
            log("restore", to, by: by, ["from": from])
            reindex([from, to])
            announce()
        }
    }
}

public struct HubError: Error, CustomStringConvertible, LocalizedError {
    public let description: String
    public init(_ s: String) { description = s }
    public var errorDescription: String? { description }
}
