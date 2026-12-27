import Darwin
import Foundation
import os

public enum VaultError: Error, Equatable, CustomStringConvertible {
    case outsideHub(String)
    case exists(String)
    case missing(String)
    case notDownloaded(String)
    case changed(String)
    case notText(String)
    case realVault(String)
    case system(String, Int32)

    public var description: String {
        switch self {
        case .outsideHub(let p): "Refused: “\(p)” is outside the Hub folder"
        case .exists(let p): "“\(p)” already exists"
        case .missing(let p): "“\(p)” was moved or deleted"
        case .notDownloaded(let p): "“\(p)” is still downloading from iCloud"
        case .changed(let p): "“\(p)” changed while it was being saved"
        case .notText(let p): "“\(p)” isn't readable as text"
        case .realVault(let p): "Refused: “\(p)” is in iCloud, and the real vault hasn't been approved yet"
        case .system(let what, let code): "\(what): \(String(cString: strerror(code)))"
        }
    }
}

/// The only code that changes files in the vault. Every path is checked before each write.
public struct VaultWriter: Sendable {
    public let vault: URL
    private let vaultPath: String
    private var hubPath: String { vaultPath + "/Hub" }

    public init(vault: URL) throws {
        guard let real = Self.realPath(vault.path) else { throw VaultError.missing(vault.path) }
        guard !HubPaths.isInICloud(vault) else { throw VaultError.realVault(vault.path) }
        self.vault = URL(filePath: real, directoryHint: .isDirectory)
        vaultPath = real
        if mkdir(real + "/Hub", 0o755) != 0, errno != EEXIST { throw VaultError.system("Couldn't create Hub", errno) }
        guard Self.realPath(real + "/Hub") == real + "/Hub" else { throw VaultError.outsideHub("Hub") }
    }

    static func realPath(_ path: String) -> String? {
        guard let p = realpath(path, nil) else { return nil }
        defer { free(p) }
        return String(cString: p)
    }

    /// Turns a path relative to the vault into a real one, or refuses it.
    func check(_ path: String) throws -> String {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.contains("\0"), parts.count > 1, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              Self.realPath(hubPath) == hubPath else { throw VaultError.outsideHub(path) }
        let full = vaultPath + "/" + path
        var info = stat()
        if lstat(full, &info) == 0, info.st_mode & S_IFMT == S_IFLNK { throw VaultError.outsideHub(path) }
        // Resolve the deepest folder that exists. What's below it doesn't exist, so it can't be a link.
        var folder = (full as NSString).deletingLastPathComponent
        while lstat(folder, &info) != 0 { folder = (folder as NSString).deletingLastPathComponent }
        guard let real = Self.realPath(folder), real == hubPath || real.hasPrefix(hubPath + "/") else {
            throw VaultError.outsideHub(path)
        }
        return real + full.dropFirst(folder.count)
    }

    public func read(_ path: String) throws -> Data { try Self.read(vaultPath + "/" + path, name: path) }

    /// Only iCloud can really set a file aside, so tests name the files to treat that way.
    static let pretendDataless = OSAllocatedUnfairLock(initialState: Set<String>())

    /// Where replaced files wait, in case another app still had one open and was part-way through saving.
    public var limbo: URL?
    private let waiting = OSAllocatedUnfairLock(initialState: [String: String]())

    /// Checks replaced files that have waited long enough. Returns text that arrived after the swap, with the path it was meant for.
    public func lateWrites(olderThan seconds: Double = 5, now: Date = .now) -> [(path: String, text: Data)] {
        guard let limbo else { return [] }
        var out: [(String, Data)] = []
        for (name, path) in waiting.withLock({ $0 }) {
            let url = limbo.appending(path: name)
            var info = stat()
            guard lstat(url.path, &info) == 0 else { waiting.withLock { $0[name] = nil }; continue }
            guard now.timeIntervalSince1970 - Double(info.st_ctimespec.tv_sec) >= seconds, let data = try? Data(contentsOf: url) else { continue }
            if name.hasPrefix(contentHash(data)) { unlink(url.path) } else { out.append((path, data)) }
        }
        return out
    }
    /// Forgets a late write once it has been saved somewhere.
    func settle(_ path: String, _ text: Data) {
        for (name, p) in waiting.withLock({ $0 }) where p == path {
            guard let limbo, (try? Data(contentsOf: limbo.appending(path: name))) == text else { continue }
            unlink(limbo.appending(path: name).path)
            waiting.withLock { $0[name] = nil }
        }
    }
    private func retire(_ temporary: String, _ path: String, _ data: Data) {
        let name = contentHash(data) + "-" + UUID().uuidString
        guard let limbo, rename(temporary, limbo.appending(path: name).path) == 0 else { unlink(temporary); return }
        waiting.withLock { $0[name] = path }
    }

