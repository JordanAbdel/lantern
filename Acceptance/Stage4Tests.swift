import Foundation
import Testing
@testable import HubCore

@Suite(.serialized) struct Stage4 {
    static let url = URL(string: "https://www.example.com/blog/post?utm_source=x")!
    static let filler = (1...12).map { "<p>Paragraph \($0) has a good number of words in it, with commas, so that it reads like a real article and not a menu.</p>" }.joined()
    static func page(_ body: String, head: String = "") -> WebPage { WebPage.read("<!doctype html><html><head><title>T | Site</title>\(head)</head><body>\(body)</body></html>", from: url) }

    @Test func itKeepsTheArticleAndDropsTheRest() {
        let p = Self.page("""
            <nav><a href=/a>Menu words</a></nav><div class="cookie-banner"><p>We use cookies, lots of them, and here is a long sentence about cookies.</p></div>
            <main><article><h1>Big news</h1>\(Self.filler)<h2>Part two</h2><ul><li>One <b>bold</b></li><li>Two<ol><li>Inner</li></ol></li></ul>
            <blockquote><p>Said once</p><p>Said twice</p></blockquote><pre><code class="language-swift">let a = [1]\n  if a &lt; b {}</code></pre>
            <table><tr><th>A</th><th>B|C</th></tr><tr><td>1</td><td>2</td></tr></table><figure><img src="/i.png" alt="A lamp" width=600><figcaption>The lamp</figcaption></figure></article></main>
            <aside><p>Related stories, which are many, and go on for quite a while here.</p></aside><div id="comments"><p>First! This is a comment, by a reader, that goes on for some time.</p></div><script>var x = "<p>script</p>"</script>
            """, head: """
            <meta property="og:title" content="Big news | Site"><meta property="og:site_name" content="Site"><script type="application/ld+json">{"@graph":[{"@type":"NewsArticle","author":[{"name":"Ann Lee"},{"name":"Bo Ray"}],"datePublished":"2026-12-01T10:00:00Z"}]}</script>
            """)
        #expect(p.title == "Big news" && p.author == "Ann Lee, Bo Ray" && p.site == "Site" && p.published == "2026-12-01" && p.incomplete == nil)
        for word in ["Menu", "cookies", "Related", "First!", "script"] { #expect(!p.markdown.contains(word), "\(word)") }
        for part in ["### Part two", "- One **bold**\n- Two\n  1. Inner", "> Said once\n>\n> Said twice", "```swift\nlet a = [1]\n  if a < b {}\n```", "| A | B\\|C |\n| --- | --- |\n| 1 | 2 |", "![A lamp](https://www.example.com/i.png)", "The lamp"] { #expect(p.markdown.contains(part), "\(part)\n\n\(p.markdown)") }
        #expect(!p.markdown.contains("# Big news"))
    }

    @Test func looselyWrittenPages() {
        let old = Self.page("<table><tr><td><table><tr><td>Side</td></tr></table></td><td><table><tr><td><h1>Old</h1>\(Self.filler)</td></tr></table></td></tr></table>")
        #expect(old.markdown.components(separatedBy: "Paragraph 3 has").count == 2)
        let loose = WebPage.read("<!DOCTYPE html><html lang=en><meta charset=utf-8><title>Loose - The Site</title><style>p{}</style> <header><strong>Loose</strong></header><main><h1>Loose</h1>\(Self.filler)</main>", from: Self.url)
        #expect(loose.incomplete == nil && loose.markdown.contains("Paragraph 12") && loose.title == "Loose")
        #expect(WebPage.count("東京は日本の首都 is it") == 6)
    }

    @Test func wordsOnAPageCantBecomeLinksTagsOrSettings() {
        let p = Self.page("<article>\(Self.filler)<p>See [[HUB-1]] and #tag, *stars* and `ticks` %%hidden%% ^habc1234 &lt;script&gt;.</p><p># Not a heading</p><p>1. Not a list</p><p>- [ ] Not a task</p><p>---</p><p><a href=\"javascript:alert(1)\">Click</a> <a href=\"/ok (1)\">fine</a></p></article>")
        let m = p.markdown
        #expect(!m.contains("[[HUB-1]]") && m.contains("\\[\\[HUB-1\\]\\]") && m.contains("\\#tag") && m.contains("\\%%hidden") && m.contains("\\<script>") && m.contains("\\# Not a heading") && m.contains("1\\. Not a list") && m.contains("\\- \\[ \\]") && m.contains("\\---") && !m.contains("javascript") && m.contains("[fine](https://www.example.com/ok%20%281%29)"), "\(m.suffix(500))")
        let file = MarkdownFile(Article.file(WebPage(title: "a: \"b\"\nstatus: Archive", markdown: "---\ntype: issue\n---"), source: Self.url, now: .now, taken: []).text)
        #expect(file["title"].text?.hasPrefix("a: \"b\"") == true && file["status"].text == "Inbox" && file["type"].text == "reading")
    }

    @Test func pagesThatCantBeReadSayWhy() {
        #expect(Self.page("<form><input type=password></form><p>Please sign in to go on.</p>").incomplete == "The site asks for a login")
        #expect(Self.page("<p>Just a moment... verify you are human</p>").incomplete?.contains("blocks apps") == true)
        #expect(Self.page("<div id=root></div><noscript>You need to enable JavaScript to run this app.</noscript>").incomplete != nil)
        let part = Self.page("<article><p>\(String(repeating: "word, ", count: 90))</p></article>", head: "<script type='application/ld+json'>{\"@type\":\"Article\",\"isAccessibleForFree\":\"False\"}</script>")
        #expect(part.incomplete?.contains("subscribers") == true && !part.markdown.isEmpty)
        #expect(WebPage.read("", from: Self.url).incomplete != nil)
        #expect(WebPage.read(Data("<meta charset=iso-8859-1><title>Caf".utf8) + [0xE9] + Data("</title><p>x".utf8), from: Self.url).title == "Café")
        let wide = Self.page("<article>\(Self.filler)<table><tr>\(String(repeating: "<td>x</td>", count: 5000))</tr>\(String(repeating: "<tr><td>a</td><td>b</td></tr>", count: 5000))</table>\(String(repeating: "<blockquote>", count: 200))deep words</article>")
        #expect(wide.markdown.utf8.count < 200_000 && wide.markdown.contains("deep words"))
        #expect(WebPage.read(String(repeating: "<div>", count: 50_000) + "deep", from: Self.url).incomplete != nil)
    }

    @Test func onlyPublicAddressesAreOpened() {
        for s in ["http://localhost:80/", "http://127.0.0.1/", "http://192.168.1.1/a", "http://10.0.0.2", "http://172.20.1.1", "http://169.254.169.254/", "http://[::1]/", "http://printer.local/", "http://2130706433/", "http://router/"] { #expect(PageFetcher.isLocal(URL(string: s)!), "\(s)") }
        for s in ["http://0177.0.0.1/", "http://[0:0:0:0:0:0:0:1]/", "http://[::ffff:192.168.0.1]/", "http://[fd00::1]/"] { #expect(PageFetcher.leadsHome(URL(string: s)!), "\(s)") }
        #expect(!PageFetcher.leadsHome(URL(string: "http://1.1.1.1/")!))
        #expect(!PageFetcher.isLocal(URL(string: "https://1.1.1.1/")!) && !PageFetcher.isLocal(Self.url))
        #expect(PageFetcher.address("example.com/a")?.absoluteString == "https://example.com/a")
        for s in ["file:///etc/passwd", "javascript:alert(1)", "hello", "two words.com", "https://me:pw@example.com", ""] { #expect(PageFetcher.address(s) == nil, "\(s)") }
        #expect(PageFetcher.asked(URL(string: "hub-save:?url=https%3A%2F%2Fexample.com%2Fa%3Fb%3D1%26c%3D2")!)?.absoluteString == "https://example.com/a?b=1&c=2")
        for s in ["hub-save:?url=file%3A%2F%2F%2Fetc%2Fpasswd", "hub-save:?url=example.com", "hub-save:", "other:?url=https%3A%2F%2Fexample.com"] { #expect(PageFetcher.asked(URL(string: s)!) == nil, "\(s)") }
        #expect(PageFetcher.typed("example.com/a") != nil && PageFetcher.typed("save example.com") != nil && PageFetcher.typed("www.example.com") != nil && PageFetcher.typed("notes.md") == nil && PageFetcher.typed("save money") == nil)
        #expect(Article.key("http://www.Example.com/a/?utm_source=x&id=2#top") == Article.key("https://example.com/a?id=2"))
    }

    @Test func highlightsLiveInTheSameFile() throws {
        let start = "\nWords here.\n\n## Highlights\n\nThe article's own.\n"
        var body = ArticleBody(start).adding(Highlight(id: "haaaaaaaa", quote: "Words\n\nhere", note: "Mine\n\n## odd"))
        #expect(ArticleBody(body).text == start.trimmingCharacters(in: .newlines) && ArticleBody(body).highlights == [Highlight(id: "haaaaaaaa", quote: "Words\n\nhere", note: "Mine\n\n## odd")])
        body = ArticleBody(body).adding(Highlight(id: "hbbbbbbbb-2", quote: "own")) + "\n## My section\n\nKeep\n"
        body = ArticleBody(body).adding(Highlight(id: "hcccccccc", quote: "third"))
        #expect(ArticleBody(body).highlights.map(\.id) == ["haaaaaaaa", "hbbbbbbbb-2", "hcccccccc"] && ArticleBody(body).highlights[1].occurrence == 2 && body.contains("## My section\n\nKeep"))
        let noted = try #require(ArticleBody(body).replacing("hbbbbbbbb-2", with: Highlight(id: "hbbbbbbbb-2", quote: "own", note: "New")))
        #expect(ArticleBody(noted).highlights[1].note == "New" && ArticleBody(noted).highlights.count == 3 && noted.contains("## My section\n\nKeep"))
        // What the user wrote is never replaced, even where it breaks a highlight.
        let broken = "\nText\n\n## Highlights\n\n> quote\nmy own line\n\n^haaaaaaaa\n\nMy note\n", mended = ArticleBody(broken).adding(Highlight(id: "hbbbbbbbb", quote: "new"))
        #expect(mended.contains("my own line\n\n^haaaaaaaa\n\nMy note") && ArticleBody(mended).highlights.map(\.id) == ["hbbbbbbbb"], "\(mended)")
        let mine = ArticleBody("\nFrom the page.\n\nPasted by me.\n").refreshed("From the page.\n\nMore.")
        #expect(mine.contains("More.\n\n### Kept from before\n\nPasted by me.") && mine.components(separatedBy: "From the page.").count == 2)
        #expect(ArticleBody(mine).refreshed("From the page.\n\nMore.") == mine)
        #expect(ArticleBody("\n```\n## Highlights\n\n> fake\n\n^habcdefgh\n```\n").highlights.isEmpty)
        var one = ArticleBody("\nText\n").adding(Highlight(id: "haaaaaaaa", quote: "Text"))
        #expect(ArticleBody(ArticleBody(one).withText("New text")).highlights.count == 1 && ArticleBody(ArticleBody(one).withText("New text")).text == "New text")
        one = try #require(ArticleBody(one).replacing("haaaaaaaa", with: nil))
        #expect(one == "\nText\n" && ArticleBody(one).replacing("haaaaaaaa", with: nil) == nil)
    }

    @Test func aHighlightIsFoundAgain() {
        let b = ArticleBlock.read("### Top\n\nOne  \ntwo\nthree\n\n- a\n  more\n- b\n  1. c\n\n> said\n\n```swift\n- x\n\n# y\n```\n\n| A | B\\|C |\n| --- | --- |\n| 1 | 2 |\n\n---\n\nEnd")
        #expect(b == [.init(kind: .heading(3), text: "Top"), .init(kind: .paragraph, text: "One\u{2028}two three"), .init(kind: .item("-"), text: "a more"), .init(kind: .item("-"), text: "b"), .init(kind: .item("1."), text: "c", depth: 1), .init(kind: .paragraph, text: "said", isQuoted: true), .init(kind: .code, text: "- x\n\n# y"), .init(kind: .row(isHead: true), text: "| A | B\\|C |"), .init(kind: .row(isHead: false), text: "| 1 | 2 |"), .init(kind: .rule, text: ""), .init(kind: .paragraph, text: "End")], "\(b)")
        #expect(ArticleBlock.read("> ```\n> a\n> ```\n\nAfter") == [.init(kind: .code, text: "a"), .init(kind: .paragraph, text: "After")])
        #expect(ArticleBlock.cells("| A | B\\|C |") == ["A", "B|C"])
        let text = "Title sea\nThe sea. •\tThe 🌊 sea\u{2028}rose.\nThe sea.", f = QuoteFinder(text, from: 10), ns = text as NSString
        for n in 1...2 { let r = f.find("The sea.", n)!; #expect(ns.substring(with: r) == "The sea." && f.occurrence(of: "The sea.", at: r.location) == n) }
        let q = QuoteFinder.tidy("•\tThe 🌊 sea\u{2028}rose.")
        #expect(q == "The 🌊 sea\nrose." && ns.substring(with: f.find(q)!) == "The 🌊 sea\u{2028}rose." && f.find("nope") == nil)
        // A page's words stay words in the note, and come back as they were.
        let odd = "1. See [[HUB-1]] #tag *x* `y` $5 a_b\n# not a heading"
        let body = ArticleBody("\nT\n").adding(Highlight(id: "haaaaaaaa", quote: odd))
        #expect(!body.contains("[[HUB-1]]") && ArticleBody(body).highlights[0].quote == odd, "\(body)")
    }

    @Test func theDailyReviewIsFiveToTenAndSpacesOut() {
        let today = Day("2026-12-28")!
        func article(_ n: Int, saved: String = "2026-12-01") -> Article {
            Article(MarkdownFile("---\nsaved: \(saved)\n---\n" + (0..<n).reduce("\nT\n") { b, i in ArticleBody(b).adding(Highlight(id: String(format: "haaaaaa%02d", i), quote: "q\(i)")) }), path: "Hub/Reading/a.md")
        }
        #expect(article(3).highlights.count == 3 && DailyReview.left([article(3)], [:], today: today).count == 3)
        var t: [String: ReviewTiming] = [:]
        var seen: [String] = []
        while let next = DailyReview.left([article(25)], t, today: today).first { t[next.id] = .next(t[next.id], .good, today: today); seen.append(next.id) }
        #expect(seen.count == 10 && Set(seen).count == 10)
        // Seven come early to make up five, and new ones wait until tomorrow only if there are others.
        #expect(DailyReview.left([article(8, saved: "2026-12-28")], [:], today: today).count == 5)
        var r = ReviewTiming.next(nil, .good, today: today)
        #expect(r.interval == 3 && r.due == today.adding(3))
        r = .next(r, .good, today: r.due); #expect(r.interval > 6)
        // Early, day after day, it doesn't run away.
        var early = ReviewTiming.next(nil, .good, today: today)
        for n in 1...3 { early = .next(early, .good, today: today.adding(n)) }
        #expect(early.interval <= 7, "\(early)")
        let again = ReviewTiming.next(r, .soon, today: r.due); #expect(again.interval == 1 && again.ease < r.ease)
    }

    @Test func savingRetryingAndTheDailyNote() async throws {
        let box = try Sandbox(), e = try Engine(vault: box.vault, support: box.support)
        let day = Day("2026-12-30")!.date
        e.clock = { day }
        // Nothing answers here, so only the link is kept.
        let dead = URL(string: "http://127.0.0.1:9/some-long-read.html")!, local = PageFetcher(allowsLocal: true)
        let first = try e.saveArticle(dead, fetcher: local)
        #expect(first.isNew && first.title == "Some long read" && first.incomplete != nil && box.exists(first.path))
        #expect(try !e.saveArticle(dead, fetcher: local).isNew && box.list("Hub/Reading").count == 1)
        #expect(throws: HubError.self) { try e.refetchArticle(first.path, fetcher: local) }
        let refused = try e.saveArticle(URL(string: "http://192.168.1.1/x")!)
        #expect(refused.incomplete?.contains("wasn’t opened") == true)

        // A highlight becomes an issue that links back, and each shows the other.
        var file = MarkdownFile(try box.get(first.path)); let base = file.text
        file.body = ArticleBody(file.body).adding(Highlight(id: "haaaaaaaa", quote: "Worth doing"))
        _ = try e.edit([Edit(path: first.path, base: base, body: file.body)])
        var new = NewIssue(title: "Worth doing"); new.body = "> Worth doing\n\nFrom [[some-long-read#^haaaaaaaa|Some long read]]"; new.due = "2026-12-30"
        let issue = try e.create(new)
        #expect(try e.index.connections(issue.path).map(\.path) == [first.path] && e.index.connections(first.path).map(\.path) == [issue.path] && e.index.articles().first { $0.path == first.path }?.highlights.count == 1)

        // The daily note is made when asked, then only its own part changes.
        #expect(try e.daily(create: false) == nil && !box.exists("Hub/Daily"))
        let path = try #require(try e.daily())
        #expect(try path == "Hub/Daily/2026-12-30.md" && box.get(path).contains("[[HUB-1]] Worth doing") && box.get(path).contains("#^haaaaaaaa|Worth doing"))
        try box.put(path, try box.get(path).replacing("---\n\n%%", with: "---\n\nMy plan\n\n%%") + "\nAfter\n"); try e.scan()
        _ = try e.edit([Edit(path: issue.path, base: try box.get(issue.path), properties: ["status": .string("Done")])])
        try e.daily()
        #expect(try box.get(path).contains("My plan") && box.get(path).contains("After") && !box.get(path).contains("[[HUB-1]]"))
        try box.put(path, "Only mine\n"); try e.scan(); try e.daily()
        #expect(try box.get(path) == "Only mine\n")
    }
}
