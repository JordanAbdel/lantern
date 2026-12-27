import Foundation
import HubCore

// Measures section 8 targets that need no window, on the vault in HUB_VAULT.
func p95(_ v: [Double]) -> Double { v.sorted()[Int(Double(v.count - 1) * 0.95)] }
func ms(_ body: () throws -> Void) rethrows -> Double {
    let t = ContinuousClock.now
    try body()
    let d = (ContinuousClock.now - t).components
    return Double(d.seconds) * 1000 + Double(d.attoseconds) / 1e15
}
func row(_ name: String, _ v: Double, _ target: Double) {
    print("\(name.padding(toLength: 44, withPad: " ", startingAt: 0))\(String(format: "%9.2f ms   target %6.0f ms   %@", v, target, v <= target ? "met" : "MISSED"))")
}

let base = URL(filePath: "/private/tmp/hubbench-\(getpid())", directoryHint: .isDirectory) // Short, because socket paths have a limit.
try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: base) }
let vault = HubPaths.vault
let index = try HubIndex(writing: base.appending(path: "index.sqlite"), vault: vault)
row("Full reindex, slowest of 3", try (0..<3).map { _ in try ms { try index.rebuild() } }.max()!, 15000)
let counts = try index.counts()
print("  \(counts.notes) notes, \(counts.issues) issues")

let words = ["camera", "lens volume", "render lighting", "zurich", "search index launcher", "project alpha", "hub-1234", "meeting", "keyboard shortcut", "daily review"]
let reader = try HubIndex(reading: base.appending(path: "index.sqlite"), vault: vault)
var typed: [Double] = []
for _ in 0..<5 { for w in words { for n in 1...w.count { typed.append(try ms { _ = try reader.search(String(w.prefix(n)), limit: 20) }) } } }
row("Typing to note results, p95 of \(typed.count)", p95(typed), 50)

// Launcher search, on the real apps and the three folders the launcher covers.
func memory() -> Double {
    var info = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
    return Double(info.phys_footprint) / 1_048_576
}
let home = FileManager.default.homeDirectoryForCurrentUser, before = memory()
var table = FileTable()
print("  first scan of Documents, Downloads and Desktop: \(String(format: "%.0f", ms { table = FileTable(scanning: ["Documents", "Downloads", "Desktop"].map { home.appending(path: $0) }) })) ms, \(table.count) names, \(String(format: "%.0f", memory() - before)) MB")
let apps = (try? String(contentsOf: home.appending(path: "Developer/HubData/search-apps.txt"), encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
let search = LauncherSearch(catalogue: LauncherCatalogue(apps: apps, notes: try reader.notes([.note, .project, .reading, .daily]), issues: try reader.issues(), vault: vault), files: table)
if CommandLine.arguments.contains("--loop") { print("looping"); fflush(stdout); let end = Date.now + 12; while Date.now < end { for q in ["ca", "se", "mee"] { _ = table.search(Matcher(q), limit: 200) } }; exit(0) }
var ranked: [Double] = []
for _ in 0..<5 { for w in words + ["visual studio", "final cut", "budget v16", "holiday master"] { for n in 1...w.count {
    ranked.append(ms { _ = search.ranked(String(w.prefix(n))) })
    if CommandLine.arguments.contains("--slow"), ranked.last! > 12 { print("    \(String(format: "%.1f", ranked.last!)) ms, of which files \(String(format: "%.1f", ms { _ = table.search(Matcher(String(w.prefix(n))), limit: 200) })): “\(w.prefix(n))”") }
} } }
// Apps and issues arrive together with files, so this one search has to meet the tighter target.
row("Launcher: apps, issues and files together, p95 of \(ranked.count)", p95(ranked), 16)

// A clone of the vault, so the original never changes.
let clone = base.appending(path: "Vault", directoryHint: .isDirectory)
try FileManager.default.copyItem(at: vault, to: clone)
let support = base.appending(path: "Support", directoryHint: .isDirectory)
let daemon = try Daemon(vault: clone, support: support)
try daemon.start()
let live = try HubIndex(reading: support.appending(path: "index.sqlite"), vault: clone)
let sample = try live.notes([.note]).prefix(4000).enumerated().filter { $0.offset % 100 == 0 }.map(\.element.path)
var outside: [Double] = []
for (n, path) in sample.enumerated() {
    // Obsidian saves by writing straight to the file.
    try Data("# Edited\n\nuniqueword\(n)x\n".utf8).write(to: clone.appending(path: path))
    outside.append(try ms { while try live.search("uniqueword\(n)x").isEmpty { usleep(5000) } })
}
row("Outside edit showing in the index, p95 of \(outside.count)", p95(outside), 1000)

let issues = try live.issues()
var saves: [Double] = []
for issue in issues.prefix(100) {
    let edit = Edit(path: issue.path, base: try live.text(issue.path)!, properties: ["priority": .string("urgent")])
    saves.append(try ms { _ = try HubClient(support.appending(path: "hubd.sock")).call(.edit([edit], by: "me")) })
}
print("  saving one property to disk through hubd: p95 \(String(format: "%.1f", p95(saves))) ms")
let many = try issues.suffix(500).map { Edit(path: $0.path, base: try live.text($0.path)!, properties: ["status": .string("Todo")]) }
print("  changing 500 issues together: \(String(format: "%.0f", try ms { _ = try HubClient(support.appending(path: "hubd.sock")).call(.edit(many, by: "me")) })) ms")
fflush(stdout)
FileHandle.standardError.write(Data("-- measurements finished, cleaning up --\n".utf8))
