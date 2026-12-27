import Foundation
import GRDB

public enum NoteKind: String, Codable, Sendable, CaseIterable {
    case note, issue, project, cycle, reading, view, template, daily, settings, archived, conflict
}

public struct Note: Codable, Hashable, Sendable, Identifiable, FetchableRecord {
    public var path: String
    public var name: String
    public var title: String
    public var kind: NoteKind
    public var modified: Double
    /// Why the file needs fixing, if it does.
    public var problem: String?
    public var pending: Bool
    public var id: String { path }
}

public struct SearchHit: Codable, Hashable, Sendable {
    public var note: Note
    public var snippet: String
}

/// The searchable copy of the vault. Everything in it can be rebuilt from the files.
public final class HubIndex: @unchecked Sendable {
    static let version = "6"
    public let db: any DatabaseReader & Sendable
    private let writer: DatabaseWriter?
    public let vault: URL
    private let root: String

    /// Opens for writing. Only `hubd` and tests should do this.
    public init(writing url: URL, vault: URL) throws {
        self.vault = vault
        root = VaultWriter.realPath(vault.path) ?? vault.path
        var config = Configuration()
        config.busyMode = .timeout(5)
        func open() throws -> DatabasePool {
            let pool = try DatabasePool(path: url.path, configuration: config)
            try pool.write { try Self.createTables($0, vault: vault.path) }
            return pool
        }
        do { writer = try open() } catch let error as DatabaseError where [.SQLITE_CORRUPT, .SQLITE_NOTADB].contains(error.resultCode) {
            // The index only copies the vault, so a damaged one is safe to throw away.
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
            writer = try open()
        }
        db = writer!
    }

    /// Opens without being able to change anything.
    public init(reading url: URL, vault: URL) throws {
        self.vault = vault
        root = VaultWriter.realPath(vault.path) ?? vault.path
        var config = Configuration()
        config.readonly = true
        config.busyMode = .timeout(2)
        db = try DatabasePool(path: url.path, configuration: config)
        writer = nil
    }

    private static func createTables(_ db: Database, vault: String) throws {
        try db.execute(sql: "CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT NOT NULL)")
        if try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key='version'") == version,
           try String.fetchOne(db, sql: "SELECT value FROM meta WHERE key='vault'") == vault { return }
        try db.execute(sql: """
            DROP TABLE IF EXISTS fts; DROP TABLE IF EXISTS articles; DROP TABLE IF EXISTS links; DROP TABLE IF EXISTS issues; DROP TABLE IF EXISTS notes;
            CREATE TABLE notes(
              id INTEGER PRIMARY KEY, path TEXT NOT NULL UNIQUE, name TEXT NOT NULL, title TEXT NOT NULL, kind TEXT NOT NULL,
              hash TEXT NOT NULL, size INTEGER NOT NULL, modified REAL NOT NULL, problem TEXT, pending INTEGER NOT NULL DEFAULT 0, raw TEXT);
            CREATE INDEX notes_kind ON notes(kind, path);
            CREATE INDEX notes_name ON notes(name COLLATE NOCASE);
            CREATE TABLE issues(
              note INTEGER PRIMARY KEY REFERENCES notes(id) ON DELETE CASCADE, issue TEXT NOT NULL, number INTEGER NOT NULL, json TEXT NOT NULL);
            CREATE INDEX issues_issue ON issues(issue);
            CREATE TABLE articles(note INTEGER PRIMARY KEY REFERENCES notes(id) ON DELETE CASCADE, json TEXT NOT NULL);
            CREATE TABLE links(note INTEGER NOT NULL REFERENCES notes(id) ON DELETE CASCADE, target TEXT NOT NULL COLLATE NOCASE);
            CREATE INDEX links_note ON links(note);
            CREATE INDEX links_target ON links(target);
            CREATE VIRTUAL TABLE fts USING fts5(title, name, body, tokenize="unicode61 remove_diacritics 2", prefix='1 2 3');
            """)
        try db.execute(sql: "INSERT OR REPLACE INTO meta VALUES('version', ?), ('vault', ?)", arguments: [version, vault])
    }

    // MARK: Reading files

    struct Parsed: Sendable {
        var path: String, name: String, title: String, kind: NoteKind, hash = "", size: Int64, modified: Double
        var problem: String?, pending = false, raw: String?, body = "", issue: Issue?, article: Article?, links: [String] = []
    }

