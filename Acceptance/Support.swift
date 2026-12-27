import Foundation
@testable import HubCore

/// A throwaway vault and support folder.
final class Sandbox {
    let base: URL, vault: URL, support: URL
    init() throws {
        base = URL(filePath: "/private/tmp/hub-test-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        vault = base.appending(path: "Vault", directoryHint: .isDirectory)
        support = base.appending(path: "Support", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: base) }

    func put(_ path: String, _ text: String) throws {
        let url = vault.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }
    func get(_ path: String) throws -> String { String(decoding: try Data(contentsOf: vault.appending(path: path)), as: UTF8.self) }
    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: vault.appending(path: path).path) }
    func list(_ folder: String) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: vault.appending(path: folder).path).sorted() }
}

let testVault = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Developer/HubData/TestVault")

/// Every Markdown file under a folder, hidden ones included.
func allMarkdown(_ root: URL) -> [URL] {
    FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }.filter { $0.pathExtension == "md" }
}

func issueText(_ id: String, _ title: String = "A title", extra: String = "", body: String = "\nLine one\n\nLine two\n\nLine three\n") -> String {
    "---\ntype: issue\nid: \(id)\ntitle: \(title)\nstatus: Todo\npriority: low\nlabels: [bug]\n\(extra)---\n\(body)"
}

/// The built products folder, where `hubd` and `hub` are.
let products: URL = {
    var url = Bundle(for: Sandbox.self).bundleURL
    while !FileManager.default.fileExists(atPath: url.appending(path: "hubd").path), url.path != "/" { url.deleteLastPathComponent() }
    return url
}()

func start(_ tool: String, _ arguments: [String] = [], _ box: Sandbox) throws -> (Process, Pipe) {
    let p = Process(), out = Pipe()
    p.executableURL = products.appending(path: tool)
    p.arguments = arguments
    p.environment = ["HUB_VAULT": box.vault.path, "HUB_SUPPORT": box.support.path, "HOME": NSHomeDirectory()]
    p.standardOutput = out
    p.standardError = out
    try p.run()
    return (p, out)
}

func hub(_ arguments: [String], _ box: Sandbox) throws -> (code: Int32, output: String) {
    let (p, out) = try start("hub", arguments, box)
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, String(decoding: data, as: UTF8.self))
}

func wait(_ seconds: Double = 5, every interval: UInt32 = 10_000, until done: () throws -> Bool) rethrows -> Bool {
    let end = Date.now + seconds
    while Date.now < end { if try done() { return true }; usleep(interval) }
    return try done()
}
