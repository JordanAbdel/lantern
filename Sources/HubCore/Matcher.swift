import Foundation

/// Lower-cased, accent-free UTF-8, plus where each word starts ("CleanShot X" has three).
public struct FoldedName: Sendable {
    public var bytes: [UInt8] = []
    public var starts: [Bool] = []

    public init(_ text: String) {
        bytes.reserveCapacity(text.utf8.count)
        starts.reserveCapacity(text.utf8.count)
        var previous: UInt8 = 32
        let utf8 = Array(text.utf8)
        if utf8.allSatisfy({ $0 < 0x80 }) {
            for (i, c) in utf8.enumerated() {
                let next = i + 1 < utf8.count ? utf8[i + 1] : 32
                add(c | (Self.isUpper(c) ? 32 : 0), start: Self.isStart(previous, c, next))
                previous = c
            }
        } else {
            for character in text {
                let isWord = character.isLetter || character.isNumber
                let ascii = character.asciiValue
                let start = ascii.map { Self.isStart(previous, $0, 32) } ?? (isWord && !Self.isWord(previous))
                for (n, b) in String(character).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).utf8.enumerated() { add(b, start: start && n == 0) }
                previous = ascii ?? (isWord ? 0x7A : 32)
            }
        }
    }
    private mutating func add(_ b: UInt8, start: Bool) { bytes.append(b); starts.append(start) }
    static func isUpper(_ c: UInt8) -> Bool { c >= 65 && c <= 90 }
    static func isDigit(_ c: UInt8) -> Bool { c >= 48 && c <= 57 }
    static func isWord(_ c: UInt8) -> Bool { isUpper(c) || isDigit(c) || (c >= 97 && c <= 122) || c >= 0x80 }
    private static func isStart(_ p: UInt8, _ c: UInt8, _ n: UInt8) -> Bool {
        guard isWord(c) else { return false }
        if !isWord(p) || isDigit(p) != isDigit(c) { return true }
        // cleanShot, and the S in OBSStudio
        return isUpper(c) && (!isUpper(p) || (n >= 97 && n <= 122))
    }
}

/// What the user typed, prepared once and then compared with every name.
public struct Matcher: Sendable {
    typealias Bytes = UnsafeBufferPointer<UInt8>
    let view: MatchView
    private let store: Store
    public let words: [String]
    public var isEmpty: Bool { view.compact.isEmpty }

    public init(_ query: String) {
        let words = FoldedName(query).bytes.split(separator: 32).map(Array.init)
        let store = Store()
        view = MatchView(whole: store.keep(Array(words.joined(separator: [32]))), compact: store.keep(words.flatMap(\.self).filter(FoldedName.isWord)),
                    tokens: store.keep(words.map { Token(bytes: store.keep($0), letters: Self.letters($0)) }))
        self.store = store
        self.words = words.map { String(decoding: $0, as: UTF8.self) }
    }

    /// Holds the query outside Swift's arrays. Counting references to those from every core at once took most of the search time.
    private final class Store: @unchecked Sendable {
        private var kept: [UnsafeMutableRawPointer] = []
        func keep<T: BitwiseCopyable>(_ items: [T]) -> UnsafeBufferPointer<T> {
            let room = UnsafeMutableBufferPointer<T>.allocate(capacity: items.count)
            _ = room.initialize(from: items)
            if let base = room.baseAddress { kept.append(UnsafeMutableRawPointer(base)) }
            return UnsafeBufferPointer(room)
        }
        deinit { for p in kept { p.deallocate() } }
    }

    struct Token: BitwiseCopyable { let bytes: Bytes, letters: UInt64 }

    /// One bit for each letter and digit present, so names that can't match are passed over quickly.
    static func letters(_ bytes: [UInt8]) -> UInt64 {
        bytes.reduce(0) { $0 | ($1 >= 97 && $1 <= 122 ? 1 << UInt64($1 - 97) : FoldedName.isDigit($1) ? 1 << UInt64($1 - 22) : 0) }
    }

