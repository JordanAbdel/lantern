import Foundation

public enum HubPaths {
    private static func override(_ name: String) -> URL? {
        ProcessInfo.processInfo.environment[name].map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    /// The vault copy. The real vault stays out of the code until the user approves going live.
    public static let developmentVault = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: "Developer/HubData/ObsidianHub-copy", directoryHint: .isDirectory)

    /// The vault in use. `HUB_VAULT` points tests and measurements at another one. Otherwise it's the path in `vault.txt` in the support folder.
    public static let vault = override("HUB_VAULT") ?? chosen(support.appending(path: "vault.txt")) ?? developmentVault

    static func chosen(_ file: URL) -> URL? {
        guard let line = (try? String(contentsOf: file, encoding: .utf8))?.split(whereSeparator: \.isNewline).first.map({ $0.trimmingCharacters(in: .whitespaces) }), !line.isEmpty else { return nil }
        return URL(filePath: (line as NSString).expandingTildeInPath, directoryHint: .isDirectory)
    }

    /// Holds index.sqlite and local.sqlite. Never inside the vault.
    public static let support = override("HUB_SUPPORT") ?? URL.applicationSupportDirectory
        .appending(path: "Hub", directoryHint: .isDirectory)

    public static var index: URL { support.appending(path: "index.sqlite") }
    public static var local: URL { support.appending(path: "local.sqlite") }
    /// Exchange rates, so the launcher can convert money offline.
    public static var rates: URL { support.appending(path: "rates.json") }
    public static var socket: URL { support.appending(path: "hubd.sock") }
    public static var lock: URL { support.appending(path: "hubd.lock") }
    public static var backups: URL { support.appending(path: "Backups", directoryHint: .isDirectory) }
    public static var recovered: URL { support.appending(path: "Recovered", directoryHint: .isDirectory) }

    /// Creates the support folder, readable by this user only.
    public static func prepareSupport() throws {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: support.path)
    }

    public static let iCloudRoot = URL.libraryDirectory.appending(path: "Mobile Documents")

    /// True if the path leads into iCloud once symlinks are resolved, even if the file doesn't exist yet.
    /// The real vault lives there, and ~/Documents/ObsidianHub is a symlink to it.
    public static func isInICloud(_ url: URL, root: URL = iCloudRoot) -> Bool {
        resolvedComponents(url).starts(with: resolvedComponents(root))
    }

    /// Resolves the deepest part that exists, then adds the rest back. Foundation leaves symlinks
    /// unresolved when the last part is missing. Lowercased because the disk ignores case.
    private static func resolvedComponents(_ url: URL) -> [String] {
        var existing = url.standardizedFileURL
        var missing: [String] = []
        while existing.path != "/", !FileManager.default.fileExists(atPath: existing.path) {
            // A symlink whose target is missing: follow it by hand.
            if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: existing.path),
               missing.count < 256 {
                existing = URL(filePath: target, relativeTo: existing.deletingLastPathComponent()).standardizedFileURL
                missing.append("")
                continue
            }
            missing.append(existing.lastPathComponent)
            existing.deleteLastPathComponent()
        }
        let parts = existing.resolvingSymlinksInPath().pathComponents + missing.reversed().filter { !$0.isEmpty }
        return parts.map { $0.lowercased() }
    }

    /// Names in the archive, as if they were still in this folder. A new file mustn't take one, or it would inherit the links to the old.
    public static func archived(_ folder: String, vault: URL = HubPaths.vault) -> Set<String> {
        Set(((try? FileManager.default.contentsOfDirectory(atPath: vault.appending(path: "Hub/Archive").path)) ?? []).map { folder + $0 })
    }
}
