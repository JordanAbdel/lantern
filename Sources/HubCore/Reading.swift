import Foundation
import GRDB

public struct SavedArticle: Codable, Sendable, Equatable {
    public var path: String, title: String, isNew: Bool
    /// Why only part of it, or only its link, could be saved.
    public var incomplete: String?
}

/// Downloads pages. Sends nothing but the address, keeps no cookies, and only goes to public sites.
public final class PageFetcher: NSObject, URLSessionTaskDelegate, Sendable {
    public struct Fetched: Sendable { public var page: WebPage, url: URL }
    let allowsLocal: Bool
    public init(allowsLocal: Bool = false) { self.allowsLocal = allowsLocal }
    static let limit = 12_000_000

    /// Names and addresses on this Mac or its network, which a link from a web page has no business reaching.
    public static func isLocal(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased().trimmingCharacters(in: ["[", "]", "."]), !host.isEmpty else { return true }
        if host.contains(":") { return host == "::1" || host == "::" || host.hasPrefix("fc") || host.hasPrefix("fd") || host.hasPrefix("fe8") || host.hasPrefix("::ffff") }
        let parts = host.split(separator: ".")
        if parts.count == 4, let n = Optional(parts.compactMap { UInt8($0) }), n.count == 4 { return [0, 10, 127].contains(n[0]) || n[0] == 192 && n[1] == 168 || n[0] == 172 && (16...31).contains(n[1]) || n[0] == 169 && n[1] == 254 || n[0] == 100 && (64...127).contains(n[1]) }
        // One word, or all digits: another way to write an address.
        return parts.count == 1 || ["local", "localhost", "internal", "lan", "home"].contains(parts.last.map(String.init) ?? "") || Double(host.filter { $0 != "." }) != nil
    }
    /// True if a name leads to this Mac or its network, however the address is written. Asks the name server, so not on the main thread.
    static func leadsHome(_ url: URL) -> Bool {
        guard !isLocal(url), let host = url.host()?.trimmingCharacters(in: ["[", "]"]) else { return true }
        // `0177.0.0.1` is this Mac to some readers and somewhere else to others.
        var odd = in_addr()
        if inet_aton(host, &odd) != 0, String(cString: inet_ntoa(odd)) != host { return true }
        var hints = addrinfo(), list: UnsafeMutablePointer<addrinfo>?
        hints.ai_socktype = SOCK_STREAM
        // A name that isn't found fails by itself later, with a better reason.
        guard getaddrinfo(host, nil, &hints, &list) == 0 else { return false }
        defer { freeaddrinfo(list) }
        func isPrivate(_ b: ArraySlice<UInt8>) -> Bool {
            let a = Array(b)
            return [0, 10, 127].contains(a[0]) || a[0] == 192 && a[1] == 168 || a[0] == 172 && (16...31).contains(a[1]) || a[0] == 169 && a[1] == 254 || a[0] == 100 && (64...127).contains(a[1]) || a[0] >= 224
        }
        var at = list
        while let one = at {
            defer { at = one.pointee.ai_next }
            if one.pointee.ai_family == AF_INET {
                let b = one.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin_addr) { Array($0) } }
                if isPrivate(b[...]) { return true }
            } else if one.pointee.ai_family == AF_INET6 {
                let b = one.pointee.ai_addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) } }
                if b[0] & 0xFE == 0xFC || b[0] == 0xFE && b[1] & 0xC0 == 0x80 || b[0] == 0xFF { return true }
                // An older address written as a new one, `::` and `::1` among them.
                if b[..<10].allSatisfy({ $0 == 0 }) || b[..<12] == [0, 0x64, 0xFF, 0x9B, 0, 0, 0, 0, 0, 0, 0, 0], isPrivate(b[12...]) { return true }
            }
        }
        return false
    }
    /// Reading a page goes as deep as the page does, which needs more room than a task has.
    private static func read(_ data: Data, _ charset: String?, _ at: URL) async -> WebPage {
        await withCheckedContinuation { c in
            let t = Thread { c.resume(returning: WebPage.read(data, charset: charset, from: at)) }
            t.stackSize = 16 << 20
            t.start()
        }
    }
    /// What someone typed or pasted, as an address. A bare `example.com/page` counts.
    public static func address(_ text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(where: \.isWhitespace), let url = URL(string: t.contains("://") ? t : "https://" + t), ["http", "https"].contains(url.scheme?.lowercased()), url.host()?.contains(".") == true, url.user() == nil else { return nil }
        return url
    }

    /// The page a bookmark in the browser asked to save: `hub-save:?url=…`.
    public static func asked(_ link: URL) -> URL? {
        guard link.scheme?.lowercased() == "hub-save", let to = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value, to.contains("://") else { return nil }
        return address(to)
    }
    public static let bookmarklet = "javascript:location.href='hub-save:?url='+encodeURIComponent(location.href)"
    /// What was typed in the launcher, if it's plainly an address and not a file name like `notes.md`.
    public static func typed(_ text: String) -> URL? {
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.lowercased().hasPrefix("save ") { t = t.dropFirst(5).trimmingCharacters(in: .whitespaces) } else if !t.contains("://"), !t.lowercased().hasPrefix("www."), t.wholeMatch(of: /[A-Za-z0-9.-]+\.[A-Za-z]{2,}\/\S*/) == nil { return nil }
        return address(t)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        guard let url = request.url, ["http", "https"].contains(url.scheme?.lowercased()), allowsLocal || !Self.leadsHome(url) else { return nil }
        return request
    }

    /// Never throws for a page that can't be read: the link is worth keeping, with the reason.
    public func fetch(_ url: URL) async -> Fetched {
        func only(_ reason: String, _ at: URL? = nil) -> Fetched {
            var p = WebPage()
            let name = url.lastPathComponent.removingPercentEncoding?.replacing(/\.\w{2,5}$/, with: "").replacing(/[-_]+/, with: " ").trimmingCharacters(in: .whitespaces) ?? ""
            (p.title, p.site, p.incomplete) = (name.count > 3 && name != "/" ? name.prefix(1).uppercased() + name.dropFirst() : url.host() ?? url.absoluteString, url.host(), reason)
            return Fetched(page: p, url: at ?? url)
        }
        guard allowsLocal || !Self.leadsHome(url) else { return only("It’s an address on this Mac or its network, so it wasn’t opened") }
        let config = URLSessionConfiguration.ephemeral
        (config.timeoutIntervalForRequest, config.timeoutIntervalForResource, config.httpCookieStorage, config.httpShouldSetCookies) = (15, 30, nil, false)
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.setValue("Mozilla/5.0 (compatible; ArticleReader/1.0)", forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
        do {
            let (bytes, answer) = try await session.bytes(for: request)
            guard let answer = answer as? HTTPURLResponse else { return only("The site gave an answer that isn’t a web page") }
            let at = answer.url ?? url
            switch answer.statusCode {
            case 200..<300: break
            case 300..<400: return only("The link leads to an address that Lantern doesn’t open")
            case 401: return only("The site asks for a login")
            case 402: return only("The site asks for payment")
            case 403, 429, 503: return only("The site refused to give it to an app (\(answer.statusCode))")
            case 404, 410: return only("The page isn’t there (\(answer.statusCode))")
            default: return only("The site had a problem (\(answer.statusCode))")
            }
            let kind = answer.mimeType?.lowercased() ?? "text/html"
            guard ["text/html", "application/xhtml+xml", "text/plain", "application/xml"].contains(kind) else { return only(kind == "application/pdf" ? "It’s a PDF, which Lantern can’t turn into text yet" : "It’s a file (\(kind)), not an article", at) }
            var data = Data()
            for try await b in bytes { data.append(b); if data.count > Self.limit { return only("The page is too big to read", at) } }
            if kind == "text/plain" {
                let text = WebPage.decode(data, charset: answer.textEncodingName)
                var p = only("", at).page
                (p.incomplete, p.words, p.markdown) = (nil, text.split(whereSeparator: \.isWhitespace).count, text.components(separatedBy: "\n").map { MarkdownWriter.escapeStart(MarkdownWriter.escape($0)) }.joined(separator: "\n"))
                return Fetched(page: p, url: at)
            }
            return Fetched(page: await Self.read(data, answer.textEncodingName, at), url: at)
        } catch let e as URLError {
            switch e.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed: return only("This Mac wasn’t online")
            case .timedOut: return only("The site took too long to answer")
            case .cannotFindHost, .dnsLookupFailed: return only("There’s no site at that address")
            case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot, .secureConnectionFailed, .serverCertificateNotYetValid: return only("The site’s security certificate isn’t valid")
            case .httpTooManyRedirects: return only("The link goes round in circles")
            case .appTransportSecurityRequiresSecureConnection: return only("The site isn’t secure, so it wasn’t opened")
            default: return only("The site couldn’t be reached: \(e.localizedDescription)")
            }
        } catch { return only("It couldn’t be read: \(error.localizedDescription)") }
    }
    /// For hubd, whose requests each have a thread of their own.
    public func wait(_ url: URL) -> Fetched {
        final class Box: @unchecked Sendable { var got: Fetched? }
        let box = Box(), done = DispatchSemaphore(value: 0)
        Task.detached { box.got = await self.fetch(url); done.signal() }
        done.wait()
        return box.got!
    }
}

