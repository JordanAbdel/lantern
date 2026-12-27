import Foundation
import GRDB

public struct LauncherItem: Sendable, Identifiable, Equatable {
    public enum Kind: String, Sendable, Codable { case app, command, project, issue, note, file, folder, answer, create }
    public var id: String, kind: Kind, title: String, detail: String
    /// The file to open, for anything that has one.
    public var path: String?
    public init(id: String, kind: Kind, title: String, detail: String, path: String? = nil) { (self.id, self.kind, self.title, self.detail, self.path) = (id, kind, title, detail, path) }

    /// How likely each kind is to be what someone wants from a launcher.
    var weight: Double {
        switch kind {
        case .app: 250
        case .command: 220
        case .project: 90
        case .issue: 70
        case .note: 60
        default: 0
        }
    }
}

public enum LauncherCommand: String, CaseIterable, Sendable {
    case newTask, clipboard, snippets, left, right, maximise, centre, newSnippet, openHub, clearClipboard, reindex, settings, quit
    public var title: String {
        switch self {
        case .newTask: "New Task"
        case .clipboard: "Clipboard History"
        case .clearClipboard: "Clear Clipboard History"
        case .snippets: "Snippets"
        case .newSnippet: "New Snippet"
        case .left: "Window Left Half"
        case .right: "Window Right Half"
        case .maximise: "Maximise Window"
        case .centre: "Centre Window"
        case .openHub: "Open Lantern"
        case .reindex: "Rebuild Index"
        case .settings: "Launcher Settings"
        case .quit: "Quit Launcher"
        }
    }
    var aliases: [String] {
        switch self {
        case .newTask: ["Create Issue", "Add Task"]
        case .maximise: ["Maximize Window", "Window Maximise", "Full Screen Window"]
        case .centre: ["Center Window", "Window Centre", "Window Center"]
        case .left: ["Left Half"]
        case .right: ["Right Half"]
        case .reindex: ["Reindex"]
        case .settings: ["Preferences"]
        default: []
        }
    }
}

/// The apps, commands, notes, issues and projects the launcher knows, ready to search. Never changes once made.
public final class LauncherCatalogue: Sendable {
    struct Entry: Sendable { let item: LauncherItem, names: [FoldedName], context: FoldedName?, penalty: Double }
    let entries: [Entry]
    public var items: [LauncherItem] { entries.map(\.item) }
    public var isEmpty: Bool { entries.isEmpty }

    public convenience init(apps: [String], notes: [Note], issues: [Issue], vault: URL) {
        self.init(apps: apps, vault: vault) { list in
            for i in issues { list.add(issue: i.id, i.title, i.status, i.project, i.path) }
            for n in notes { list.add(note: n.path, n.name, n.title, n.kind) }
        }
    }

    /// Reads only what the list needs, a row at a time. Loading whole notes first left about 20 MB of gaps in memory.
    public convenience init(apps: [String], index: HubIndex) throws {
        var failure: (any Error)?
        self.init(apps: apps, vault: index.vault) { list in
            do {
                try index.db.read { db in
                    let issues = try Row.fetchCursor(db, sql: """
                        SELECT json->>'id' id, json->>'title' title, json->>'status' status, json->>'project' project, json->>'path' path FROM issues ORDER BY number, note
                        """)
                    while let r = try issues.next() { list.add(issue: r["id"], r["title"], r["status"], r["project"], r["path"]) }
                    let notes = try Row.fetchCursor(db, sql: "SELECT path, name, title, kind FROM notes WHERE kind IN ('note','project','reading','daily','cycle','view') ORDER BY path")
                    while let r = try notes.next() { list.add(note: r["path"], r["name"], r["title"], NoteKind(rawValue: r["kind"]) ?? .note) }
                }
            } catch { failure = error }
        }
        if let failure { throw failure }
    }

    private init(apps: [String], vault: URL, fill: (inout List) -> Void) {
        var list = List(root: vault.path)
        list.entries = LauncherCommand.allCases.map { c in
            Entry(item: LauncherItem(id: "command:" + c.rawValue, kind: .command, title: c.title, detail: "Command"), names: ([c.title] + c.aliases).map(FoldedName.init), context: nil, penalty: 0)
        }
        for path in apps {
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            // Helpers that nobody opens on purpose.
            let helper = ["uninstaller", "updater", "installer", "url handler"].contains { name.lowercased().hasSuffix($0) }
            list.entries.append(Entry(item: LauncherItem(id: "app:" + path, kind: .app, title: name, detail: "App", path: path), names: [FoldedName(name)], context: nil, penalty: helper ? 250 : 0))
        }
        fill(&list)
        entries = list.entries
    }

    private struct List {
        let root: String
        var entries: [Entry] = []
        // Thousands of notes share a few folders, so each folder is kept once.
        private var folders: [Substring: (String, FoldedName)] = [:]
        init(root: String) { self.root = root }

        mutating func add(issue id: String, _ title: String, _ status: String, _ project: String?, _ path: String) {
            entries.append(Entry(item: LauncherItem(id: "issue:" + id, kind: .issue, title: title, detail: "\(id) · \(status)", path: root + "/" + path),
                                 names: [FoldedName(title), FoldedName(id), FoldedName(id.replacingOccurrences(of: "HUB-", with: ""))], context: project.map(FoldedName.init), penalty: 0))
        }
        mutating func add(note path: String, _ name: String, _ title: String, _ kind: NoteKind) {
            let part = path.prefix(upTo: path.lastIndex(of: "/") ?? path.startIndex)
            let (folder, folded) = folders[part] ?? (String(part), FoldedName(String(part)))
            folders[part] = (folder, folded)
            entries.append(Entry(item: LauncherItem(id: "note:" + path, kind: kind == .project ? .project : .note, title: title, detail: folder, path: root + "/" + path),
                                 names: title == name ? [FoldedName(name)] : [FoldedName(title), FoldedName(name)], context: folded, penalty: 0))
        }
    }

