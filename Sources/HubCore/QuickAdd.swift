import Foundation

/// `task Fix the login page !high #bug tomorrow`
public enum QuickAdd {
    /// The words after "task", or nil if the text isn't a quick add.
    public static func parse(_ text: String, today: Day = Day()) -> NewIssue? {
        guard let m = text.firstMatch(of: /^\s*(?:task|todo|issue)\s+(.+)$/.ignoresCase()) else { return nil }
        var words = m.1.split(whereSeparator: \.isWhitespace).map(String.init), new = NewIssue(title: "")
        words.removeAll { w in
            if w.hasPrefix("!"), let p = Priority(key: String(w.dropFirst())) { new.priority = p; return true }
            if w.hasPrefix("#"), let first = w.dropFirst().first, first.isLetter { new.labels.append(String(w.dropFirst())); return true }
            if w.lowercased() == "@me" || w.lowercased() == "@claude" { new.assignee = String(w.dropFirst()).lowercased(); return true }
            return false
        }
        // A date counts only at the end, so "Plan the Friday party" keeps its Friday.
        for length in stride(from: min(4, words.count - 1), through: 1, by: -1) {
            guard let day = date(words.suffix(length).joined(separator: " "), today: today) else { continue }
            new.due = day.description
            words.removeLast(length)
            if words.count > 1, ["due", "by", "on"].contains(words.last!.lowercased()) { words.removeLast() }
            break
        }
        new.title = words.joined(separator: " ")
        return new.title.isEmpty ? nil : new
    }

    static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]
    static let months = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    /// Days come before months, as in Australia: 8/1 is 8 January.
    public static func date(_ text: String, today: Day = Day()) -> Day? {
        let t = text.lowercased()
        switch t {
        case "today", "tonight": return today
        case "tomorrow", "tmr", "tmrw": return today.adding(1)
        case "next week": return today.adding((9 - today.weekday) % 7 == 0 ? 7 : (9 - today.weekday) % 7)
        default: break
        }
        if let day = Day(t), t.count == 10 { return day }
        if let m = t.wholeMatch(of: /in ([0-9]{1,3}) (day|week)s?/) { return today.adding(Int(m.1)! * (m.2 == "week" ? 7 : 1)) }
        if let m = t.wholeMatch(of: /(next )?([a-z]{3,9})/), let n = index(String(m.2), weekdays) {
            // The coming one, never today. "Next Friday" is the Friday of next week.
            let ahead = (n + 1 - today.weekday + 6) % 7 + 1
            guard m.1 != nil else { return today.adding(ahead) }
            let monday = (9 - today.weekday) % 7 == 0 ? 7 : (9 - today.weekday) % 7
            return today.adding(monday + (n + 6) % 7)
        }
        let year = Int(today.description.prefix(4))!
        func make(_ d: Int, _ m: Int, _ y: Int?) -> Day? {
            if let y { return Day(String(format: "%04d-%02d-%02d", y < 100 ? 2000 + y : y, m, d)) }
            guard let day = Day(String(format: "%04d-%02d-%02d", year, m, d)) else { return nil }
            return day < today ? Day(String(format: "%04d-%02d-%02d", year + 1, m, d)) : day
        }
        if let m = t.wholeMatch(of: /([0-9]{1,2})\/([0-9]{1,2})(?:\/([0-9]{2}|[0-9]{4}))?/) { return make(Int(m.1)!, Int(m.2)!, m.3.map { Int($0)! }) }
        if let m = t.wholeMatch(of: /([0-9]{1,2})(?:st|nd|rd|th)? ([a-z]{3,9})(?: ([0-9]{4}))?/), let n = index(String(m.2), months) { return make(Int(m.1)!, n + 1, m.3.map { Int($0)! }) }
        if let m = t.wholeMatch(of: /([a-z]{3,9}) ([0-9]{1,2})(?:st|nd|rd|th)?/), let n = index(String(m.1), months) { return make(Int(m.2)!, n + 1, nil) }
        return nil
    }
    private static func index(_ word: String, _ list: [String]) -> Int? {
        let short = ["tues": 2, "wednes": 3, "thur": 4, "thurs": 4], sept = word == "sept" && list.count == 12
        if list.count == 7, let n = short[word] { return n }
        return sept ? 8 : list.firstIndex { $0 == word || (word.count == 3 && $0.hasPrefix(word)) }
    }
}
