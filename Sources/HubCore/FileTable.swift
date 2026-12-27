import Foundation

/// Every file and folder name in the chosen locations, packed so that a third of a million fit in about 40 MB.
/// Spotlight takes 55 to 560 ms for the same search on this Mac, too slow for the 50 ms target.
public final class FileTable: @unchecked Sendable {
    public struct Hit: Sendable { public let path: String, name: String, isFolder: Bool, score: Double }

    private struct Entry { var letters: UInt64, name: UInt32, fold: UInt32, folder: UInt32, nameLength: UInt16, foldLength: UInt16, isFolder: Bool, worth: Int8 }
    // Room for four million names of up to 128 bytes on average. Anything past that is left out rather than failing.
    private let entries = Packed<Entry>(capacity: 1 << 22), names = Packed<UInt8>(capacity: 1 << 29), folds = Packed<UInt8>(capacity: 1 << 29), starts = Packed<UInt64>(capacity: 1 << 23)
    private var folders: [String] = [], folderFolds: [UInt8] = [], folderEnds: [Int] = [], folderDepths: [UInt8] = []
    public var count: Int { entries.count }

    static let skipped: Set = ["node_modules", "DerivedData", "build", "venv", "__pycache__", "Pods", "site-packages"]
    static let bundles: Set = ["app", "xcodeproj", "xcworkspace", "framework", "bundle", "fcpbundle", "logicx", "photoslibrary", "imovielibrary", "xcassets", "playground", "rtfd", "pages", "key", "numbers"]
    // Files a program made for itself. Still found, but ranked below the user's own.
    static let clutter: Set = ["meta", "obj", "o", "d", "bin", "h", "c", "cs", "pyc", "map", "gz", "lock", "class", "hpp", "cpp", "s", "a", "cmake", "in", "uasset"]

    // What people open by hand comes before what programs read.
    static let documents: Set = ["pdf", "doc", "docx", "pages", "xls", "xlsx", "numbers", "csv", "ppt", "pptx", "key", "md", "txt", "rtf", "mov", "mp4", "m4v", "mp3", "wav", "aif", "m4a", "blend", "fcpbundle", "logicx",
                                 "psd", "acorn", "ai", "epub", "aup3", "rbxl", "skp", "app", "dmg"]
    static let data: Set = ["json", "xml", "yaml", "yml", "toml", "js", "ts", "tsx", "css", "log", "sh", "plist", "strings"]