    func search(_ m: Matcher, limit: Int, boost: [String: Double]) -> [(LauncherItem, Double)] {
        var best: [(LauncherItem, Double)] = []
        for e in entries {
            let loose = e.item.kind == .app || e.item.kind == .command || e.item.kind == .project
            var score = 0.0
            for n in e.names { score = max(score, m.score(n, context: e.context, typos: loose)) }
            if score > 0 { best.append((e.item, score + e.item.weight - e.penalty + (boost[e.item.id] ?? 0))) }
        }
        best.sort { LauncherSearch.order($0, $1) }
        return Array(best.prefix(limit))
    }
}

/// Puts everything together. All ranked results come back at once, so no row moves after it appears.
/// Matches inside note text take longer and go through `inText`, which the panel only ever adds at the end.
public struct LauncherSearch: Sendable {
    public var catalogue: LauncherCatalogue, files: FileTable, usage: Usage
    public init(catalogue: LauncherCatalogue, files: FileTable, usage: Usage = Usage()) { (self.catalogue, self.files, self.usage) = (catalogue, files, usage) }

    static func order(_ a: (LauncherItem, Double), _ b: (LauncherItem, Double)) -> Bool {
        a.1 != b.1 ? a.1 > b.1 : a.0.title.utf8.count != b.0.title.utf8.count ? a.0.title.utf8.count < b.0.title.utf8.count : a.0.id < b.0.id
    }

    public func ranked(_ query: String, limit: Int = 50) -> [LauncherItem] {
        let m = Matcher(query)
        guard !m.isEmpty else { return [] }
        let boost = usage.boosts(query)
        var all = catalogue.search(m, limit: limit, boost: boost)
        // A numbered run (Shot10, Shot11…) or copies of one file would fill the list, so only the best of each keeps its full score.
        var series = Set<String>()
        for h in files.search(m, limit: limit * 4) {
            let item = LauncherItem(id: "file:" + h.path, kind: h.isFolder ? .folder : .file, title: h.name, detail: ((h.path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath, path: h.path)
            let first = series.insert(Self.withoutNumbers(h.name)).inserted
            all.append((item, h.score + (boost[item.id] ?? 0) - (first ? 0 : 60)))
        }
        // Something opened often enough to be boosted may sit below the cut above, so look it up by name too.
        let have = Set(all.map(\.0.id))
        for (id, extra) in boost where id.hasPrefix("file:") && !have.contains(id) {
            let path = String(id.dropFirst(5)), name = (path as NSString).lastPathComponent
            let score = m.score(FoldedName(name), typos: false)
            guard score > 0, FileManager.default.fileExists(atPath: path) else { continue }
            all.append((LauncherItem(id: id, kind: .file, title: name, detail: ((path as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath, path: path), score + extra))
        }
        return all.sorted(by: Self.order).prefix(limit).map(\.0)
    }

    private static func withoutNumbers(_ name: String) -> String {
        var out: [UInt8] = []
        for c in name.lowercased().utf8 { if !(48...57).contains(c) { out.append(c) } else if out.last != 35 { out.append(35) } }
        return String(decoding: out, as: UTF8.self)
    }

    public static func inText(_ query: String, index: HubIndex, not shown: Set<String>, limit: Int = 8) throws -> [LauncherItem] {
        guard query.count >= 3 else { return [] }
        return try index.search(query, kinds: [.note, .issue, .project], limit: limit * 3).compactMap { h in
            let id = h.note.kind == .issue ? "issue:" + h.note.name : "note:" + h.note.path
            return shown.contains(id) ? nil : LauncherItem(id: id, kind: h.note.kind == .issue ? .issue : h.note.kind == .project ? .project : .note, title: h.note.title,
                                                           detail: h.snippet.split(whereSeparator: \.isWhitespace).joined(separator: " "), path: index.vault.path + "/" + h.note.path)
        }.prefix(limit).map(\.self)
    }
}

/// What was opened, how often and how lately, and what was picked for the same letters before.
public struct Usage: Sendable {
    private var items: [String: Double] = [:], picks: [String: [String: Double]] = [:]
    public init() {}
    public init(_ store: LocalStore, now: Date = .now) throws {
        let rows = try store.db.read { try Row.fetchAll($0, sql: "SELECT item, query, count, last FROM opens") }
        for r in rows { add(r["item"], r["query"], (r["count"] as Double) * pow(0.5, (now.timeIntervalSince1970 - (r["last"] as Double)) / 2592000)) }
    }
    public mutating func add(_ item: String, _ query: String, _ count: Double = 1) {
        if query.isEmpty { items[item, default: 0] += count } else { picks[query.lowercased(), default: [:]][item, default: 0] += count }
    }
    func boosts(_ query: String) -> [String: Double] {
        var out = items.mapValues { min(150, 40 * log2(1 + $0)) }
        let typed = query.lowercased().trimmingCharacters(in: .whitespaces)
        for (id, n) in picks[typed] ?? [:] { out[id, default: 0] += min(450, 200 * log2(1 + n)) }
        return out
    }
    /// Shown before anything is typed.
    public var favourites: [String] { items.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key) }
}
