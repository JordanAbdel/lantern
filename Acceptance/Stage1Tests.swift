import Foundation
import Testing
@testable import HubCore

@Suite(.serialized) struct Stage1 {
    // MARK: Done when 1: byte-for-byte round trip

    @Test(arguments: [HubPaths.developmentVault, testVault])
    func readingAndRewritingLeavesEveryFileIdentical(vault: URL) throws {
        let files = allMarkdown(vault)
        #expect(files.count > 200)
        for url in files {
            let data = try Data(contentsOf: url)
            guard let text = String(validating: data, as: UTF8.self) else { continue } // Hub refuses to write these.
            var file = MarkdownFile(text)
            #expect(Data(file.text.utf8) == data, "\(url.path)")
            // Setting each property to what it already is changes nothing either.
            for key in file.keys { file.set(key, file[key]) }
            #expect(Data(file.text.utf8) == data, "\(url.path) after setting the same values")
        }
    }

    @Test(arguments: ["", "\n", "---", "---\n", "---\n---", "---\n---\n", "---\na: 1\n", "\u{FEFF}---\na: 1\n---\nx", "---\r\na: 1\r\nb:\r\n  - x\r\n---\r\nbody\r\n",
                      "---\n# note\n\na: |\n  text\n  more\nb: {x: 1}\n\"odd key\": 'it''s'\n---\n\n---\nnot: this\n---\n", "a\r\nb\nc\rd", "---\na: 1\na: 2\n---\n"])
    func oddFilesSurviveTheRoundTrip(text: String) { #expect(Array(MarkdownFile(text).text.utf8) == Array(text.utf8)) }

    @Test func changingOnePropertyKeepsEverythingElse() {
        let text = "---\r\ntitle: 'Old'   # why\r\nweird: {a: [1, 2]}\r\ntags:\r\n  - one\r\n  - \"two\"\r\n---\r\nBody  \r\n"
        var file = MarkdownFile(text)
        #expect(file["title"] == .string("Old"))
        #expect(file["tags"] == .list(["one", "two"]))
        #expect(file["weird"] == .unsupported)
        file.set("title", .string("New: thing"))
        #expect(Array(file.text.utf8) == Array(text.replacingOccurrences(of: "'Old'", with: "\"New: thing\"").utf8))
    }

    @Test(arguments: ["plain", "with: colon", "#hash", "a #b", "[x]", "123", "2027-01-01", "true", "null", "~", "\"q\"", "back\\slash", "it's", "'x'", "- dash", " lead", "trail ", "tab\there", "line\nbreak", "日本語", "café", "a, b", "end:", "@me", "%", "🙂", "[[link]]", "{", "e\u{301}", "\u{7}"])
    func valuesComeBackAsWritten(value: String) {
        var file = MarkdownFile(body: "")
        file.set("one", .string(value))
        file.set("many", .list([value, "x", value]))
        let read = MarkdownFile(file.text)
        #expect(read["one"].text == value)
        #expect(read["many"] == .list([value, "x", value]))
        #expect(read.problem == nil)
    }

    // MARK: Done when 2: writes outside Hub fail

    @Test func writesOutsideHubFail() throws {
        let box = try Sandbox(), files = FileManager.default
        try box.put("Notes/keep.md", "keep")
        let writer = try VaultWriter(vault: box.vault)
        try box.put("Hub/Issues/in.md", "in")
        let outside = box.base.appending(path: "Outside")
        try files.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("safe".utf8).write(to: outside.appending(path: "target.md"))
        let hub = box.vault.appending(path: "Hub")
        try files.createSymbolicLink(at: hub.appending(path: "LinkOut"), withDestinationURL: outside)
        try files.createSymbolicLink(at: hub.appending(path: "LinkNotes"), withDestinationURL: box.vault.appending(path: "Notes"))
        try files.createSymbolicLink(at: hub.appending(path: "file.md"), withDestinationURL: outside.appending(path: "target.md"))
        try files.createSymbolicLink(at: hub.appending(path: "dangling.md"), withDestinationURL: outside.appending(path: "new.md"))

        for path in ["Notes/keep.md", "new.md", "../escape.md", "Hub/../Notes/keep.md", "Hub/../../escape.md", "/etc/hub.md", "Hub", "Hub/", "", "Hubble/x.md",
                     "Hub/LinkOut/target.md", "Hub/LinkOut/deep/new.md", "Hub/LinkNotes/keep.md", "Hub/file.md", "Hub/dangling.md", "Hub/./x.md", "Hub//x.md", "Hub/a\0b.md"] {
            #expect(throws: VaultError.self, "create \(path)") { try writer.create(path, "bad") }
            #expect(throws: VaultError.self, "replace \(path)") { try writer.replace(path, with: "bad", expecting: Data("keep".utf8)) }
            #expect(throws: VaultError.self, "append \(path)") { try writer.append(path, line: "bad") }
            #expect(throws: VaultError.self, "archive \(path)") { try writer.archive(path) }
            #expect(throws: VaultError.self, "move to \(path)") { try writer.move("Hub/Issues/in.md", to: path) }
        }
        #expect(try box.get("Notes/keep.md") == "keep")
        #expect(try box.get("Hub/Issues/in.md") == "in")
        #expect(try String(contentsOf: outside.appending(path: "target.md"), encoding: .utf8) == "safe")
        #expect(try files.contentsOfDirectory(atPath: outside.path) == ["target.md"])
        #expect(try files.contentsOfDirectory(atPath: box.base.path).sorted() == ["Outside", "Vault"])
        #expect(try files.contentsOfDirectory(atPath: box.vault.path).sorted() == ["Hub", "Notes"])
    }

    @Test func hubItselfMayNotBeALink() throws {
        let box = try Sandbox(), elsewhere = box.base.appending(path: "Elsewhere")
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: box.vault.appending(path: "Hub"), withDestinationURL: elsewhere)
        #expect(throws: VaultError.self) { try VaultWriter(vault: box.vault) }
    }

