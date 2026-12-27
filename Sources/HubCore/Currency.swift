import Foundation

/// One day's exchange rates from the European Central Bank, as units for one euro.
public struct Rates: Codable, Sendable, Equatable {
    public static let source = URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!
    public var day: String, perEuro: [String: Double]

    /// Reads the bank's file. Returns nil unless it's whole, so a bad download never replaces good rates.
    public init?(xml: String) {
        guard let day = xml.firstMatch(of: /time=['"]([0-9]{4}-[0-9]{2}-[0-9]{2})['"]/)?.1, Day(String(day)) != nil else { return nil }
        var found = ["EUR": 1.0]
        for m in xml.matches(of: /currency=['"]([A-Z]{3})['"]\s+rate=['"]([0-9.]+)['"]/) {
            guard let rate = Double(m.2), rate.isFinite, rate > 0 else { return nil }
            found[String(m.1)] = rate
        }
        guard found.count > 10, found["AUD"] != nil, found["USD"] != nil else { return nil }
        (self.day, perEuro) = (String(day), found)
    }

    /// The bank publishes on working days, so anything past five days means a download has been failing.
    public func note(today: Day = Day()) -> String {
        guard let d = Day(day) else { return "ECB rate" }
        let old = today.date.timeIntervalSince(d.date) > 5.5 * 86400
        return "ECB rate, " + d.date.formatted(.dateTime.day().month(.abbreviated).locale(Locale(identifier: "en_AU"))) + (old ? " (out of date)" : "")
    }

    public static func load(_ file: URL) -> Rates? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Rates.self, from: $0) } }
    public func save(_ file: URL) throws { try JSONEncoder().encode(self).write(to: file, options: .atomic) }
}

/// Money typed into the launcher: "100 usd", "$50 in yen", "€20", "1.5k gbp to aud".
public enum Currency {
    public static let home = "AUD"
    public struct Question: Sendable, Equatable {
        public var amount: Double, from: String, to: String?
        /// False for something like "2 try", which could just as well be a file's name.
        public var isPlain: Bool
    }

    private static let signs: [(String, String)] = [("a$", "AUD"), ("au$", "AUD"), ("us$", "USD"), ("nz$", "NZD"), ("c$", "CAD"), ("ca$", "CAD"), ("s$", "SGD"), ("hk$", "HKD"), ("r$", "BRL"), ("$", "AUD"), ("€", "EUR"), ("£", "GBP"), ("¥", "JPY"), ("₹", "INR"), ("₩", "KRW"), ("฿", "THB"), ("₱", "PHP"), ("₺", "TRY"), ("₪", "ILS")]
    private static let words: [String: String] = {
        var out: [String: String] = [:]
        for c in "AUD USD EUR GBP JPY NZD CAD CHF CNY HKD SGD INR KRW THB IDR MYR PHP ZAR SEK NOK DKK PLN CZK HUF RON TRY ILS ISK MXN BRL".split(separator: " ") { out[c.lowercased()] = String(c) }
        for (code, names) in ["AUD": "dollar dollars bucks", "USD": "greenbacks", "EUR": "euro euros", "GBP": "quid sterling", "JPY": "yen", "CNY": "yuan rmb renminbi", "INR": "rupee rupees", "THB": "baht", "MYR": "ringgit", "KRW": "won", "CHF": "franc francs", "IDR": "rupiah", "ZAR": "rand"] {
            for n in names.split(separator: " ") { out[String(n)] = code }
        }
        for (place, code) in ["us dollars": "USD", "us dollar": "USD", "american dollars": "USD", "nz dollars": "NZD", "kiwi dollars": "NZD", "canadian dollars": "CAD", "australian dollars": "AUD", "aussie dollars": "AUD", "singapore dollars": "SGD", "hong kong dollars": "HKD", "british pounds": "GBP", "swiss francs": "CHF", "japanese yen": "JPY"] { out[place] = code }
        return out
    }()
    private static func code(_ s: String) -> String? { words[s] ?? signs.first { $0.0 == s }?.1 }