extension HubIndex {
    /// Newest first.
    public func articles() throws -> [Article] {
        try db.read { try String.fetchAll($0, sql: "SELECT json FROM articles") }.compactMap { try? JSONDecoder().decode(Article.self, from: Data($0.utf8)) }.sorted { ($0.saved, $0.path) > ($1.saved, $1.path) }
    }
    /// Issues, projects and articles joined to this one by a link in either direction.
    public func connections(_ path: String) throws -> [Note] {
        let there = try db.read { try String.fetchAll($0, sql: "SELECT target FROM links JOIN notes ON notes.id=links.note WHERE notes.path=?", arguments: [path]) }.compactMap { try resolve($0) }
        var seen: Set = [path]
        return (try backlinks(to: path) + there).filter { [.issue, .project, .reading].contains($0.kind) && seen.insert($0.path).inserted }.sorted { ($0.kind.rawValue, $0.title) < ($1.kind.rawValue, $1.title) }
    }
}

extension Engine {
    private func article(for url: URL) throws -> Article? { let key = Article.key(url.absoluteString); return try index.articles().first { $0.source.map(Article.key) == key } }

    /// Downloads outside the lock, so a slow site holds nothing up.
    public func saveArticle(_ url: URL, by: String = "me", fetcher: PageFetcher = PageFetcher()) throws -> SavedArticle {
        func old(_ a: Article) -> SavedArticle { SavedArticle(path: a.path, title: a.title, isNew: false, incomplete: a.incomplete) }
        if let a = try article(for: url) { return old(a) }
        let got = fetcher.wait(url)
        return try locked {
            // Someone may have saved it meanwhile, or the link may lead to a page that's saved.
            if let a = try article(for: url) ?? article(for: got.url) { return old(a) }
            let source = got.page.incomplete == nil ? got.url : url
            let taken = Set(try index.notes([.reading]).map(\.path)).union(HubPaths.archived(Article.folder, vault: writer.vault))
            var (path, text) = Article.file(got.page, source: source, now: clock(), taken: taken)
            do { try createFile(path, text, by: by) } catch VaultError.exists {
                (path, text) = Article.file(got.page, source: source, now: clock(), taken: taken.union([path]))
                try createFile(path, text, by: by)
            }
            return SavedArticle(path: path, title: got.page.title, isNew: true, incomplete: got.page.incomplete)
        }
    }