    // The path is refused before anything is opened, so this never reads or writes the real vault.
    @Test func theRealVaultIsRefused() {
        #expect(throws: VaultError.self) { try VaultWriter(vault: HubPaths.iCloudRoot.appending(path: "iCloud~md~obsidian/Documents/ObsidianHub")) }
    }

    // MARK: Done when 3: the index can be deleted

    @Test func deletingTheIndexGivesTheSameSearchResults() throws {
        let box = try Sandbox(), first = box.base.appending(path: "a.sqlite")
        let queries = ["camera", "led volume", "hub-12", "cafe", "render li", "東京", "italian", "the", "\"quoted", "a-b", "project-0", "zurich lens", "note 00042", "xyzzy", "*", "AND", "title:x"]
        for vault in [HubPaths.developmentVault, testVault] {
            func results(_ index: HubIndex) throws -> [[SearchHit]] { try queries.map { try index.search($0, limit: 50) } }
            var index: HubIndex? = try HubIndex(writing: first, vault: vault)
            #expect(try index!.rebuild() > 100)
            let before = try results(index!), issues = try index!.issues()
            #expect(before.flatMap(\.self).count > 50)
            index = nil
            for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: first.path + suffix) }
            index = try HubIndex(writing: first, vault: vault)
            try index!.rebuild()
            #expect(try results(index!) == before)
            #expect(try index!.issues() == issues)
        }
    }

    @Test func anIncrementalIndexMatchesARebuiltOne() throws {
        let box = try Sandbox()
        for n in 1...40 { try box.put("Notes/n\(n).md", "# Note \(n)\n\nwords alpha \(n % 3 == 0 ? "beta" : "gamma")\n") }
        let engine = try Engine(vault: box.vault, support: box.support)
        for n in 1...10 { try box.put("Notes/n\(n).md", "# Changed \(n)\n\nalpha beta\n") }
        try FileManager.default.removeItem(at: box.vault.appending(path: "Notes/n20.md"))
        try FileManager.default.moveItem(at: box.vault.appending(path: "Notes/n21.md"), to: box.vault.appending(path: "Notes/moved.md"))
        try engine.scan()
        let queries = ["alpha", "beta", "changed", "note 2", "moved"]
        let before = try queries.map { try engine.index.search($0, limit: 100) }
        try engine.index.rebuild()
        #expect(try queries.map { try engine.index.search($0, limit: 100) } == before)
        #expect(try engine.index.search("note 20").isEmpty)
    }

    // MARK: Done when 4: conflicts

    @Test func unchangedFileIsWritten() throws {
        let box = try Sandbox(), text = issueText("HUB-1")
        try box.put("Hub/Issues/HUB-1.md", text)
        let engine = try Engine(vault: box.vault, support: box.support)
        let result = try engine.edit([Edit(path: "Hub/Issues/HUB-1.md", base: text, properties: ["priority": .string("high")])])
        guard case .saved = result[0] else { Testing.Issue.fail(result); return }
        #expect(try box.get("Hub/Issues/HUB-1.md").contains("priority: high"))
        #expect(try box.list("Hub/Issues") == ["HUB-1.md"])
    }

    @Test func differentPropertiesAreMerged() throws {
        let box = try Sandbox(), base = issueText("HUB-1")
        try box.put("Hub/Issues/HUB-1.md", base)
        let engine = try Engine(vault: box.vault, support: box.support)
        try box.put("Hub/Issues/HUB-1.md", base.replacingOccurrences(of: "labels: [bug]", with: "labels: [bug, idea]\nmine: \"keep\"").replacingOccurrences(of: "Line three", with: "Line 3"))
        let result = try engine.edit([Edit(path: "Hub/Issues/HUB-1.md", base: base, properties: ["priority": .string("high")], body: MarkdownFile(base).body.replacingOccurrences(of: "Line one", with: "Line 1"))])
        guard case .saved = result[0] else { Testing.Issue.fail(result); return }
        let now = try box.get("Hub/Issues/HUB-1.md")
        for part in ["priority: high", "labels: [bug, idea]", "mine: \"keep\"", "Line 1", "Line two", "Line 3"] { #expect(now.contains(part), "\(part)") }
        #expect(try box.list("Hub/Issues") == ["HUB-1.md"])
    }

    @Test(arguments: [("priority: low", "priority: urgent"), ("Line one", "Line uno")])
    func clashingEditsKeepBothVersions(change: (String, String)) throws {
        let box = try Sandbox(), base = issueText("HUB-1")
        try box.put("Hub/Issues/HUB-1.md", base)
        let engine = try Engine(vault: box.vault, support: box.support)
        engine.clock = { try! Date("2026-12-27T20:15:00Z", strategy: .iso8601) }
        let theirs = base.replacingOccurrences(of: change.0, with: change.1)
        try box.put("Hub/Issues/HUB-1.md", theirs)
        let edit = Edit(path: "Hub/Issues/HUB-1.md", base: base, properties: ["priority": .string("high")], body: MarkdownFile(base).body.replacingOccurrences(of: "Line one", with: "Line 1"))
        for expected in ["", " 2"] {
            guard case .conflict(_, let copy) = try engine.edit([edit])[0] else { Testing.Issue.record("expected a conflict"); return }
            #expect(copy == "Hub/Issues/HUB-1 (conflict \(Stamp.file(engine.clock()))\(expected)).md")
            #expect(try box.get("Hub/Issues/HUB-1.md") == theirs)
            let mine = try box.get(copy)
            #expect(mine.contains("priority: high") && mine.contains("Line 1"))
        }
        #expect(try engine.index.issues().count == 1)
        #expect(try engine.index.problems().isEmpty)
        #expect(try engine.index.notes([.conflict]).count == 2)
    }

    @Test func anEditToAFileThatHasGoneIsKept() throws {
        let box = try Sandbox(), base = issueText("HUB-1")
        try box.put("Hub/Issues/HUB-1.md", base)
        let engine = try Engine(vault: box.vault, support: box.support)
        try FileManager.default.removeItem(at: box.vault.appending(path: "Hub/Issues/HUB-1.md"))
        guard case .conflict(_, let copy) = try engine.edit([Edit(path: "Hub/Issues/HUB-1.md", base: base, properties: ["title": .string("Kept")])])[0] else { Testing.Issue.record("expected a conflict"); return }
        #expect(try box.get(copy).contains("title: Kept"))
        #expect(!box.exists("Hub/Issues/HUB-1.md"))
    }

    @Test func randomLineEditsMergeOrRefuseButNeverLoseText() {
        var random = Seeded(7)
        for _ in 0..<3000 {
            let base = (0..<Int.random(in: 0...8, using: &random)).map { "b\($0)\n" }
            func change(_ tag: String) -> [String] {
                var lines = base
                for n in 0..<Int.random(in: 0...2, using: &random) {
                    let at = Int.random(in: 0...lines.count, using: &random)
                    if at < lines.count, Bool.random(using: &random) { lines[at] = "\(tag)\(n)\n" } else { lines.insert("\(tag)\(n)\n", at: at) }
                }
                return lines
            }
            let a = change("x"), b = change("y")
            guard let merged = Merge.threeWay(base: base.joined(), a: a.joined(), b: b.joined()) else { continue }
            let lines = Set(MarkdownFile.lines(merged))
            for line in a + b where !line.hasPrefix("b") { #expect(lines.contains(line)) }
            for line in base where a.contains(line) && b.contains(line) { #expect(lines.contains(line)) }
        }
    }

    // MARK: Done when 5: stopping hubd mid-write

    @Test func stoppingTheHelperMidWriteCorruptsNothing() throws {
        let box = try Sandbox(), client = HubClient(box.support.appending(path: "hubd.sock"))
        let filler = String(repeating: "A long line of text to make each write take a while.\n", count: 20000)
        // Every version ends with the same number as its title, so a torn or mixed file is obvious.
        func version(_ n: Int) -> String { issueText("HUB-1", "Version \(n)", body: "\n" + filler + "END \(n)\n") }
        try box.put("Hub/Issues/HUB-1.md", version(0))
        try box.put("Notes/other.md", "untouched")
        var random = Seeded(42), interrupted = 0, versions = Set<Int>()
        var midWrite = 0, round = 0
        func halfWritten() throws -> Int { try box.list("Hub/Issues").filter { $0.hasPrefix(".hub-tmp-") }.count }
        // Count only stops that left a half-finished file behind, so all 100 really are mid-write.
        while midWrite < 100, round < 600 {
            round += 1
            let (p, _) = try start("hubd", [], box)
            #expect(wait(20) { client.isUp }, "hubd didn’t start in round \(round)")
            #expect(try halfWritten() == 0)
            let stop = LockedFlag()
            let done = DispatchSemaphore(value: 0)
            let started = DispatchSemaphore(value: 0)
            Thread {
                var n = round * 100_000
                while !stop.value {
                    n += 1
                    guard let text = try? box.get("Hub/Issues/HUB-1.md") else { break }
                    var body = MarkdownFile(text).body
                    body = body[..<body.range(of: "END ", options: .backwards)!.lowerBound] + "END \(n)\n"
                    if n % 100_000 == 3 { started.signal() }
                    if (try? client.call(.edit([Edit(path: "Hub/Issues/HUB-1.md", base: text, properties: ["title": .string("Version \(n)")], body: body)], by: "me"))) == nil { stop.interrupted = true; break }
                }
                started.signal()
                done.signal()
            }.start()
            started.wait()
            _ = try wait(2, every: 50) { try halfWritten() > 0 }
            usleep(UInt32.random(in: 0...200, using: &random))
            kill(p.processIdentifier, SIGKILL)
            p.waitUntilExit()
            done.wait()
            if stop.interrupted { interrupted += 1 }
            if try halfWritten() > 0 { midWrite += 1 }

            let text = try box.get("Hub/Issues/HUB-1.md"), file = MarkdownFile(text)
            let n = file["title"].text!.dropFirst("Version ".count)
            versions.insert(Int(n)!)
            #expect(file.problem == nil)
            #expect(file.body == "\n" + filler + "END \(n)\n", "round \(round)")
            #expect(try box.get("Notes/other.md") == "untouched")
            #expect(try box.list("Hub/Issues").filter { !$0.hasPrefix(".") } == ["HUB-1.md"])
        }
        #expect(interrupted == round)
        #expect(midWrite == 100)
        print("stopped \(round) times, \(midWrite) of them while a file was being written")
        #expect(versions.count > 90)
        // Afterwards it starts cleanly, tidies up, and every activity line but torn ones still reads.
        let (p, _) = try start("hubd", [], box)
        defer { p.terminate() }
        #expect(wait(20) { client.isUp })
        #expect(try box.list("Hub/Issues") == ["HUB-1.md"])
        let month = try box.list("Hub/Activity")[0]
        let lines = try box.get("Hub/Activity/\(month)").split(separator: "\n")
        #expect(lines.count > 100)
        for line in lines { #expect((try? JSONSerialization.jsonObject(with: Data(line.utf8))) != nil) }
    }

    // MARK: Faults found in review on 2026-12-27

    @Test func addingABodyNeverBreaksTheProperties() {
        var file = MarkdownFile("---\na: 1\n---")
        file.body = "New text\n"
        #expect(file.text == "---\na: 1\n---\nNew text\n")
    }

    @Test func commentsAndBlankLinesSurviveEveryKindOfEdit() {
        let text = "---\nstatus: Todo # now\n# keep this\n\n# and this\ntags: # mine\n  # first\n  - one # why\n  - two\n  # last\nend: x\n---\n"
        var file = MarkdownFile(text)
        file.set("status", .string("Done"))
        #expect(file.text == text.replacingOccurrences(of: "Todo", with: "Done"))
        file = MarkdownFile(text)
        file.set("tags", .list(["one", "two", "three"]))
        #expect(file.text == text.replacingOccurrences(of: "  - two\n", with: "  - two\n  - three\n") || file.text == text.replacingOccurrences(of: "  # last\n", with: "  # last\n  - three\n"))
        #expect(MarkdownFile(file.text)["tags"] == .list(["one", "two", "three"]))
        file.set("tags", .list([]))
        file.set("status", nil)
        for part in ["# keep this", "# and this", "# first", "# last", "# mine", "end: x"] { #expect(file.text.contains(part), "\(part)") }
        #expect(MarkdownFile(file.text).problem == nil)
    }

    @Test(arguments: ["0o17", "1_000", "0x1F", "12:30", "y", "N", "+5", ".5"])
    func textThatLooksLikeANumberIsQuoted(value: String) {
        var file = MarkdownFile(body: "")
        file.set("a", .string(value))
        #expect(file.text.contains("a: \"\(value)\""))
    }

    /// Goes through the real writer, unlike the first round-trip test.
    @Test func everyNoteSurvivesBeingSavedByHub() throws {
        let box = try Sandbox(), writer = try VaultWriter(vault: box.vault)
        for (n, url) in allMarkdown(HubPaths.developmentVault).enumerated() {
            let data = try Data(contentsOf: url)
            guard let text = String(validating: data, as: UTF8.self) else { continue }
            let path = "Hub/Copy/\(n).md"
            try writer.create(path, text)
            #expect(try writer.read(path) == data)
            var file = MarkdownFile(text)
            guard file.problem == nil else { continue }
            let before = file.keys.filter { $0 != "hub-test" }.map { file.raw($0) }
            file.set("hub-test", .string("x"))
            try writer.replace(path, with: file.text, expecting: data)
            let saved = MarkdownFile(String(decoding: try writer.read(path), as: UTF8.self))
            #expect(saved.keys.filter { $0 != "hub-test" }.map { saved.raw($0) } == before && saved.body == file.body && saved["hub-test"].text == "x", "\(url.path)")
        }
    }

    @Test func duplicatesCannotBeEditedOrArchived() throws {
        let box = try Sandbox(), text = issueText("HUB-1")
        try box.put("Hub/Issues/HUB-1.md", text)
        try box.put("Hub/Issues/HUB-1 2.md", text)
        let engine = try Engine(vault: box.vault, support: box.support)
        for path in ["Hub/Issues/HUB-1.md", "Hub/Issues/HUB-1 2.md"] {
            guard case .failed = try engine.edit([Edit(path: path, base: text, properties: ["priority": .string("high")])])[0] else { Testing.Issue.record("edited \(path)"); return }
            #expect(throws: HubError.self) { try engine.archive([path]) }
            #expect(try box.get(path) == text)
        }
        #expect(try engine.index.issue("HUB-1")?.path == "Hub/Issues/HUB-1.md")
    }

    @Test func filesSetAsideByICloudNeverVanish() throws {
        let box = try Sandbox(), away = (box.vault.path + "/Hub/Issues/").replacingOccurrences(of: "//", with: "/")
        try box.put("Hub/Issues/HUB-1.md", issueText("HUB-1", "Seen before"))
        try box.put("Hub/Issues/HUB-2.md", issueText("HUB-2", "Never seen"))
        let hidden = OSet([away + "HUB-2.md"])
        defer { hidden.clear() }
        let engine = try Engine(vault: box.vault, support: box.support)
        #expect(try engine.index.issues().map(\.title) == ["Seen before", "HUB-2"])
        #expect(try engine.index.problems().map(\.reason) == ["Still downloading from iCloud"])
        hidden.add(away + "HUB-1.md")
        for _ in 0..<2 {
            try engine.rebuild()
            #expect(try engine.index.issues().map(\.title) == ["Seen before", "HUB-2"])
            #expect(try engine.index.search("seen before").count == 1)
        }
        guard case .failed = try engine.edit([Edit(path: "Hub/Issues/HUB-1.md", base: issueText("HUB-1", "Seen before"), properties: ["priority": .string("high")])])[0] else { Testing.Issue.record("edited a file that isn’t here"); return }
        hidden.clear()
        try engine.scan()
        #expect(try engine.index.issues().map(\.title) == ["Seen before", "Never seen"])
    }

    @Test func anAppStillSavingWhenHubReplacesTheFileLosesNothing() throws {
        let box = try Sandbox(), text = issueText("HUB-1")
        try box.put("Hub/Issues/HUB-1.md", text)
        let engine = try Engine(vault: box.vault, support: box.support)
        // Another app has the file open, Hub saves, and then the other app writes.
        let open = try FileHandle(forWritingTo: box.vault.appending(path: "Hub/Issues/HUB-1.md"))
        guard case .saved = try engine.edit([Edit(path: "Hub/Issues/HUB-1.md", base: text, properties: ["priority": .string("high")])])[0] else { Testing.Issue.record("not saved"); return }
        try open.seekToEnd()
        try open.write(contentsOf: Data("Late words\n".utf8))
        try open.close()
        try engine.keepLateWrites(olderThan: 0)
        let copies = try box.list("Hub/Issues").filter { $0.contains("(conflict") }
        #expect(copies.count == 1)
        #expect(try box.get("Hub/Issues/" + (copies.first ?? "HUB-1.md")).hasSuffix("Late words\n"))
        #expect(try box.get("Hub/Issues/HUB-1.md").contains("priority: high"))
        try engine.keepLateWrites(olderThan: 0)
        #expect(try box.list("Hub/Issues").count == 2)
        #expect(try FileManager.default.contentsOfDirectory(atPath: box.support.appending(path: "Replaced").path).isEmpty)
    }

    @Test func tagsAndCreationDateSurviveASave() throws {
        let box = try Sandbox(), writer = try VaultWriter(vault: box.vault), url = box.vault.appending(path: "Hub/a.md"), born = Date(timeIntervalSince1970: 1_600_000_000)
        try writer.create("Hub/a.md", "one")
        #expect(setxattr(url.path, "com.example.tag", "red", 3, 0, 0) == 0)
        try FileManager.default.setAttributes([.creationDate: born], ofItemAtPath: url.path)
        try writer.replace("Hub/a.md", with: "two", expecting: Data("one".utf8))
        #expect(getxattr(url.path, "com.example.tag", nil, 0, 0, 0) == 3)
        #expect(try FileManager.default.attributesOfItem(atPath: url.path)[.creationDate] as? Date == born)
        #expect(throws: VaultError.self) { try writer.replace("Hub/a.md", with: "three", expecting: Data("one".utf8)) }
        #expect(try box.get("Hub/a.md") == "two" && box.list("Hub") == ["a.md"])
    }

    @Test func anUnclosedBlockIsNeverEdited() throws {
        let box = try Sandbox(), text = "---\ntitle: Broken\nstate: started\n"
        try box.put("Hub/Projects/p.md", text)
        let engine = try Engine(vault: box.vault, support: box.support)
        guard case .failed = try engine.edit([Edit(path: "Hub/Projects/p.md", base: text, properties: ["state": .string("done")])])[0] else { Testing.Issue.record("edited"); return }
        #expect(try box.get("Hub/Projects/p.md") == text)
        #expect(try engine.index.problems().count == 1)
        #expect(try engine.index.search("a\0b").isEmpty)
    }

    @Test func deletingTheIndexDuringEditsLosesNothing() throws {
        let box = try Sandbox()
        try box.put("Hub/Issues/HUB-1.md", issueText("HUB-1"))
        let engine = try Engine(vault: box.vault, support: box.support), stop = LockedFlag(), done = DispatchSemaphore(value: 0)
        Thread {
            while !stop.value {
                for suffix in ["", "-wal", "-shm"] { unlink(box.support.path + "/index.sqlite" + suffix) }
                try? engine.scan()
            }
            done.signal()
        }.start()
        for n in 1...150 {
            let text = try box.get("Hub/Issues/HUB-1.md")
            // The index may vanish part-way, which can fail the call, but the file must stay whole.
            _ = try? engine.edit([Edit(path: "Hub/Issues/HUB-1.md", base: text, properties: ["title": .string("Title \(n)")])])
            #expect(try box.get("Hub/Issues/HUB-1.md").contains("title: Title \(n)\n"))
        }
        stop.interrupted = true
        done.wait()
        #expect(try box.list("Hub/Issues") == ["HUB-1.md"])
    }

    // MARK: Other rules in sections 1 to 4

    @Test func deleteMovesToTheArchiveAndIDsAreNeverReused() throws {
        let box = try Sandbox(), engine = try Engine(vault: box.vault, support: box.support)
        for n in 1...3 { #expect(try engine.create(NewIssue(title: "Issue \(n)")).id == "HUB-\(n)") }
        #expect(try engine.archive(["Hub/Issues/HUB-3.md"]) == ["Hub/Archive/HUB-3.md"])
        #expect(try box.get("Hub/Archive/HUB-3.md").contains("Issue 3"))
        #expect(try engine.create(NewIssue(title: "Next")).id == "HUB-4")
        // Even if Obsidian deletes the newest file and Hub's own records are gone.
        try FileManager.default.removeItem(at: box.vault.appending(path: "Hub/Issues/HUB-4.md"))
        let fresh = try Engine(vault: box.vault, support: box.base.appending(path: "Support2"))
        #expect(try fresh.create(NewIssue(title: "Next")).id == "HUB-5")
        try fresh.restore("Hub/Archive/HUB-3.md", to: "Hub/Issues/HUB-3.md")
        #expect(try fresh.index.issue("HUB-3")?.title == "Issue 3")
    }

    @Test func twoFilesWithOneIDAreReportedAndLeftAlone() throws {
        let box = try Sandbox()
        try box.put("Hub/Issues/HUB-1.md", issueText("HUB-1", "First"))
        try box.put("Hub/Issues/HUB-1 2.md", issueText("HUB-1", "Second"))
        let engine = try Engine(vault: box.vault, support: box.support)
        #expect(Set(try engine.index.problems().filter { $0.reason.contains("also uses the id") }.map(\.note.path)) == ["Hub/Issues/HUB-1.md", "Hub/Issues/HUB-1 2.md"])
        #expect(try box.get("Hub/Issues/HUB-1.md") == issueText("HUB-1", "First"))
        #expect(try box.get("Hub/Issues/HUB-1 2.md") == issueText("HUB-1", "Second"))
    }

    @Test func brokenFilesStillAppear() throws {
        let box = try Sandbox()
        let broken = ["HUB-1": "", "HUB-2": "no properties", "HUB-3": "---\ntype: issue\nid: HUB-3\ntitle: never closed\n", "HUB-4": issueText("HUB-9"),
                      "HUB-5": issueText("HUB-5").replacingOccurrences(of: "Todo", with: "Nonsense"), "HUB-6": issueText("HUB-6", extra: "due: someday\nestimate: lots\n"),
                      "HUB-7": issueText("HUB-7", "{a: b}")]
        for (id, text) in broken { try box.put("Hub/Issues/\(id).md", text) }
        try Data([0xFF, 0xFE, 0x00, 0x41]).write(to: box.vault.appending(path: "Hub/Issues/HUB-8.md"))
        let engine = try Engine(vault: box.vault, support: box.support)
        #expect(try engine.index.issues().count == 8)
        #expect(Set(try engine.index.problems().map(\.note.name)) == Set((1...8).map { "HUB-\($0)" }))
        for (id, text) in broken { #expect(try box.get("Hub/Issues/\(id).md") == text) }
    }

    @Test func hubIsBackedUpBeforeTheFirstRun() throws {
        let box = try Sandbox()
        try box.put("Hub/Issues/HUB-1.md", issueText("HUB-1"))
        _ = try Engine(vault: box.vault, support: box.support)
        let backups = try FileManager.default.contentsOfDirectory(at: box.support.appending(path: "Backups"), includingPropertiesForKeys: nil)
        #expect(backups.count == 1)
        #expect(try String(contentsOf: backups[0].appending(path: "Issues/HUB-1.md"), encoding: .utf8) == issueText("HUB-1"))
        #expect(FileManager.default.fileExists(atPath: backups[0].appending(path: "local.sqlite").path))
    }

    @Test func theCommandLineToolAndWatcherWork() throws {
        let box = try Sandbox()
        try box.put("Notes/plan.md", "# Garden plan\n\nTomatoes\n")
        #expect(try hub(["issue", "create", "Nope"], box).code != 0)
        #expect(try hub(["reindex"], box).code == 0)
        #expect(try hub(["search", "tomatoes"], box).output.contains("Garden plan"))
        let (p, _) = try start("hubd", [], box)
        defer { p.terminate() }
        let client = HubClient(box.support.appending(path: "hubd.sock"))
        #expect(wait(20) { client.isUp })
        let (second, _) = try start("hubd", [], box)
        second.waitUntilExit()
        #expect(second.terminationStatus != 0, "a second hubd must refuse to start")

        #expect(try hub(["issue", "create", "Fix the login page", "--priority", "high", "--label", "bug", "--due", "2027-01-08"], box).code == 0)
        let list = try hub(["issue", "list", "--json"], box).output
        let issues = try JSONDecoder().decode([HubCore.Issue].self, from: Data(list.utf8))
        #expect(issues.map(\.title) == ["Fix the login page"] && issues[0].priority == .high && issues[0].labels == ["bug"] && issues[0].due == "2027-01-08")
        #expect(try hub(["issue", "set", "hub-1", "--status", "done"], box).code == 0)
        #expect(try box.get("Hub/Issues/HUB-1.md").contains(/completed: \d{4}-/))

        // An outside edit shows up by itself, and so does a rename that only changes case.
        try box.put("Notes/plan.md", "# Garden plan\n\nPumpkins\n")
        #expect(try wait { try hub(["search", "pumpkins"], box).output.contains("Garden plan") })
        try FileManager.default.moveItem(at: box.vault.appending(path: "Notes/plan.md"), to: box.vault.appending(path: "Notes/PLAN.md"))
        #expect(try wait { let o = try hub(["search", "pumpkins"], box).output; return o.contains("PLAN.md") && !o.contains("plan.md") })

        // Deleting the index while hubd runs is safe.
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: box.support.appending(path: "index.sqlite" + suffix).path) }
        #expect(try hub(["reindex"], box).code == 0)
        #expect(try hub(["search", "pumpkins"], box).output.contains("PLAN.md"))

        let mode = try FileManager.default.attributesOfItem(atPath: box.support.appending(path: "hubd.sock").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    /// Found while testing the launcher: with Windows line endings, the whole note became its title.
    @Test func titleStopsAtTheEndOfTheHeadingWithWindowsLineEndings() throws {
        let box = try Sandbox()
        try Data("# Camera notes\r\n\r\nThe body.\r\n".utf8).write(to: box.vault.appending(path: "Windows.md"))
        let engine = try Engine(vault: box.vault, support: box.support)
        let titles = try engine.index.notes([.note]).map(\.title)
        #expect(titles == ["Camera notes"])
    }
}

/// Files to treat as set aside by iCloud, for one test.
final class OSet {
    private var mine: Set<String>
    init(_ paths: Set<String>) { mine = paths; VaultWriter.pretendDataless.withLock { $0.formUnion(paths) } }
    func add(_ path: String) { mine.insert(path); VaultWriter.pretendDataless.withLock { _ = $0.insert(path) } }
    func clear() { let paths = mine; VaultWriter.pretendDataless.withLock { $0.subtract(paths) }; mine = [] }
}

final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool { lock.withLock { flag } }
    var interrupted: Bool { get { value } set { lock.withLock { flag = newValue } } }
}

struct Seeded: RandomNumberGenerator {
    var state: UInt64
    init(_ seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

extension Testing.Issue {
    static func fail(_ result: [EditResult]) { record("expected a save, got \(result)") }
}