    public static func question(_ input: String) -> Question? {
        let text = input.lowercased().trimmingCharacters(in: .whitespaces)
        guard text.count <= 80, !text.isEmpty else { return nil }
        var left = text, target: String?, isAsking = false
        if let m = text.wholeMatch(of: /(.+?)\s+(?:in|to|into|as)(?:\s+(.*))?/) {
            (left, isAsking) = (String(m.1), true)
            // Half a word, such as "100 usd to eu", keeps showing the usual answers until it means something.
            if let t = m.2.map({ $0.trimmingCharacters(in: .whitespaces) }), !t.isEmpty {
                target = t.hasPrefix("pound") ? "GBP" : code(t)
                if target == nil, !words.keys.contains(where: { $0.hasPrefix(t) }), !"pounds".hasPrefix(t) { return nil }
            }
        }
        var found = money(left, pounds: target != nil)
        // "100 usd aud"
        if found == nil, !isAsking, let gap = left.lastIndex(of: " "), let t = code(String(left[left.index(after: gap)...])), let m = money(String(left[..<gap]), pounds: true), m.from != t { (found, target) = (m, t) }
        guard let (amount, from, isSign) = found else {
            // "usd to aud" asks for the rate itself.
            if isAsking, let c = code(left), let target, c != target { return Question(amount: 1, from: c, to: target, isPlain: true) }
            return nil
        }
        guard amount.isFinite, abs(amount) < 1e13 else { return nil }
        return Question(amount: amount, from: from, to: target == from ? nil : target, isPlain: isSign || target != nil)
    }

    private static func money(_ s: String, pounds: Bool) -> (amount: Double, from: String, isSign: Bool)? {
        func number(_ raw: String) -> Double? {
            var t = raw.trimmingCharacters(in: .whitespaces), times = 1.0
            guard let first = t.first, first.isASCII, first.isNumber || first == "." || first == "(" || first == "-" else { return nil }
            if let last = t.last, let x = ["k": 1e3, "m": 1e6][last] { times = x; t.removeLast() }
            return Calculator.value(t).map { $0 * times }
        }
        for (sign, code) in signs.sorted(by: { $0.0.count > $1.0.count }) where s.hasPrefix(sign) {
            let rest = String(s.dropFirst(sign.count))
            if let n = number(rest) { return (n, code, true) }
            // "$100 usd" means US dollars.
            if let m = rest.wholeMatch(of: /(.*?[0-9)][km]?)\s*([a-z][a-z ]*)/), let n = number(String(m.1)), let c = words[String(m.2)] { return (n, c, true) }
            return nil
        }
        if let m = s.wholeMatch(of: /(.*?[0-9)][km]?)\s*([a-z][a-z ]*|[^a-z0-9\s()]+)/), let n = number(String(m.1)) {
            let word = String(m.2)
            if let c = code(word) { return (n, c, word.first?.isLetter != true) }
            if pounds, word == "pound" || word == "pounds" { return (n, "GBP", false) }
            // "2 kusd" isn't money, but "2 k usd" and "2kusd" are the same thing typed quickly.
            if word.hasPrefix("k"), let c = words[word.dropFirst().trimmingCharacters(in: .whitespaces)] { return (n * 1000, c, false) }
        }
        if let m = s.wholeMatch(of: /([a-z]{3})\s*([0-9(.].*)/), let c = words[String(m.1)], let n = number(String(m.2)) { return (n, c, true) }
        return nil
    }

    /// With no target, the answer is in AUD, with the usual others under it.
    public static func answers(_ q: Question, _ rates: Rates) -> [Calculator.Answer] {
        guard let from = rates.perEuro[q.from] else { return [] }
        let targets = q.to.map { [$0] } ?? Array(([home, "USD", "EUR", "GBP", "JPY"].filter { $0 != q.from }).prefix(q.from == home ? 4 : 2))
        return targets.compactMap { t in
            guard let to = rates.perEuro[t] else { return nil }
            let value = q.amount / from * to
            return Calculator.Answer(text: show(value, t), copy: Calculator.plain(value, places: places(value, t), fixed: true))
        }
    }
    private static func places(_ v: Double, _ code: String) -> Int {
        if ["JPY", "KRW", "IDR", "HUF", "ISK"].contains(code), abs(v) >= 10 { return 0 }
        // Small amounts need more places to say anything.
        return abs(v) >= 1 || v == 0 ? 2 : min(8, 2 - Int(floor(log10(abs(v)))))
    }
    public static func show(_ v: Double, _ code: String) -> String {
        let sign = ["EUR": "€", "GBP": "£", "JPY": "¥", "CNY": "¥", "INR": "₹", "KRW": "₩", "THB": "฿"][code] ?? (["AUD", "USD", "NZD", "CAD", "SGD", "HKD"].contains(code) ? "$" : "")
        return (v < 0 ? "−" : "") + sign + Calculator.format(abs(v), places: places(v, code), fixed: true) + " " + code
    }
}