    static func find(_ needle: Bytes, in hay: Bytes, from: Int = 0) -> Int? {
        guard from + needle.count <= hay.count, let base = hay.baseAddress, let want = needle.baseAddress else { return nil }
        guard let p = memmem(base + from, hay.count - from, want, needle.count) else { return nil }
        return UnsafeRawPointer(p) - UnsafeRawPointer(base)
    }

    public func score(_ name: FoldedName, context: FoldedName? = nil, typos: Bool = true) -> Double {
        withExtendedLifetime(store) {
            var mask: UInt64 = 0
            if let context, view.tokens.count > 1 { mask = context.bytes.withUnsafeBufferPointer(view.mask) }
            return name.bytes.withUnsafeBufferPointer { b in name.starts.withUnsafeBufferPointer { s in view.score(b, { s[$0] }, contextMask: mask, typos: typos) } }
        }
    }
    func using<T>(_ body: (MatchView) -> T) -> T { withExtendedLifetime(store) { body(view) } }
}

/// The matching itself. Only valid while its `Matcher` is alive, so reach it through `Matcher.using`.
struct MatchView: @unchecked Sendable {
    typealias Bytes = Matcher.Bytes
    let whole: Bytes, compact: Bytes, tokens: UnsafeBufferPointer<Matcher.Token>

    /// Which words appear in a folder or project name.
    func mask(_ context: Bytes) -> UInt64 {
        var out: UInt64 = 0
        for n in 0..<min(64, tokens.count) where Matcher.find(tokens[n].bytes, in: context) != nil { out |= 1 << UInt64(n) }
        return out
    }

    /// Every way of matching needs each word's letters in the name, or that word in the folder.
    func isPossible(_ letters: UInt64, contextMask: UInt64) -> Bool {
        for n in tokens.indices where tokens[n].letters & ~letters != 0 { if n >= 64 || contextMask & (1 << UInt64(n)) == 0 { return false } }
        return true
    }

    /// 0 means no match. `inContext[i]` says token i was found in the item's folder or project.
    /// `typos` also allows slips and loose letter matches, which only suit short lists.
    func score(_ name: Bytes, _ isStart: (Int) -> Bool, contextMask: UInt64 = 0, typos: Bool) -> Double {
        guard !whole.isEmpty, !name.isEmpty else { return 0 }
        // Longer names are slightly less likely to be what was meant.
        let extra = Double(max(0, name.count - whole.count))
        let length = min(80, extra * 1.5)
        var at = Matcher.find(whole, in: name)
        if at == 0 { return name.count == whole.count ? 1000 : 900 - length }
        while let i = at { if isStart(i) { return 800 - length }; at = Matcher.find(whole, in: name, from: i + 1) }
        if !compact.isEmpty, let n = compactPrefix(name) {
            if n == name.count { return 960 }
            // One word that runs over a break and stops mid-word ("blendr" in "blender-run") is a weak match.
            return (tokens.count > 1 || isStart(n) || !FoldedName.isWord(name[n]) ? 860 : 480) - length
        }

        var inName = 0, atStart = 0, missing = false
        for (n, token) in tokens.enumerated() {
            var found = false, start = false, from = 0
            while let i = Matcher.find(token.bytes, in: name, from: from) {
                found = true
                if isStart(i) { start = true; break }
                from = i + 1
            }
            if found { inName += 1; if start { atStart += 1 } } else if n >= 64 || contextMask & (1 << UInt64(n)) == 0 { missing = true }
        }
        if !missing, inName > 0 {
            if atStart == tokens.count { return 750 - length }
            if inName == tokens.count { return (tokens.count == 1 ? 600 : 620) - length }
            return 560 + 60 * Double(atStart) / Double(tokens.count) - length
        }
        if compact.count >= 2, let skipped = initials(name, isStart), skipped <= 1 { return 780 - Double(skipped) * 25 - length }
        guard typos else { return 0 }
        if let slips = slips(name, isStart) { return 500 - Double(slips) * 40 - length }
        if compact.count >= 2, let spread = looseSpan(name, isStart) { return max(20, 220 - Double(spread) * 6 - length) }
        return 0
    }