    /// Reads the page again, for one that couldn't be read before. Highlights stay.
    public func refetchArticle(_ path: String, by: String = "me", fetcher: PageFetcher = PageFetcher()) throws -> SavedArticle {
        guard path.hasPrefix(Article.folder), let text = try index.text(path) else { throw HubError("That article isn’t there any more") }
        let file = MarkdownFile(text)
        guard let source = file["source"].text, let url = PageFetcher.address(source) else { throw HubError("It has no address to read from") }
        let page = fetcher.wait(url).page, title = file["title"].text ?? page.title
        // A worse copy never replaces a better one.
        guard page.incomplete == nil || page.words > (Int(file["words"].text ?? "") ?? 0) && !page.markdown.isEmpty else { throw HubError("Still not readable. \(page.incomplete ?? "")") }
        var changes: [String: PropertyValue?] = [:]
        for (k, v) in Article.properties(page) where !["type"].contains(k) && (k != "title" || (file["words"].text ?? "0") == "0") { changes[k] = v }
        guard case .saved? = try edit([Edit(path: path, base: text, properties: changes, body: ArticleBody(file.body).refreshed(page.markdown))], by: by).first else { throw HubError("The article changed while it was being read. Try again") }
        return SavedArticle(path: path, title: title, isNew: false, incomplete: page.incomplete)
    }