    static func read(_ full: String, name: String) throws -> Data {
        var info = stat()
        guard lstat(full, &info) == 0 else { throw VaultError.missing(name) }
        if info.st_flags & UInt32(SF_DATALESS) != 0 || pretendDataless.withLock({ $0.contains(full) }) {
            try? FileManager.default.startDownloadingUbiquitousItem(at: URL(filePath: full))
            throw VaultError.notDownloaded(name)
        }
        return try Data(contentsOf: URL(filePath: full))
    }

    /// Creates a file. Fails if one is already there.
    public func create(_ path: String, _ text: String) throws {
        let target = try check(path)
        try FileManager.default.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let temporary = try writeTemporary(beside: target, Data(text.utf8), mode: 0o644)
        guard renamex_np(temporary, target, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            unlink(temporary)
            throw code == EEXIST ? VaultError.exists(path) : VaultError.system("Couldn't create \(path)", code)
        }
    }

    /// Replaces a file in one step, only if it still holds `expecting`.
    public func replace(_ path: String, with text: String, expecting: Data) throws {
        let target = try check(path)
        var info = stat()
        guard lstat(target, &info) == 0 else { throw VaultError.missing(path) }
        guard access(target, W_OK) == 0 else { throw VaultError.system("Couldn't save \(path)", errno) }
        let temporary = try writeTemporary(beside: target, Data(text.utf8), mode: info.st_mode & 0o777)
        // Finder tags and the creation date belong to the note, not to this copy of it.
        copyfile(target, temporary, nil, copyfile_flags_t(COPYFILE_XATTR | COPYFILE_ACL))
        var born = info.st_birthtimespec, list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        setattrlist(temporary, &list, &born, MemoryLayout<timespec>.size, 0)
        // Swap rather than overwrite, so a change landing at this very moment can be put back.
        guard renamex_np(temporary, target, UInt32(RENAME_SWAP)) == 0 else {
            let code = errno
            unlink(temporary)
            throw code == ENOENT ? VaultError.missing(path) : VaultError.system("Couldn't save \(path)", code)
        }
        guard let old = try? Data(contentsOf: URL(filePath: temporary)), old == expecting else {
            // Put the outside version back. If yet another save landed on ours meanwhile, that one is newer, so swap again.
            var under = Data(text.utf8)
            for _ in 0..<10 {
                let top = try? Data(contentsOf: URL(filePath: temporary))
                guard renamex_np(temporary, target, UInt32(RENAME_SWAP)) == 0 else { throw VaultError.system("Couldn't restore \(path)", errno) }
                if (try? Data(contentsOf: URL(filePath: temporary))) == under { break }
                under = top ?? Data()
            }
            retire(temporary, path, under)
            throw VaultError.changed(path)
        }
        retire(temporary, path, expecting)
    }

    /// Hub's version of delete. Returns where the file went.
    public func archive(_ path: String) throws -> String {
        let name = (path as NSString).lastPathComponent as NSString
        for n in 1...1000 {
            let suffix = n == 1 ? "" : " \(n)"
            let target = "Hub/Archive/\(name.deletingPathExtension)\(suffix).\(name.pathExtension)"
            do { try move(path, to: target); return target } catch VaultError.exists { continue }
        }
        throw VaultError.exists(path)
    }

    /// Moves a file within Hub without replacing anything.
    public func move(_ path: String, to destination: String) throws {
        let from = try check(path), to = try check(destination)
        try FileManager.default.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        guard renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 else {
            throw switch errno {
            case EEXIST: VaultError.exists(destination)
            case ENOENT: VaultError.missing(path)
            default: VaultError.system("Couldn't move \(path)", errno)
            }
        }
    }

