import Foundation
import GRDB

/// Everything `hubd` does, kept here so tests can run it too.
public final class Daemon: @unchecked Sendable {
    public let engine: Engine
    private let vault: URL, support: URL
    private var watcher: Watcher?
    private var server: SocketServer?
    private let lockFile: Int32
    private var timer: DispatchSourceTimer?

    public init(vault: URL, support: URL) throws {
        self.vault = vault
        self.support = support
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        lockFile = open(support.appending(path: "hubd.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lockFile >= 0, flock(lockFile, LOCK_EX | LOCK_NB) == 0 else { throw HubError("hubd is already running") }
        engine = try Engine(vault: vault, support: support)
    }

    public func start() throws {
        watcher = try Watcher(vault: vault, onChange: { [weak self] in self?.attempt("index changes") { [paths = $0] in try $0.filesChanged(paths) } },
                              onRescan: { [weak self] in self?.attempt("rescan") { try $0.scan() } })
        attempt("scan") { try $0.scan() } // Catches anything that changed while the watcher was starting.
        server = try SocketServer(support.appending(path: "hubd.sock")) { [weak self] in self?.handle($0) ?? .error("hubd is stopping") }
        server?.run()
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 5, repeating: 60)
        timer.setEventHandler { [weak self] in self?.housekeeping() }
        timer.resume()
        self.timer = timer
    }

    private func attempt(_ what: String, _ body: (Engine) throws -> Void) {
        do { try body(engine) } catch { FileHandle.standardError.write(Data("hubd: couldn't \(what): \(error)\n".utf8)) }
    }

    func housekeeping() {
        // Each on its own, so one that keeps failing can't stop the others.
        attempt("delete old clips") { try $0.local.deleteOldClips() }
        attempt("scan") { try $0.scan() } // iCloud downloads don't always send a file event.
        attempt("run cycles") { try $0.runCycles() }
        attempt("update the daily note") { try $0.daily(create: false) }
        attempt("keep late writes") { try $0.keepLateWrites() }
        attempt("back up") { engine in
            let today = Day().description
            if try engine.local.state("last-backup") != today {
                try engine.backup()
                try engine.local.setState("last-backup", today)
            }
        }
    }

    public func handle(_ request: Request) -> Response {
        do {
            let local = engine.local, now = Date.now.timeIntervalSince1970
            switch request {
            case .ping: return .pong(vault: vault.path, version: Helper.version)
            case .rebuild: return .count(try engine.rebuild())
            case .backup: return .path(try engine.backup().path)
            case .create(let new, let by): return .issue(try engine.create(new, by: by))
            case .createFile(let path, let text, let by): try engine.createFile(path, text, by: by); return .path(path)
            case .saveArticle(let address, let by):
                guard let url = PageFetcher.address(address) else { return .error("That isn’t a web address") }
                return .article(try engine.saveArticle(url, by: by))
            case .refetchArticle(let path, let by): return .article(try engine.refetchArticle(path, by: by))
            case .daily: return .path(try engine.daily() ?? "")
            case .settings(let new, let base, let renamed, let by): return .edits(try engine.save(settings: new, from: base, renamed: renamed, by: by))
            case .favourite(let path, let on): return .edits(try engine.favourite(path, on))
            case .edit(let edits, let by): return .edits(try engine.edit(edits, by: by))
            case .archive(let paths, let by): return .paths(try engine.archive(paths, by: by))
            case .restore(let from, let to, let by): try engine.restore(from, to: to, by: by)
            case .opened(let item, let query):
                // Older opens count for less: the weight halves every 30 days.
                for q in Set(["", query]) {
                    try local.write { try $0.execute(sql: """
                        INSERT INTO opens VALUES(?1,?2,1,?3) ON CONFLICT(item,query)
                        DO UPDATE SET count = count * pow(0.5, (?3 - last) / 2592000.0) + 1, last = ?3
                        """, arguments: [item, q, now]) }
                }
            case .addClip(let text, let app):
                guard text.utf8.count <= 1 << 20 else { return .error("That’s too long for clipboard history") }
                try local.write { try $0.execute(sql: "INSERT INTO clips(text,app,copied) VALUES(?1,?2,?3) ON CONFLICT(text) DO UPDATE SET copied=?3, app=?2", arguments: [text, app, now]) }
            case .deleteClip(let id): try local.write { try $0.execute(sql: "DELETE FROM clips WHERE id=?", arguments: [id]) }
            case .clearClips: try local.clearClips()
            case .saveSnippet(let name, let text): try local.write { try $0.execute(sql: "INSERT INTO snippets(name,text) VALUES(?1,?2) ON CONFLICT(name) DO UPDATE SET text=?2", arguments: [name, text]) }
            case .deleteSnippet(let name): try local.write { try $0.execute(sql: "DELETE FROM snippets WHERE name=?", arguments: [name]) }
            case .setState(let key, let value): try local.setState("ui:" + key, value)
            case .saveDraft(let id, let json): try local.write { try $0.execute(sql: "INSERT OR REPLACE INTO drafts VALUES(?,?,?)", arguments: [id, json, now]) }
            case .deleteDraft(let id): try local.write { try $0.execute(sql: "DELETE FROM drafts WHERE id=?", arguments: [id]) }
            case .review(let highlight, let due, let interval, let ease):
                try local.write { try $0.execute(sql: """
                    INSERT INTO reviews VALUES(?1,?2,?3,?4,1,?5) ON CONFLICT(highlight) DO UPDATE SET due=?2, interval=?3, ease=?4, count=count+1, last=?5
                    """, arguments: [highlight, due, interval, ease, Day().description]) }
            }
            return .ok
        } catch { return .error("\(error)") }
    }
}