    static func kind(of path: String) -> NoteKind {
        let parts = path.split(separator: "/")
        guard parts.first == "Hub" else { return .note }
        if parts.count == 2 { return path == Workspace.path ? .settings : .note }
        if path.contains(/\ \(conflict \d{4}-\d{2}-\d{2} \d{4}( \d+)?\)\.md$/) { return .conflict }
        switch parts[1] {
        case "Issues": return .issue
        case "Projects": return .project
        case "Cycles": return .cycle
        case "Reading": return .reading
        case "Views": return .view
        case "Templates": return .template
        case "Daily": return .daily
        case "Archive": return .archived
        default: return .note
        }
    }

    static func parse(root: String, path: String, workspace: Workspace) -> Parsed? {
        let full = root + "/" + path
        var info = stat()
        guard lstat(full, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let kind = kind(of: path)
        var out = Parsed(path: path, name: name, title: name, kind: kind, size: info.st_size,
                         modified: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
        let data: Data
        do { data = try VaultWriter.read(full, name: path) } catch VaultError.notDownloaded {
            out.pending = true
            // Never vanish: list it by its ID until iCloud brings it back.
            if kind == .issue { out.issue = Issue(id: name, path: path); out.issue!.title = name; out.problem = "Still downloading from iCloud" }
            return out
        } catch VaultError.missing { return nil } catch {
            out.problem = "It can’t be read: \(error.localizedDescription)"
            return out
        }
        out.hash = contentHash(data)
        guard let text = String(validating: data, as: UTF8.self) else {
            out.problem = "It isn’t readable as text"
            if kind == .issue { out.issue = Issue(id: name, path: path); out.issue!.title = name }
            return out
        }
        let file = MarkdownFile(text)
        out.body = file.body
        out.links = file.body.matches(of: /\[\[([^\[\]\n]+)\]\]/).map { linkTarget(String($0.1)) }
        for key in file.keys { out.links += file[key].items.filter { $0.hasPrefix("[[") }.map(linkTarget) }
        out.links = Array(Set(out.links)).filter { !$0.isEmpty }.sorted()
        if kind != .note { out.raw = text }
        if kind == .issue || kind == .conflict && path.hasPrefix("Hub/Issues/") {
            let (issue, problems) = Issue.read(file, path: path, workspace: workspace)
            out.title = issue.title
            out.issue = kind == .issue ? issue : nil
            if kind == .issue, !problems.isEmpty { out.problem = problems.joined(separator: ". ") }
        } else if let title = file["title"].text {
            out.title = title
        } else if let heading = file.body.split(maxSplits: 40, whereSeparator: \.isNewline).prefix(40).first(where: { $0.hasPrefix("# ") }), kind != .daily {
            out.title = heading.dropFirst(2).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if kind != .note, kind != .issue, let problem = file.problem { out.problem = problem }
        if kind == .reading { let a = Article(file, path: path); out.article = a; out.problem = a.problem }
        return out
    }

    /// Every visible Markdown file, sorted, with size and modified time.
    func files() -> [(path: String, size: Int64, modified: Double)] {
        var out: [(String, Int64, Double)] = []
        guard let base = strdup(root) else { return [] }
        defer { free(base) }
        var argv: [UnsafeMutablePointer<CChar>?] = [base, nil]
        guard let walk = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return [] }
        defer { fts_close(walk) }
        while let entry = fts_read(walk) {
            let path = String(cString: entry.pointee.fts_path)
            let name = (path as NSString).lastPathComponent
            if entry.pointee.fts_level > 0, name.hasPrefix(".") {
                if Int32(entry.pointee.fts_info) == FTS_D { fts_set(walk, entry, FTS_SKIP) }
                continue
            }
            guard Int32(entry.pointee.fts_info) == FTS_F, name.lowercased().hasSuffix(".md"), let s = entry.pointee.fts_statp?.pointee else { continue }
            out.append((String(path.dropFirst(root.count + 1)), s.st_size, Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9))
        }
        return out.sorted { $0.0 < $1.0 }
    }

    static func isVisible(_ path: String) -> Bool {
        path.lowercased().hasSuffix(".md") && !path.split(separator: "/").contains { $0.hasPrefix(".") }
    }

    // MARK: Updating

    private func parseAll(_ paths: [String], _ workspace: Workspace) -> [Parsed] {
        let box = Slots(paths.count), root = root
        DispatchQueue.concurrentPerform(iterations: paths.count) { box.set($0, Self.parse(root: root, path: paths[$0], workspace: workspace)) }
        return box.values.compactMap(\.self)
    }

    private final class Slots: @unchecked Sendable {
        private var storage: [Parsed?]
        private let lock = NSLock()
        init(_ n: Int) { storage = Array(repeating: nil, count: n) }
        func set(_ i: Int, _ v: Parsed?) { lock.withLock { storage[i] = v } }
        var values: [Parsed?] { storage }
    }

    private func currentWorkspace() -> Workspace {
        let data: Data
        do { data = try VaultWriter.read(root + "/" + Workspace.path, name: Workspace.path) } catch VaultError.notDownloaded {
            return (try? workspace()) ?? Workspace() // The last version seen.
        } catch { return Workspace() }
        guard let text = String(validating: data, as: UTF8.self) else { return Workspace() }
        return Workspace(MarkdownFile(text))
    }

    /// Throws everything away and reads the whole vault again. Readers keep seeing the old index until it's done.
    @discardableResult
    public func rebuild() throws -> Int {
        guard let writer else { throw DatabaseError(message: "The index is open read-only") }
        let parsed = parseAll(files().map(\.path), currentWorkspace())
        try writer.write { db in
            // Files that iCloud has set aside can't be read again now, so keep what was last seen.
            var kept = Set<String>()
            for p in parsed where p.pending {
                try db.execute(sql: "UPDATE notes SET pending=1 WHERE path=?", arguments: [p.path])
                if db.changesCount > 0 { kept.insert(p.path) }
            }
            for row in try Row.fetchAll(db, sql: "SELECT id, path FROM notes") where !kept.contains(row["path"]) { try Self.delete(db, row["id"]) }
            for p in parsed where !kept.contains(p.path) { try Self.insert(db, p) }
            try db.execute(sql: "INSERT INTO fts(fts) VALUES('optimize')")
        }
        return parsed.count
    }

    /// Compares the vault with the index and reads only what differs. Returns the paths that changed.
    @discardableResult
    public func scan() throws -> [String] {
        let known = try db.read { db in
            try Dictionary(uniqueKeysWithValues: Row.fetchAll(db, sql: "SELECT path, size, modified, pending FROM notes").map {
                ($0["path"] as String, ($0["size"] as Int64, $0["modified"] as Double, $0["pending"] as Bool))
            })
        }
        let found = files()
        // An empty listing of a vault that had notes means it couldn't be read, not that every note went.
        guard !found.isEmpty || FileManager.default.isReadableFile(atPath: root) else { return [] }
        let present = Set(found.map(\.path))
        let changed = found.filter { f in known[f.path].map { $0.0 != f.size || $0.1 != f.modified || $0.2 } ?? true }.map(\.path)
        return try update(changed + known.keys.filter { !present.contains($0) })
    }

    /// Re-reads the given files. Returns those whose content really changed, so Hub's own writes fall out here.
    @discardableResult
    public func update(_ paths: [String]) throws -> [String] {
        guard let writer else { throw DatabaseError(message: "The index is open read-only") }
        let wanted = Array(Set(paths.filter(Self.isVisible))).sorted()
        guard !wanted.isEmpty else { return [] }
        if wanted.contains(Workspace.path) {
            // Statuses may have changed, so what counts as a valid issue may have too.
            let before = try workspace()
            try apply(wanted, writer)
            if before.statuses != currentWorkspace().statuses { try rebuild() }
            return wanted
        }
        return try apply(wanted, writer)
    }

    @discardableResult
    private func apply(_ paths: [String], _ writer: DatabaseWriter) throws -> [String] {
        let parsed = Dictionary(uniqueKeysWithValues: parseAll(paths.filter(exactCase), currentWorkspace()).map { ($0.path, $0) })
        return try writer.write { db in
            var changed: [String] = []
            for path in paths {
                let old = try Row.fetchOne(db, sql: "SELECT id, hash, pending FROM notes WHERE path=?", arguments: [path])
                if let new = parsed[path] {
                    if new.pending, let old {
                        // iCloud has set the content aside. Keep the last version we saw.
                        try db.execute(sql: "UPDATE notes SET pending=1 WHERE id=?", arguments: [old["id"] as Int64])
                        continue
                    }
                    if let old, old["hash"] == new.hash, !new.hash.isEmpty {
                        try db.execute(sql: "UPDATE notes SET size=?, modified=?, pending=0 WHERE id=?", arguments: [new.size, new.modified, old["id"] as Int64])
                        continue
                    }
                    if let old { try Self.delete(db, old["id"]) }
                    try Self.insert(db, new)
                    changed.append(path)
                } else if let old {
                    try Self.delete(db, old["id"])
                    changed.append(path)
                }
            }
            return changed
        }
    }

    /// The disk ignores case, so after renaming `a.md` to `A.md` the old path still opens.
    private func exactCase(_ path: String) -> Bool {
        let file = open(root + "/" + path, O_EVTONLY | O_NOFOLLOW)
        guard file >= 0 else { return true }
        defer { close(file) }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(file, F_GETPATH, &buffer) == 0 else { return true }
        let real = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        return real.hasSuffix("/" + path) || real.lowercased() != (root + "/" + path).lowercased()
    }

    private static func delete(_ db: Database, _ id: Int64) throws {
        try db.execute(sql: "DELETE FROM notes WHERE id=?", arguments: [id])
        try db.execute(sql: "DELETE FROM fts WHERE rowid=?", arguments: [id])
    }

    private static func insert(_ db: Database, _ p: Parsed) throws {
        try db.execute(sql: "INSERT INTO notes(path,name,title,kind,hash,size,modified,problem,pending,raw) VALUES(?,?,?,?,?,?,?,?,?,?)",
                       arguments: [p.path, p.name, p.title, p.kind.rawValue, p.hash, p.size, p.modified, p.problem, p.pending, p.raw])
        let id = db.lastInsertedRowID
        try db.execute(sql: "INSERT INTO fts(rowid,title,name,body) VALUES(?,?,?,?)", arguments: [id, p.title, p.name, p.body])
        for target in p.links { try db.execute(sql: "INSERT INTO links VALUES(?,?)", arguments: [id, target]) }
        if let a = p.article { try db.execute(sql: "INSERT INTO articles VALUES(?,?)", arguments: [id, String(decoding: try JSONEncoder().encode(a), as: UTF8.self)]) }
        if let issue = p.issue {
            let json = String(decoding: try JSONEncoder().encode(issue), as: UTF8.self)
            try db.execute(sql: "INSERT INTO issues VALUES(?,?,?,?)", arguments: [id, issue.id, issue.number, json])
        }
    }

    // MARK: Queries

    static let columns = "notes.path, notes.name, notes.title, notes.kind, notes.modified, notes.problem, notes.pending"

    public static func match(_ query: String) -> String? {
        let words = query.replacingOccurrences(of: "\0", with: " ").split { $0.isWhitespace }.filter { $0.contains { $0.isLetter || $0.isNumber } }
        return words.isEmpty ? nil : words.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"*" }.joined(separator: " AND ")
    }

    public func search(_ query: String, kinds: [NoteKind]? = nil, limit: Int = 20) throws -> [SearchHit] {
        guard let match = Self.match(query) else { return [] }
        let filter = kinds.map { "AND notes.kind IN (\($0.map { "'\($0.rawValue)'" }.joined(separator: ",")))" } ?? ""
        let exact = query.trimmingCharacters(in: .whitespaces)
        return try db.read { db in
            // Rank first and make snippets only for the rows shown: snippets are the slow part.
            let sql = """
                WITH hits AS (
                  SELECT fts.rowid AS id, bm25(fts, 12, 8, 1) AS score FROM fts JOIN notes ON notes.id = fts.rowid
                  WHERE fts MATCH ? \(filter)
                  ORDER BY (notes.name = ? COLLATE NOCASE OR notes.title = ? COLLATE NOCASE) DESC, score, notes.path LIMIT ?)
                SELECT \(Self.columns), snippet(fts, 2, '', '', '…', 12) AS snippet
                FROM fts JOIN hits ON hits.id = fts.rowid JOIN notes ON notes.id = fts.rowid
                WHERE fts MATCH ? ORDER BY (notes.name = ? COLLATE NOCASE OR notes.title = ? COLLATE NOCASE) DESC, hits.score, notes.path
                """
            return try Row.fetchAll(db, sql: sql, arguments: [match, exact, exact, limit, match, exact, exact]).map {
                SearchHit(note: try Note(row: $0), snippet: $0["snippet"])
            }
        }
    }

    /// Gives back what SQLite keeps in memory between searches.
    public func releaseMemory() { (db as? DatabasePool)?.releaseMemory() }

    public func notes(_ kinds: [NoteKind]) throws -> [Note] {
        try db.read { try Note.fetchAll($0, sql: "SELECT \(Self.columns) FROM notes WHERE kind IN (\(kinds.map { "'\($0.rawValue)'" }.joined(separator: ","))) ORDER BY path") }
    }

    /// Every issue, including those that need fixing.
    public func issues() throws -> [Issue] {
        let decoder = JSONDecoder()
        return try db.read { try String.fetchAll($0, sql: "SELECT json FROM issues ORDER BY number, note") }
            .map { try decoder.decode(Issue.self, from: Data($0.utf8)) }
    }

    public func issue(_ id: String) throws -> Issue? {
        try db.read { try String.fetchOne($0, sql: "SELECT json FROM issues JOIN notes ON notes.id=issues.note WHERE issue=?1 ORDER BY name<>?1, note", arguments: [id.uppercased()]) }
            .map { try JSONDecoder().decode(Issue.self, from: Data($0.utf8)) }
    }

    /// Another issue file claiming the same ID as this one, if there is one.
    func sharesID(_ path: String) throws -> String? {
        try db.read { try String.fetchOne($0, sql: "SELECT b.path FROM notes b JOIN issues j ON j.note=b.id WHERE b.path<>?1 AND j.issue=(SELECT issue FROM issues JOIN notes ON notes.id=issues.note WHERE path=?1)", arguments: [path]) }
    }

    /// The file's text as last indexed. Only kept for files in Hub.
    public func text(_ path: String) throws -> String? {
        try db.read { try String.fetchOne($0, sql: "SELECT raw FROM notes WHERE path=?", arguments: [path]) }
    }

    public func templates() throws -> [Template] {
        try db.read { try Row.fetchAll($0, sql: "SELECT path, raw FROM notes WHERE kind='template' AND raw IS NOT NULL AND problem IS NULL ORDER BY title COLLATE NOCASE, path") }.map { Template(MarkdownFile($0["raw"]), path: $0["path"]) }
    }

    /// Views that can't be read in full are there too, marked with what's wrong.
    public func views() throws -> [SavedView] {
        try db.read { try Row.fetchAll($0, sql: "SELECT path, raw, problem FROM notes WHERE kind='view' ORDER BY title COLLATE NOCASE, path") }.map { r in
            (r["raw"] as String?).map { SavedView(MarkdownFile($0), path: r["path"]) } ?? SavedView(unread: r["path"], r["problem"] ?? "Still downloading from iCloud")
        }
    }

    public func workspace() throws -> Workspace { try text(Workspace.path).map { Workspace(MarkdownFile($0)) } ?? Workspace() }

    /// Files that need the user's attention, with the reason.
    public func problems() throws -> [(note: Note, reason: String)] {
        let bad = try db.read { try Note.fetchAll($0, sql: "SELECT \(Self.columns) FROM notes WHERE problem IS NOT NULL ORDER BY path") }.map { ($0, $0.problem!) }
        let twice = try db.read {
            try Row.fetchAll($0, sql: "SELECT \(Self.columns), issue FROM issues JOIN notes ON notes.id=issues.note WHERE issue IN (SELECT issue FROM issues GROUP BY issue HAVING count(*)>1) ORDER BY path")
                .map { (try Note(row: $0), "Another file also uses the id \($0["issue"] as String)") }
        }
        return bad + twice
    }

    /// Items that link to this one, by file name or path.
    public func backlinks(to path: String) throws -> [Note] {
        let stem = (path as NSString).deletingPathExtension
        return try db.read {
            try Note.fetchAll($0, sql: "SELECT DISTINCT \(Self.columns) FROM links JOIN notes ON notes.id=links.note WHERE target IN (?,?) AND notes.path<>? ORDER BY notes.path",
                              arguments: [(stem as NSString).lastPathComponent, stem, path])
        }
    }

    /// Finds the file a link points to. Prefers a full path, then a Hub item, then the shortest path.
    public func resolve(_ target: String) throws -> Note? {
        try db.read {
            try Note.fetchOne($0, sql: "SELECT \(Self.columns) FROM notes WHERE path=? COLLATE NOCASE OR name=? COLLATE NOCASE ORDER BY path=? COLLATE NOCASE DESC, kind IN ('note','archived','conflict'), length(path), path",
                              arguments: [target + ".md", (target as NSString).lastPathComponent, target + ".md"])
        }
    }

    public func highestNumber() throws -> Int {
        let names = try db.read { try String.fetchAll($0, sql: "SELECT name FROM notes WHERE kind IN ('issue','archived','conflict')") }
        return names.compactMap { $0.prefixMatch(of: /HUB-(\d{1,9})/).flatMap { Int($0.1) } }.max() ?? 0
    }

    public func counts() throws -> (notes: Int, issues: Int) {
        try db.read { (try Int.fetchOne($0, sql: "SELECT count(*) FROM notes")!, try Int.fetchOne($0, sql: "SELECT count(*) FROM issues")!) }
    }
}
