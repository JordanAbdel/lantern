import AppKit
import Foundation
import GRDB
import Testing
@testable import HubCore

struct SearchQuery: Decodable { var query: String, kind: LauncherItem.Kind, name: String }
struct SearchQueries: Decodable { var tune: [SearchQuery], holdout: [SearchQuery] }

/// Real names from this Mac, frozen on 2026-12-27 so results can be compared over time.
func snapshotSearch() throws -> LauncherSearch {
    let data = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Developer/HubData")
    func lines(_ name: String) throws -> [String] { try String(contentsOf: data.appending(path: name), encoding: .utf8).split(separator: "\n").map(String.init) }
    let box = try Sandbox()
    let notes = try HubIndex(writing: box.base.appending(path: "notes.sqlite"), vault: HubPaths.developmentVault), issues = try HubIndex(writing: box.base.appending(path: "issues.sqlite"), vault: testVault)
    try notes.rebuild()
    try issues.rebuild()
    let kinds: [NoteKind] = [.note, .project, .reading, .daily]
    return LauncherSearch(catalogue: LauncherCatalogue(apps: try lines("search-apps.txt"), notes: try notes.notes(kinds) + issues.notes(kinds), issues: try issues.issues(), vault: testVault),
                          files: FileTable(paths: try lines("search-files.txt"), home: NSHomeDirectory()))
}

