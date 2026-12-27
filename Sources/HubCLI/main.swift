import Foundation
import HubCore

let usage = """
    usage: hub <command> [--json]

      status                         vault, helper and counts
      search <words> [--kind issue]  [--limit 20]
      issue list                     [--status S] [--project P] [--assignee me|claude] [--label L] [--open] [--limit N]
      issue show <id>
      issue create <title>           [--body T] [--status S] [--priority P] [--label L]... [--project P]
                                     [--cycle C] [--parent ID] [--due YYYY-MM-DD] [--estimate N] [--assignee me|claude]
      issue set <id>                 [--title T] and any option above except --body
      issue archive <id>
      save <url>                     save a web page to read
      articles                       what's saved to read
      today                          make or update today's note
      problems                       files that need fixing
      reindex                        rebuild the index from the vault
      backup                         copy Hub/ and local.sqlite

    Add --by claude to record a change as Claude's.
    """

func fail(_ message: String, _ code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

var words: [String] = [], options: [String: [String]] = [:]
let flags: Set = ["json", "open", "help"]
let known: Set = ["kind", "limit", "status", "project", "assignee", "label", "body", "priority", "cycle", "parent", "due", "estimate", "title", "by", "milestone"]
var input = Array(CommandLine.arguments.dropFirst()), literal = false
while !input.isEmpty {
    let word = input.removeFirst()
    if !literal, word == "--" { literal = true; continue }
    guard !literal, word.hasPrefix("--") else { words.append(word); continue }
    let name = String(word.dropFirst(2))
    if flags.contains(name) { options[name] = [""]; continue }
    guard known.contains(name) else { fail("unknown option \(word)\n\n\(usage)", 64) }
    guard !input.isEmpty else { fail("\(word) needs a value", 64) }
    options[name, default: []].append(input.removeFirst())
}
@MainActor func option(_ name: String) -> String? { options[name]?.last }
let json = options["json"] != nil, by = option("by") ?? "me", client = HubClient()

@MainActor func show<T: Encodable>(_ value: T, _ plain: () -> String) throws {
    if json {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        print(String(decoding: try encoder.encode(value), as: UTF8.self))
    } else { print(plain()) }
}
@MainActor func openIndex() throws -> HubIndex {
    guard FileManager.default.fileExists(atPath: HubPaths.index.path) else { fail("There’s no index yet. Run: hub reindex") }
    return try HubIndex(reading: HubPaths.index, vault: HubPaths.vault)
}
func line(_ i: Issue) -> String {
    "\(i.id.padding(toLength: 10, withPad: " ", startingAt: 0))\(i.status.padding(toLength: 13, withPad: " ", startingAt: 0))\(i.priority.name.padding(toLength: 13, withPad: " ", startingAt: 0))\(i.title)"
}
@MainActor func number(_ name: String) -> Double? {
    option(name).map { guard let n = Double($0), n >= 0, n.isFinite else { fail("--\(name) needs a number", 64) }; return n }
}
@MainActor func priority() -> Priority? { option("priority").map { guard let p = Priority(key: $0) else { fail("“\($0)” isn’t a priority", 64) }; return p } }
@MainActor func due() -> String? { option("due").map { guard $0.isEmpty || Day($0) != nil else { fail("--due needs a date like 2027-01-08", 64) }; return $0 } }
let limit = number("limit").map { Int(min($0, 1_000_000)) }

do {
    switch (words.first, words.dropFirst().first) {
    case ("status", _):
        struct Out: Encodable { var vault: String, support: String, helper: Bool, notes: Int, issues: Int }
        let counts = FileManager.default.fileExists(atPath: HubPaths.index.path) ? try openIndex().counts() : (0, 0)
        let out = Out(vault: HubPaths.vault.path, support: HubPaths.support.path, helper: client.isUp, notes: counts.0, issues: counts.1)
        try show(out) { "vault:   \(out.vault)\nsupport: \(out.support)\nhubd:    \(out.helper ? "running" : "not running")\nindex:   \(out.notes) notes, \(out.issues) issues" }

    case ("search", .some):
        let kinds = options["kind"]?.map { k in NoteKind(rawValue: k) ?? { fail("“\(k)” isn’t a kind. Use one of: \(NoteKind.allCases.map(\.rawValue).joined(separator: ", "))", 64) }() }
        let hits = try openIndex().search(words.dropFirst().joined(separator: " "), kinds: kinds, limit: limit ?? 20)
        try show(hits) { hits.map { "\($0.note.title)\n    \($0.note.path)" }.joined(separator: "\n") }

    case ("save", .some(let address)):
        guard case .article(let a) = try client.call(.saveArticle(url: address, by: by), timeout: 60) else { fail("hubd gave an answer that wasn’t expected") }
        try show(a) { "\(a.isNew ? "Saved" : "Already saved"): \(a.title)\n    \(a.path)" + (a.incomplete.map { "\n    Only partly: \($0)" } ?? "") }

    case ("articles", _):
        let list = try openIndex().articles()
        try show(list) { list.map { "\($0.status.rawValue.padding(toLength: 9, withPad: " ", startingAt: 0))\($0.title)" }.joined(separator: "\n") }

    case ("today", _):
        guard case .path(let path) = try client.call(.daily, timeout: 30) else { fail("hubd gave an answer that wasn’t expected") }
        try show(path) { path }

    case ("issue", "list"):
        let index = try openIndex(), workspace = try index.workspace()
        var list = try index.issues()
        if let s = option("status") { list.removeAll { $0.status.lowercased() != s.lowercased() } }
        if let s = option("project") { list.removeAll { $0.project?.lowercased() != s.lowercased() } }
        if let s = option("assignee") { list.removeAll { $0.assignee?.lowercased() != s.lowercased() } }
        for l in options["label"] ?? [] { list.removeAll { !$0.labels.contains { $0.lowercased() == l.lowercased() } } }
        if options["open"] != nil { list.removeAll { workspace.category($0.status).isClosed } }
        if let limit { list = Array(list.prefix(limit)) }
        try show(list) { list.map(line).joined(separator: "\n") }

    case ("issue", "show"):
        guard words.count == 3 else { fail(usage, 64) }
        let index = try openIndex()
        guard let issue = try index.issue(words[2]), let text = try index.text(issue.path) else { fail("There’s no issue \(words[2])") }
        struct Out: Encodable { var issue: Issue, body: String }
        try show(Out(issue: issue, body: MarkdownFile(text).body)) { text }

    case ("issue", "create"):
        guard words.count > 2 else { fail("The issue needs a title", 64) }
        var new = NewIssue(title: words.dropFirst(2).joined(separator: " "))
        new.body = option("body") ?? ""
        new.status = option("status")
        new.priority = priority() ?? .none
        new.labels = options["label"] ?? []
        (new.project, new.milestone, new.cycle, new.parent) = (option("project"), option("milestone"), option("cycle"), option("parent")?.uppercased())
        (new.due, new.estimate, new.assignee) = (due(), number("estimate"), option("assignee"))
        guard case .issue(let issue) = try client.call(.create(new, by: by)) else { fail("hubd gave an unexpected answer") }
        try show(issue) { "Created \(issue.id): \(issue.title)" }

    case ("issue", "set"):
        guard words.count == 3 else { fail(usage, 64) }
        let index = try openIndex()
        guard let issue = try index.issue(words[2]), let text = try index.text(issue.path) else { fail("There’s no issue \(words[2])") }
        var p: [String: PropertyValue?] = [:]
        for key in ["title", "status", "milestone", "assignee"] { if let v = option(key) { p[key] = .some(v.isEmpty ? .empty : .string(v)) } }
        for key in ["project", "cycle", "parent"] { if let v = option(key) { p[key] = .some(v.isEmpty ? .empty : .string(link(v))) } }
        if let v = priority() { p["priority"] = .some(.string(v.key)) }
        if let v = due() { p["due"] = .some(v.isEmpty ? .empty : .plain(v)) }
        if let v = number("estimate") { p["estimate"] = .some(.plain(v.short)) }
        if let v = options["label"] { p["labels"] = .some(.list(v.filter { !$0.isEmpty })) }
        guard !p.isEmpty else { fail("Nothing to change", 64) }
        guard case .edits(let results) = try client.call(.edit([Edit(path: issue.path, base: text, properties: p)], by: by)), let result = results.first else { fail("hubd gave an unexpected answer") }
        switch result {
        case .saved: try show(results) { "Saved \(issue.id)" }
        case .conflict(_, let copy): fail("\(issue.id) was changed elsewhere. Your version is in \(copy)", 2)
        case .failed(_, let reason): fail(reason)
        }

    case ("issue", "archive"):
        guard words.count == 3 else { fail(usage, 64) }
        guard let issue = try openIndex().issue(words[2]) else { fail("There’s no issue \(words[2])") }
        guard case .paths(let to) = try client.call(.archive([issue.path], by: by)) else { fail("hubd gave an unexpected answer") }
        try show(to) { "Moved to \(to[0])" }

    case ("problems", _):
        struct Out: Encodable { var path: String, reason: String }
        let list = try openIndex().problems().map { Out(path: $0.note.path, reason: $0.reason) }
        try show(list) { list.isEmpty ? "Nothing needs fixing" : list.map { "\($0.path)\n    \($0.reason)" }.joined(separator: "\n") }

    case ("reindex", _):
        let started = Date.now, count: Int
        if client.isUp {
            guard case .count(let n) = try client.call(.rebuild, timeout: 300) else { fail("hubd gave an unexpected answer") }
            count = n
        } else {
            try HubPaths.prepareSupport()
            count = try HubIndex(writing: HubPaths.index, vault: HubPaths.vault).rebuild()
        }
        try show(["notes": count]) { "Indexed \(count) notes in \(String(format: "%.2f", Date.now.timeIntervalSince(started))) s" }

    case ("backup", _):
        guard case .path(let path) = try client.call(.backup, timeout: 300) else { fail("hubd gave an unexpected answer") }
        try show(["path": path]) { path }

    default: fail(usage, options["help"] != nil ? 0 : 64)
    }
} catch { fail("\(error)") }