    /// Adds one line to an append-only file.
    public func append(_ path: String, line: String) throws {
        let target = try check(path)
        try FileManager.default.createDirectory(atPath: (target as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let file = open(target, O_RDWR | O_CREAT | O_APPEND | O_NOFOLLOW, 0o644)
        guard file >= 0 else { throw VaultError.system("Couldn't open \(path)", errno) }
        defer { close(file) }
        // If the last write was cut short, start on a new line so only that entry is lost.
        var last: UInt8 = 0x0A
        let size = lseek(file, 0, SEEK_END)
        if size > 0 { pread(file, &last, 1, size - 1) }
        try Self.writeAll(file, Data(((last == 0x0A ? "" : "\n") + line + "\n").utf8), path)
    }

    static let temporaryPrefix = ".hub-tmp-"

    private func writeTemporary(beside target: String, _ data: Data, mode: mode_t) throws -> String {
        let path = (target as NSString).deletingLastPathComponent + "/\(Self.temporaryPrefix)\(UUID().uuidString)"
        let file = open(path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode)
        guard file >= 0 else { throw VaultError.system("Couldn't write a temporary file", errno) }
        defer { close(file) }
        do {
            try Self.writeAll(file, data, path)
            guard fchmod(file, mode) == 0, fsync(file) == 0 else { throw VaultError.system("Couldn't write a temporary file", errno) }
        } catch {
            unlink(path)
            throw error
        }
        return path
    }

    private static func writeAll(_ file: Int32, _ data: Data, _ name: String) throws {
        try data.withUnsafeBytes { buffer in
            var done = 0
            while done < buffer.count {
                let n = Darwin.write(file, buffer.baseAddress! + done, buffer.count - done)
                if n < 0 {
                    if errno == EINTR { continue }
                    throw VaultError.system("Couldn't write \(name)", errno)
                }
                done += n
            }
        }
    }

    /// Moves half-finished writes from an earlier crash out of the vault. Never deletes them:
    /// one could hold an Obsidian edit that landed in the same instant.
    @discardableResult
    public func recoverTemporaries(into folder: URL) throws -> Int {
        guard let walk = FileManager.default.enumerator(at: URL(filePath: hubPath), includingPropertiesForKeys: nil) else { return 0 }
        let found = walk.compactMap { $0 as? URL }.filter { $0.lastPathComponent.hasPrefix(Self.temporaryPrefix) }
        guard !found.isEmpty else { return 0 }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in found { try FileManager.default.moveItem(at: file, to: folder.appending(path: String(file.lastPathComponent.dropFirst()))) }
        return found.count
    }

    /// Copies the whole Hub folder to `folder`, named by time.
    @discardableResult
    public func backup(into folder: URL, now: Date = .now) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "Hub \(Stamp.file(now, seconds: true))"
        var target = folder.appending(path: name, directoryHint: .isDirectory), n = 2
        while FileManager.default.fileExists(atPath: target.path) { target = folder.appending(path: "\(name) (\(n))", directoryHint: .isDirectory); n += 1 }
        try FileManager.default.copyItem(at: URL(filePath: hubPath), to: target)
        return target
    }
}

public enum Stamp {
    private static func parts(_ date: Date) -> DateComponents {
        Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
    }
    /// 2026-12-27T20:15:00+11:00
    public static func iso(_ date: Date = .now) -> String {
        date.ISO8601Format(.iso8601(timeZone: .current).year().month().day().time(includingFractionalSeconds: false).timeZone(separator: .colon))
    }
    public static func date(_ s: String) -> Date? { try? Date(s, strategy: .iso8601) }
    /// 2026-12-27
    public static func day(_ date: Date = .now) -> String {
        let p = parts(date)
        return String(format: "%04d-%02d-%02d", p.year!, p.month!, p.day!)
    }
    /// 2026-12-27 2015
    public static func file(_ date: Date = .now, seconds: Bool = false) -> String {
        let p = parts(date)
        return day(date) + String(format: " %02d%02d", p.hour!, p.minute!) + (seconds ? String(format: "%02d", p.second!) : "")
    }
}