@Suite(.serialized) struct Stage2 {
    @Test func searchFindsTheRightThing() throws {
        let queries = try JSONDecoder().decode(SearchQueries.self, from: Data(contentsOf: URL(filePath: #filePath).deletingLastPathComponent().appending(path: "search-queries.json")))
        #expect(queries.tune.count == 70 && queries.holdout.count == 30)
        let search = try snapshotSearch()
        func place(_ q: SearchQuery) -> (Int?, [LauncherItem]) {
            let results = search.ranked(q.query)
            return (results.firstIndex { r in
                let kindMatches = r.kind == q.kind || (q.kind == .file && r.kind == .folder)
                let names = [r.title, (r.path.map { ($0 as NSString).lastPathComponent as NSString })?.deletingPathExtension ?? "", r.id.components(separatedBy: ":").last!]
                return kindMatches && names.contains(q.name)
            }, results)
        }
        var first = 0, three = 0
        for (group, list) in [("tune", queries.tune), ("holdout", queries.holdout)] {
            var f = 0, t = 0
            for q in list {
                let (at, results) = place(q)
                if at == 0 { f += 1 }
                if let at, at < 3 { t += 1 }
                // Held-back queries report only a count, so nobody tunes against them.
                if group == "tune", at != 0 { print("  “\(q.query)” wanted \(q.name), at \(at.map { String($0 + 1) } ?? "none"): \(results.prefix(3).map { "\($0.kind) \($0.title)" })") }
            }
            print("search \(group): first \(f)/\(list.count), top three \(t)/\(list.count)")
            first += f
            three += t
        }
        #expect(first >= 90)
        #expect(three >= 98)
    }

    @Test func whatWasPickedBeforeComesFirst() throws {
        let apps = ["/A/Calendar.app", "/A/Calculator.app", "/A/Capture One.app"]
        var usage = Usage()
        func top(_ q: String) -> String? { LauncherSearch(catalogue: LauncherCatalogue(apps: apps, notes: [], issues: [], vault: testVault), files: FileTable(), usage: usage).ranked(q).first?.title }
        #expect(top("ca") == "Calendar")
        usage.add("app:/A/Capture One.app", "ca", 2)
        #expect(top("ca") == "Capture One")
        #expect(top("cal") == "Calendar")
        usage.add("app:/A/Calculator.app", "", 6)
        #expect(top("cal") == "Calculator")
    }

    @Test(arguments: [("2+2", "4"), ("2 + 3 * 4", "14"), ("(2+3)*4", "20"), ("2^3^2", "512"), ("-2^2", "-4"), ("0.1+0.2", "0.3"), ("1,200 * 3", "3600"), ("15% of 80", "12"), ("80 + 10%", "88"), ("80 - 25%", "60"),
                      ("10/4", "2.5"), ("3 x 4", "12"), ("sqrt(144)", "12"), ("2(3+4)", "14"), ("$19.95*3", "59.85"), ("5 miles", "8.04672"), ("5 miles in m", "8046.72"), ("180 c to f", "356"), ("98.6f", "37"),
                      ("10kg in lb", "22.0462"), ("6 ft in cm", "182.88"), ("100 km/h in mph", "62.1371"), ("1 cup in ml", "250"), ("1.5 gb in mb", "1500"), ("90 min in hours", "1.5"), ("-40 f in c", "-40")])
    func sums(input: String, expected: String) { #expect(Calculator.answer(input)?.copy == expected) }

    @Test(arguments: ["", "2", "2026", "hello", "v2", "2026-12-27", "1/0", "5 miles in kg", "(2+3", "2+", "hub-12", "13068 v16", "chrome", "3 blind mice", "day-02", "100 usd in aud", "1.2.3", "+", "()"])
    func notSums(input: String) { #expect(Calculator.answer(input) == nil) }

    // MARK: Clipboard. Uses a private clipboard, never the real one.

    @MainActor @Test func copiedPasswordsNeverReachHistory() throws {
        let board = NSPasteboard(name: .init("hub-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        var kept: [String] = []
        let watcher = ClipWatcher(board, excluded: Set(ClipRules.passwordApps), front: "com.apple.TextEdit") { text, _ in kept.append(text) }
        func copy(_ text: String, _ types: [String] = []) {
            board.clearContents()
            board.setString(text, forType: .string)
            for t in types { board.setString(t == ClipRules.source.rawValue ? "com.bitwarden.desktop" : "", forType: .init(t)) }
        }
        copy("ordinary")
        watcher.look()
        #expect(kept == ["ordinary"])

        for app in ClipRules.passwordApps {
            watcher.cameToFront(app)
            copy("secret in \(app)")
            watcher.look()
            // Copied, then straight back to another app before the next look.
            copy("quick secret in \(app)")
            watcher.cameToFront("com.apple.TextEdit")
            // Into the password app and out again between two looks.
            watcher.cameToFront(app)
            watcher.cameToFront("com.apple.TextEdit")
            copy("late secret in \(app)")
            watcher.look()
        }
        // The copy happens before the notice that the password app is in front arrives.
        for app in ClipRules.passwordApps {
            watcher.cameToFront("com.apple.TextEdit")
            watcher.look()
            copy("early secret in \(app)")
            watcher.cameToFront(app)
            watcher.cameToFront("com.apple.TextEdit")
        }
        watcher.look()
        #expect(kept == ["ordinary"])

        for mark in ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType", "org.nspasteboard.AutoGeneratedType", ClipRules.source.rawValue] {
            copy("marked secret", [mark])
            watcher.look()
        }
        #expect(kept == ["ordinary"])
        copy("ordinary again")
        watcher.look()
        #expect(kept == ["ordinary", "ordinary again"])
    }

    @Test func clearedAndOldClipsAreGoneEverywhere() throws {
        let box = try Sandbox(), daemon = try Daemon(vault: box.vault, support: box.support)
        _ = daemon.handle(.addClip(text: "findable-secret-one", app: nil))
        _ = daemon.handle(.addClip(text: "findable-secret-two", app: nil))
        _ = daemon.handle(.saveSnippet(name: "sig", text: "Regards"))
        guard case .path(let backup) = daemon.handle(.backup) else { Testing.Issue.record("no backup"); return }
        #expect(try LocalStore(reading: box.support.appending(path: "local.sqlite")).clips().map(\.text) == ["findable-secret-two", "findable-secret-one"])
        _ = daemon.handle(.clearClips)
        #expect(try LocalStore(reading: box.support.appending(path: "local.sqlite")).snippets().map(\.text) == ["Regards"])
        // Look at the raw bytes of every file Hub wrote, in the vault too.
        #expect(FileManager.default.fileExists(atPath: backup + "/local.sqlite"))
        let walk = FileManager.default.enumerator(at: box.base, includingPropertiesForKeys: nil)!
        for case let url as URL in walk {
            guard let data = try? Data(contentsOf: url) else { continue }
            #expect(data.range(of: Data("findable-secret".utf8)) == nil, "\(url.path)")
        }
    }

    @Test func clipsAreKeptFor30DaysAndAllOfThemCanBeSearched() throws {
        let box = try Sandbox(), daemon = try Daemon(vault: box.vault, support: box.support), local = daemon.engine.local, now = Date.now.timeIntervalSince1970
        try local.write { db in
            for n in 0..<1500 { try db.execute(sql: "INSERT INTO clips(text,app,copied) VALUES(?,NULL,?)", arguments: ["clip \(n)", now - Double(n)]) }
            try db.execute(sql: "INSERT INTO clips(text,app,copied) VALUES('Ancient',NULL,?),('Nearly',NULL,?)", arguments: [now - 30 * 86400 - 5, now - 30 * 86400 + 60])
        }
        #expect(try local.clipCount() == 1501 && local.clips("ancient").isEmpty)
        #expect(try local.clips("nearly").map(\.text) == ["Nearly"] && local.clips("CLIP 1499").count == 1)
        // The rescan failing must not stop old clips from being deleted.
        try FileManager.default.removeItem(at: box.vault)
        daemon.housekeeping()
        #expect(try local.db.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM clips WHERE text='Ancient'") } == 0)
    }

    @Test func searchWorksWithTheHelperStopped() async throws {
        let box = try Sandbox()
        try autoreleasepool {
            let daemon = try Daemon(vault: box.vault, support: box.support)
            _ = daemon.handle(.create(NewIssue(title: "Book the ferry"), by: "me"))
        }
        let index = try HubIndex(reading: box.support.appending(path: "index.sqlite"), vault: box.vault)
        let search = LauncherSearch(catalogue: try LauncherCatalogue(apps: [], index: index), files: FileTable())
        #expect(search.ranked("ferry").first?.path == box.vault.appending(path: "Hub/Issues/HUB-1.md").path)
        #expect(!HubClient(box.support.appending(path: "hubd.sock")).isUp)
    }

    @Test func leftOutFoldersStayOutAfterAnUpdate() throws {
        let box = try Sandbox(), root = box.base.appending(path: "Files")
        for path in ["Files/Vault/Hub/HUB-9.md", "Files/.secret/a/x.txt", "Files/node_modules/p/y.txt", "Files/ok/z.txt"] {
            let url = box.base.appending(path: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        let out = [root.path + "/Vault"], table = FileTable(scanning: [root], excluding: out)
        let next = table.updating(["Vault/Hub", ".secret/a", "node_modules/p", "ok"].reduce(into: []) { $0.insert(root.path + "/" + $1) }, roots: [root], excluding: out)
        #expect(next.count == table.count && next.search(Matcher("hub-9"), limit: 5).isEmpty && next.search(Matcher("z.txt"), limit: 5).count == 1)
    }

    /// The launcher reads the index its own way to save memory, so check it finds exactly what a full read does.
    @Test func bothWaysOfListingNotesAgree() throws {
        let box = try Sandbox(), daemon = try Daemon(vault: box.vault, support: box.support)
        var new = NewIssue(title: "Fix “the” café login")
        new.project = "Site"
        _ = daemon.handle(.create(new, by: "me"))
        try box.put("Trips/Japan.md", "# Skiing in Japan\n")
        try box.put("Loose.md", "text\n")
        _ = daemon.handle(.rebuild)
        let index = daemon.engine.index
        let quick = try LauncherCatalogue(apps: ["/Applications/OBS.app"], index: index).items
        let full = LauncherCatalogue(apps: ["/Applications/OBS.app"], notes: try index.notes([.note, .project, .reading, .daily, .cycle, .view]), issues: try index.issues(), vault: index.vault).items
        #expect(quick == full && full.contains { $0.title == "Skiing in Japan" } && full.contains { $0.kind == .issue })
    }

    @Test(arguments: ["task ski trip in ３ days", "task call on １/２", "task pay ５ march", "task pay march ５", "task x ２０２７-０１-０１", "３+４", "５ km in m"])
    func digitsFromOtherKeyboardsDontCrash(text: String) { _ = (QuickAdd.parse(text), Calculator.answer(text)) }

    @Test func quickAdd() throws {
        let today = Day("2026-12-27")! // A Sunday.
        var want = NewIssue(title: "Fix the login page")
        want.priority = .high
        want.labels = ["bug"]
        want.due = "2026-12-28"
        #expect(QuickAdd.parse("task Fix the login page !high #bug tomorrow", today: today) == want)
        for (text, title, due) in [("task Plan the Friday party", "Plan the Friday party", nil), ("task Call Sam friday", "Call Sam", "2027-01-01"), ("task Call Sam by next friday", "Call Sam", "2027-01-01"),
                                   ("task Pay rent 8/1", "Pay rent", "2027-01-08"), ("task Pay rent on 8 Jan", "Pay rent", "2027-01-08"), ("task Tax 30 december", "Tax", "2026-12-30"), ("task Look in 3 days", "Look", "2026-12-30"),
                                   ("task Review 2027-02-01", "Review", "2027-02-01"), ("task sunday", "sunday", nil), ("task Issue #12 is odd !", "Issue #12 is odd !", nil), ("task Bad date 31/2", "Bad date 31/2", nil)] as [(String, String, String?)] {
            let new = QuickAdd.parse(text, today: today)
            #expect(new?.title == title, "\(text)")
            #expect(new?.due == due, "\(text)")
        }
        #expect(QuickAdd.parse("task") == nil && QuickAdd.parse("task !high") == nil && QuickAdd.parse("taskbar") == nil)
    }

    @Test func filesOnDiskAreFoundAndKeptCurrent() throws {
        let box = try Sandbox(), root = box.base.appending(path: "Files", directoryHint: .notDirectory), files = FileManager.default
        for p in ["Reports/Año Plan.pdf", "Reports/Old/deep.txt", "node_modules/junk.js", ".hidden/x.txt", "Thing.app/Contents/inside.txt"] {
            let url = root.appending(path: p)
            try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data().write(to: url)
        }
        var table = FileTable(scanning: [root])
        func find(_ q: String) -> [String] { table.search(Matcher(q), limit: 9).map(\.name) }
        #expect(find("ano plan") == ["Año Plan.pdf"])
        #expect(find("reports deep") == ["deep.txt"])
        #expect(find("junk") == [] && find("inside") == [] && find("thing") == ["Thing.app"])
        try files.moveItem(at: root.appending(path: "Reports/Old"), to: root.appending(path: "Reports/New"))
        try Data().write(to: root.appending(path: "Reports/fresh.txt"))
        table = table.updating([root.path + "/Reports"], roots: [root])
        #expect(find("fresh") == ["fresh.txt"] && find("new deep") == ["deep.txt"] && find("old deep") == [] && find("thing") == ["Thing.app"])
    }
}
