import Foundation
import GRDB

/// Things that can't be rebuilt from the vault. Included in every backup.
public final class LocalStore: @unchecked Sendable {
    public let db: any DatabaseReader & Sendable
    private let writer: DatabaseWriter?

    public init(writing url: URL) throws {
        var config = Configuration()
        config.busyMode = .timeout(5)
        // Overwrites what is deleted, so a cleared clipboard is really gone from the file.
        config.prepareDatabase { try $0.execute(sql: "PRAGMA secure_delete=ON") }
        let pool = try DatabasePool(path: url.path, configuration: config)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("1") { db in
            try db.execute(sql: """
                CREATE TABLE state(key TEXT PRIMARY KEY, value TEXT NOT NULL);
                CREATE TABLE opens(item TEXT NOT NULL, query TEXT NOT NULL, count REAL NOT NULL, last REAL NOT NULL, PRIMARY KEY(item, query)) WITHOUT ROWID;
                CREATE TABLE clips(id INTEGER PRIMARY KEY, text TEXT NOT NULL UNIQUE, app TEXT, copied REAL NOT NULL);
                CREATE INDEX clips_copied ON clips(copied);
                CREATE TABLE snippets(id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, text TEXT NOT NULL);
                CREATE TABLE drafts(id TEXT PRIMARY KEY, json TEXT NOT NULL, updated REAL NOT NULL);
                CREATE TABLE reviews(highlight TEXT PRIMARY KEY, due TEXT NOT NULL, interval REAL NOT NULL, ease REAL NOT NULL, count INTEGER NOT NULL, last TEXT);
                """)
        }
        try migrator.migrate(pool)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        writer = pool
        db = pool
    }

    public init(reading url: URL) throws {
        var config = Configuration()
        config.readonly = true
        config.busyMode = .timeout(2)
        db = try DatabasePool(path: url.path, configuration: config)
        writer = nil
    }

    public func write<T>(_ body: (Database) throws -> T) throws -> T {
        guard let writer else { throw DatabaseError(message: "local.sqlite is open read-only") }
        return try writer.write(body)
    }

    public func state(_ key: String) throws -> String? {
        try db.read { try String.fetchOne($0, sql: "SELECT value FROM state WHERE key=?", arguments: [key]) }
    }
    public func setState(_ key: String, _ value: String?) throws {
        try write { db in
            if let value { try db.execute(sql: "INSERT OR REPLACE INTO state VALUES(?,?)", arguments: [key, value]) }
            else { try db.execute(sql: "DELETE FROM state WHERE key=?", arguments: [key]) }
        }
    }
    public func clearClips() throws {
        try write { try $0.execute(sql: "DELETE FROM clips") }
        // Deleted text can linger in the write-ahead log until this.
        _ = try writer?.writeWithoutTransaction { try $0.checkpoint(.truncate) }
    }
    /// Leaves out clipboard history: a backup would outlive the 30 days, and "clear all".
    func copy(to url: URL) throws {
        // Made under one fixed name beside local.sqlite, so a copy cut short is replaced by the next and never kept as a backup.
        guard let writer else { return }
        let part = URL(filePath: writer.path + ".backup")
        func clear() { for end in ["", "-journal", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: part.path + end) } }
        clear()
        defer { clear() }
        try writer.writeWithoutTransaction { try $0.execute(sql: "VACUUM INTO ?", arguments: [part.path]) }
        let made = try DatabaseQueue(path: part.path)
        try made.writeWithoutTransaction { try $0.execute(sql: "DELETE FROM clips; VACUUM") }
        try made.close()
        try FileManager.default.moveItem(at: part, to: url)
    }
}