    /// "roblox studio" matches "RobloxStudio", and "hub 12" matches "HUB-12".
    private func compactPrefix(_ name: Bytes) -> Int? {
        var i = 0
        for (n, c) in name.enumerated() where FoldedName.isWord(c) {
            if i == compact.count { return n }
            if c != compact[i] { return nil }
            i += 1
        }
        return i == compact.count ? name.count : nil
    }

    /// Letters taken from the start of words in order: "vsc", or "gdocs" for Google Docs. Returns how many words were passed over.
    private func initials(_ name: Bytes, _ isStart: (Int) -> Bool) -> Int? {
        guard let s = (0..<name.count).first(where: isStart), name[s] == compact[0] else { return nil }
        return withUnsafeTemporaryAllocation(of: Int.self, capacity: 12) { room in
            var count = 0
            for i in 0..<name.count where isStart(i) { room[count] = i; count += 1; if count == 12 { break } }
            return count > 1 ? initials(name, UnsafeBufferPointer(rebasing: room[..<count])) : nil
        }
    }

    private func initials(_ name: Bytes, _ words: UnsafeBufferPointer<Int>) -> Int? {
        take(0, 0, 0, name, words)
    }
    private func take(_ q: Int, _ w: Int, _ passed: Int, _ name: Bytes, _ words: UnsafeBufferPointer<Int>) -> Int? {
        if q == compact.count { return 0 }
        guard w < words.count else { return nil }
        var best: Int?
        var n = 0
        let end = w + 1 < words.count ? words[w + 1] : name.count
        while q + n < compact.count, words[w] + n < end, name[words[w] + n] == compact[q + n] {
            n += 1
            if let rest = take(q + n, w + 1, passed, name, words) { best = min(best ?? .max, rest) }
        }
        if w > 0, passed == 0, let rest = take(q, w + 1, passed + 1, name, words) { best = min(best ?? .max, rest + 1) }
        return best
    }

    /// One slip in four letters or more, two in eight or more, compared with the start of the name or of any word.
    private func slips(_ name: Bytes, _ isStart: (Int) -> Bool) -> Int? {
        let q = whole, allowed = q.count >= 8 ? 2 : q.count >= 4 ? 1 : 0
        guard allowed > 0 else { return nil }
        var best: Int?
        for s in 0..<name.count where s == 0 || isStart(s) {
            let hay = UnsafeBufferPointer(rebasing: name[s..<min(name.count, s + q.count + allowed)])
            guard hay.count + allowed >= q.count else { continue }
            var before: [Int] = [], last = Array(0...hay.count)
            for i in 1...q.count {
                var row = [i]
                for j in 1..<(hay.count + 1) {
                    var d = min(last[j] + 1, row[j - 1] + 1, last[j - 1] + (q[i - 1] == hay[j - 1] ? 0 : 1))
                    if i > 1, j > 1, q[i - 1] == hay[j - 2], q[i - 2] == hay[j - 1] { d = min(d, before[j - 2] + 1) }
                    row.append(d)
                }
                (before, last) = (last, row)
            }
            if let d = last.min(), d <= allowed { best = min(best ?? .max, d) }
        }
        return best
    }

    /// Every letter in order, starting at the start of a word. Returns the letters skipped.
    private func looseSpan(_ name: Bytes, _ isStart: (Int) -> Bool) -> Int? {
        for s in 0..<name.count where isStart(s) && name[s] == compact[0] {
            var i = 0, n = s
            while n < name.count, i < compact.count { if name[n] == compact[i] { i += 1 }; n += 1 }
            if i == compact.count { return n - s - i }
        }
        return nil
    }
}