    /// True for a folder the table never looks in.
    public static func skips(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0.hasPrefix(".") || skipped.contains(String($0)) || bundles.contains(($0 as NSString).pathExtension.lowercased()) }
    }

    public init() {}
    /// Reads folders from disk. Names starting with a dot, and what's inside packages, are left out.
    public init(scanning roots: [URL], excluding: [String] = [], cancelled: () -> Bool = { false }) {
        for root in roots { scan(root.path, excluding: Set(excluding), cancelled: cancelled) }
    }
    public init(paths: [String], home: String) {
        let all = Set(paths)
        let parents = Set(paths.map { ($0 as NSString).deletingLastPathComponent })
        var ids: [String: UInt32] = [:]
        for path in all.sorted() {
            let folder = (path as NSString).deletingLastPathComponent
            let id = ids[folder] ?? add(folder: folder)
            ids[folder] = id
            add((path as NSString).lastPathComponent, in: id, isFolder: parents.contains(path))
        }
    }

    private func scan(_ root: String, excluding: Set<String>, cancelled: () -> Bool) {
        var waiting = [root]
        while let folder = waiting.popLast() {
            if cancelled() { return }
            guard !excluding.contains(folder), let dir = opendir(folder) else { continue }
            defer { closedir(dir) }
            var id: UInt32?
            while let e = readdir(dir) {
                let type = e.pointee.d_type
                guard e.pointee.d_name.0 != 46, type == DT_REG || type == DT_DIR else { continue }
                let name = withUnsafePointer(to: &e.pointee.d_name) { $0.withMemoryRebound(to: CChar.self, capacity: Int(e.pointee.d_namlen) + 1) { String(cString: $0) } }
                if type == DT_DIR, Self.skipped.contains(name) { continue }
                if id == nil { id = add(folder: folder) }
                add(name, in: id!, isFolder: type == DT_DIR)
                if type == DT_DIR, !Self.bundles.contains((name as NSString).pathExtension.lowercased()) { waiting.append(folder + "/" + name) }
            }
        }
    }

    private func add(folder: String) -> UInt32 {
        folders.append(folder)
        folderFolds += FoldedName(folder.replacingOccurrences(of: NSHomeDirectory(), with: "")).bytes
        folderEnds.append(folderFolds.count)
        folderDepths.append(UInt8(min(255, folder.utf8.count { $0 == 47 })))
        return UInt32(folders.count - 1)
    }

    private func add(_ name: String, in folder: UInt32, isFolder: Bool) {
        guard !entries.isNearlyFull, !names.isNearlyFull, !folds.isNearlyFull else { return }
        let fold = FoldedName(name)
        let ext = name.split(separator: ".").last.map { $0.lowercased() } ?? ""
        entries.append(Entry(letters: Matcher.letters(fold.bytes), name: UInt32(names.count), fold: UInt32(folds.count), folder: folder, nameLength: UInt16(name.utf8.count), foldLength: UInt16(fold.bytes.count),
                             isFolder: isFolder, worth: isFolder ? 15 : Self.documents.contains(ext) ? 30 : Self.data.contains(ext) ? -30 : Self.clutter.contains(ext) ? -60 : 0))
        for b in name.utf8 { names.append(b) }
        for (n, s) in fold.starts.enumerated() {
            let bit = folds.count + n
            if bit / 64 >= starts.count { starts.append(0) }
            if s { starts[bit / 64] |= 1 << UInt64(bit % 64) }
        }
        for b in fold.bytes { folds.append(b) }
    }

    /// Re-reads the folders that changed and returns a new table, so searches never see one half made.
    public func updating(_ changed: Set<String>, roots: [URL], excluding: [String] = []) -> FileTable {
        // The folders inside a changed one may have moved too, so everything beneath it is read again.
        let tops = changed.filter { c in !changed.contains { $0 != c && c.hasPrefix($0 + "/") } }
        let next = FileTable()
        var ids: [UInt32?] = Array(repeating: nil, count: folders.count)
        let keep = folders.map { f in !tops.contains { f == $0 || f.hasPrefix($0 + "/") } }
        for e in entries.all where keep[Int(e.folder)] {
            let f = Int(e.folder)
            if ids[f] == nil { ids[f] = next.add(folder: folders[f]) }
            next.add(name(e), in: ids[f]!, isFolder: e.isFolder)
        }
        // A change can be deep inside a folder that the first scan never entered.
        func isLeftOut(_ top: String, _ root: String) -> Bool {
            excluding.contains { top == $0 || top.hasPrefix($0 + "/") } || top.dropFirst(root.count).split(separator: "/").contains {
                $0.hasPrefix(".") || Self.skipped.contains(String($0)) || Self.bundles.contains((String($0) as NSString).pathExtension.lowercased())
            }
        }
        for top in tops where roots.contains(where: { (top == $0.path || top.hasPrefix($0.path + "/")) && !isLeftOut(top, $0.path) }) { next.scan(top, excluding: Set(excluding), cancelled: { false }) }
        return next
    }

    private func name(_ e: Entry) -> String { String(decoding: names.all[Int(e.name)..<Int(e.name) + Int(e.nameLength)], as: UTF8.self) }

    public func search(_ m: Matcher, limit: Int) -> [Hit] { m.using { search($0, limit) } }

    private func search(_ m: MatchView, _ limit: Int) -> [Hit] {
        // One letter matches nearly everything, so it's only used for apps and commands.
        guard m.compact.count >= 2, !entries.isEmpty else { return [] }
        let several = m.tokens.count > 1
        var masks: [UInt64] = []
        if several {
            masks = Array(repeating: 0, count: folders.count)
            folderFolds.withUnsafeBufferPointer { all in
                for f in folders.indices {
                    let part = UnsafeBufferPointer(rebasing: all[(f == 0 ? 0 : folderEnds[f - 1])..<folderEnds[f]])
                    masks[f] = m.mask(part)
                }
            }
        }
        // Copied out so that the cores don't share anything that is counted.
        let parts = 24, size = entries.count / parts + 1
        defer { withExtendedLifetime(self) {} }
        let found = Collector()
        masks.withUnsafeBufferPointer { masks in folderDepths.withUnsafeBufferPointer { depths in
            nonisolated(unsafe) let (entries, folds, starts, masks, depths) = (entries.all, folds.all, starts.all, masks, depths)
            DispatchQueue.concurrentPerform(iterations: parts) { part in
                // Start from the weakest score that could still make the list, going by the parts already done.
                var best: [(Double, Int)] = [], floor = found.floor
                best.reserveCapacity(limit * 4)
                func trim() {
                    guard best.count > limit else { return }
                    best.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
                    best.removeLast(best.count - limit)
                    floor = max(floor, best.last!.0.nextDown)
                }
                for i in min(part * size, entries.count)..<min((part + 1) * size, entries.count) {
                    let e = entries[i], base = Int(e.fold), mask = several ? masks[Int(e.folder)] : 0
                    guard m.isPossible(e.letters, contextMask: mask) else { continue }
                    let bytes = UnsafeBufferPointer(rebasing: folds[base..<base + Int(e.foldLength)])
                    let isStart = { (n: Int) in starts[(base + n) / 64] & (1 << UInt64((base + n) % 64)) != 0 }
                    var score = m.score(bytes, isStart, contextMask: mask, typos: false)
                    // "plan" should find "plan.md" as if the name were an exact match.
                    if score > 0, score < 1000, !e.isFolder, bytes.count > m.whole.count, bytes[m.whole.count] == 46, bytes.starts(with: m.whole) { score = 980 }
                    guard score > 0 else { continue }
                    score += Double(e.worth) - Double(depths[Int(e.folder)]) * 3
                    guard score > floor else { continue }
                    best.append((score, i))
                    if best.count >= limit * 4 { trim() }
                }
                trim()
                found.add(best, floor)
            }
        } }
        return found.items.sorted { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }.prefix(limit).map { score, i in
            let e = entries[i], n = name(e)
            return Hit(path: folders[Int(e.folder)] + "/" + n, name: n, isFolder: e.isFolder, score: score)
        }
    }

    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var items: [(Double, Int)] = []
        private var lowest = 0.0
        var floor: Double { lock.withLock { lowest } }
        func add(_ more: [(Double, Int)], _ floor: Double) { lock.withLock { items += more; lowest = max(lowest, floor) } }
    }
}

/// A list that grows in place. It takes address space for the most it could hold, and macOS only supplies the pages that are used.
/// An ordinary array leaves its earlier, smaller copies behind as it grows, which came to 60 MB here.
private final class Packed<T: BitwiseCopyable> {
    private let base: UnsafeMutablePointer<T>, capacity: Int, length: Int
    private(set) var count = 0
    init(capacity: Int) {
        self.capacity = capacity
        length = capacity * MemoryLayout<T>.stride
        let room = mmap(nil, length, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0)
        guard let room, room != MAP_FAILED else { fatalError("Out of address space") }
        base = room.bindMemory(to: T.self, capacity: capacity)
    }
    deinit { munmap(base, length) }
    /// False once full, which takes millions of files.
    var isNearlyFull: Bool { count > capacity - 4096 }
    func append(_ item: T) { precondition(count < capacity); base[count] = item; count += 1 }
    subscript(_ n: Int) -> T { get { base[n] } set { base[n] = newValue } }
    var isEmpty: Bool { count == 0 }
    var all: UnsafeBufferPointer<T> { UnsafeBufferPointer(start: base, count: count) }
}