    // MARK: Daily note

    /// Makes today's note, or brings the part of it that's Hub's up to date. The rest is the user's.
    @discardableResult public func daily(create: Bool = true) throws -> String? {
        try locked {
            let today = Day(clock()), path = DailyNote.folder + today.description + ".md"
            let part = DailyNote.part(try DailyNote.Lists(issues: index.issues(), workspace: index.workspace(), review: DailyReview.left(index.articles(), local.reviews(), today: today), today: today))
            guard let text = try index.text(path) else {
                guard create else { return nil }
                do { try createFile(path, "---\ntype: daily\ndate: \(today)\n---\n\n" + part + "\n", by: "hub") } catch VaultError.exists { return path }
                return path
            }
            let file = MarkdownFile(text)
            // Without its marks, the user has taken Hub's part out or made it their own.
            guard let from = file.body.range(of: DailyNote.start), let to = file.body.range(of: DailyNote.end, range: from.upperBound..<file.body.endIndex) else { return path }
            let body = file.body.replacingCharacters(in: from.lowerBound..<to.upperBound, with: part)
            if body != file.body { _ = try edit([Edit(path: path, base: text, body: body)], by: "hub") }
            return path
        }
    }
}

public enum DailyNote {
    public static let folder = "Hub/Daily/"
    static let start = "%% hub: from here to the end mark is kept up to date by Hub %%", end = "%% hub: end %%"

    public struct Lists: Sendable, Equatable {
        public var due: [Issue], inProgress: [Issue], stalled: [Issue], review: [ReviewItem], today: Day
        public init(issues: [Issue], workspace: Workspace, review: [ReviewItem], today: Day) {
            let open = issues.filter { !workspace.category($0.status).isClosed }, limit = today.adding(-7).description
            due = open.filter { i in i.due.flatMap { Day($0) }.map { $0 <= today } ?? false }.sorted { ($0.due ?? "", $0.priority, $0.number) < ($1.due ?? "", $1.priority, $1.number) }
            let started = open.filter { workspace.category($0.status) == .started }.sorted { ($0.priority, $0.number) < ($1.priority, $1.number) }
            stalled = started.filter { !$0.updated.isEmpty && $0.updated.prefix(10) <= limit }.sorted { ($0.updated, $0.number) < ($1.updated, $1.number) }
            // Each is in one place: what has stalled isn't really in progress.
            let still = Set(stalled.map(\.path))
            inProgress = started.filter { !still.contains($0.path) }
            (self.review, self.today) = (review, today)
        }
    }

    static func part(_ l: Lists) -> String {
        func plain(_ s: String) -> String { WebPage.squash(s.replacing(/[\[\]|%^#]/, with: "")) }
        func list(_ name: String, _ rows: [String]) -> String {
            "## \(name)\n\n" + (rows.isEmpty ? "Nothing" : rows.prefix(30).map { "- " + $0 }.joined(separator: "\n") + (rows.count > 30 ? "\n- and \(rows.count - 30) more in Lantern" : ""))
        }
        func issue(_ i: Issue, _ more: String = "") -> String { "[[\(i.id)]] \(plain(i.title))\(more)" }
        return ([start] + [list("Due today", l.due.map { issue($0, $0.due.map { d in d < l.today.description ? " (overdue since \(d))" : "" } ?? "") }), list("In progress", l.inProgress.map { issue($0) }), list("Stalled for 7 days", l.stalled.map { issue($0, " (since \($0.updated.prefix(10)))") }),
            list("Highlights to review", l.review.map { "[[\($0.article.name)#^\($0.id)|\(plain(String($0.highlight.quote.prefix(90))))]]" })] + [end]).joined(separator: "\n\n")
    }
}
