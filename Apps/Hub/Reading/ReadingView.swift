import HubCore
import SwiftUI

struct ReadingSidebar: View {
    let model: ReadingModel
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Reading").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Color.hub.text)
                Spacer()
                if model.isFetching > 0 { ProgressView().controlSize(.small).scaleEffect(0.7) }
                RoundButton(title: "Save an article  S", symbol: "plus", isFilled: true) { model.perform(.save) }
            }.padding(.leading, 8).frame(height: 32).padding(.bottom, 6)
            ForEach([Shelf.inbox, .later, .archive]) { row($0, $0 == .archive ? nil : count($0)) }
            Text("Highlights").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.hub.faint).padding(.leading, 8).frame(height: 28).padding(.top, 14)
            row(.highlights, model.allHighlights.count)
            row(.review, model.left.count)
            Spacer()
        }.padding(.horizontal, 8)
    }
    private func count(_ s: Shelf) -> Int { model.articles.count { $0.status == s.status } }
    private func row(_ s: Shelf, _ n: Int?) -> some View { SidebarRow(title: s == .highlights ? "All highlights" : s.rawValue, symbol: s.symbol, count: n, isOn: model.shelf == s) { model.go(s) } }
}

struct ReadingSpace: View {
    let model: ReadingModel
    var body: some View {
        ZStack {
            switch model.shelf {
            case .inbox, .later, .archive: ShelfPage(model: model)
            case .highlights: HighlightsPage(model: model)
            case .review: ReviewPage(model: model)
            }
            if let o = model.open, let a = model.article(o.path) { ArticleView(open: o, article: a, model: model).id(ObjectIdentifier(o)) }
        }
    }
}

private struct ShelfPage: View {
    let model: ReadingModel
    var body: some View {
        PlainPage(title: model.shelf.rawValue, symbol: model.shelf.symbol) {
            PillButton(title: "Save an article", keys: "S") { model.perform(.save) }
        } content: {
            if model.shown.isEmpty {
                switch model.shelf {
                case .inbox: EmptyWords(title: "Nothing to read", words: "Press S and paste a web address, or type one in the launcher. The words are kept here, without the clutter.")
                case .later: EmptyWords(title: "Nothing for later", words: "Press L on an article to keep it here.")
                default: EmptyWords(title: "The archive is empty", words: "Press E on an article when you’re done with it. Its highlights stay in the daily review.")
                }
            } else {
                ItemList(model: model.hub, groups: [("", model.shown)], cursor: model.cursor, height: 62, open: { model.read($0.path) }) { ArticleRow(article: $0) }
            }
        }
    }
}

private struct ArticleRow: View {
    let article: Article
    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(article.title).font(.system(size: 14, weight: .medium)).foregroundStyle(Color.hub.text).lineLimit(1)
                HStack(spacing: 6) {
                    if let bad = article.problem ?? article.incomplete { Image(systemName: article.problem != nil ? "wrench.adjustable" : "exclamationmark.circle").foregroundStyle(Color.hub.amber); Text(article.words > 0 ? "Partly saved" : "Link only").foregroundStyle(Color.hub.amber).help(bad); Text("·") }
                    Text([article.site, article.author].compactMap(\.self).joined(separator: "  ·  ")).lineLimit(1)
                }.font(.system(size: 12)).foregroundStyle(Color.hub.dim)
            }
            Spacer(minLength: 12)
            if !article.highlights.isEmpty { Label("\(article.highlights.count)", systemImage: "highlighter").labelStyle(Tight()).foregroundStyle(Color.hub.dim).accessibilityLabel("\(article.highlights.count) highlights") }
            Text(article.words > 0 ? "\(article.minutes) min" : "").frame(width: 56, alignment: .trailing)
            Text(Day(String(article.saved.prefix(10))).map { TaskModel.day($0.description) } ?? "").frame(width: 84, alignment: .trailing)
        }.font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(Color.hub.faint)
    }
}
private struct Tight: LabelStyle { func makeBody(configuration c: Configuration) -> some View { HStack(spacing: 4) { c.icon.font(.system(size: 10.5)); c.title } } }

private struct HighlightsPage: View {
    let model: ReadingModel
    var body: some View {
        PlainPage(title: "Highlights", symbol: Shelf.highlights.symbol) {
            PillButton(title: "Daily review") { model.go(.review) }
        } content: {
            let all = model.allHighlights
            if all.isEmpty { EmptyWords(title: "No highlights yet", words: "In an article, press J and K to move and H to highlight, or select some words first.") } else {
                ItemList(model: model.hub, groups: [("", all)], cursor: model.cursor, height: 62, open: { model.read($0.article.path, at: $0.id) }) { i in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 1.5).fill(Color.hub.amber).frame(width: 3, height: 34)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(i.highlight.quote.replacing("\n", with: " ")).font(.system(size: 13.5, design: .serif)).foregroundStyle(Color.hub.text).lineLimit(1)
                            Text(i.article.title + (i.highlight.note.isEmpty ? "" : "  ·  " + i.highlight.note.replacing("\n", with: " "))).font(.system(size: 12)).foregroundStyle(Color.hub.dim).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }
}

private struct ReviewPage: View {
    let model: ReadingModel
    var body: some View {
        let left = model.left, done = model.reviewedToday
        PlainPage(title: "Daily review", symbol: Shelf.review.symbol) {
            if !left.isEmpty { Text("\(done + 1) / \(done + left.count)").font(.system(size: 12.5, weight: .medium)).monospacedDigit().foregroundStyle(Color.hub.faint) }
        } content: {
            if let i = left.first {
                VStack(spacing: 28) {
                    VStack(alignment: .leading, spacing: 18) {
                        ScrollView { Text(i.highlight.quote).font(.system(size: 20, design: .serif)).lineSpacing(7).foregroundStyle(Color.hub.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.scrollBounceBehavior(.basedOnSize).frame(maxHeight: 320).fixedSize(horizontal: false, vertical: true)
                        if !i.highlight.note.isEmpty { Text(i.highlight.note).font(.system(size: 13.5)).foregroundStyle(Color.hub.dim).fixedSize(horizontal: false, vertical: true) }
                        Button { model.read(i.article.path, at: i.id) } label: {
                            HStack(spacing: 6) { Image(systemName: "book").font(.system(size: 11)); Text([i.article.title, i.article.author].compactMap(\.self).joined(separator: "  ·  ")).lineLimit(1) }.font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.hub.faint)
                        }.buttonStyle(.plain).focusable(false)
                    }.padding(28).frame(maxWidth: 640, alignment: .leading).background(Color.hub.card, in: RoundedRectangle(cornerRadius: 14)).overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.hub.line)).id(i.id).transition(.opacity)
                    HStack(spacing: 8) {
                        PillButton(title: "Soon", keys: "1") { model.grade(.soon) }
                        PillButton(title: "Good", keys: "2", isOn: true) { model.grade(.good) }
                        PillButton(title: "Much later", keys: "3") { model.grade(.later) }
                        Color.hub.line.frame(width: 1, height: 16).padding(.horizontal, 6)
                        PillButton(title: "Make an issue", keys: "C") { model.perform(.issue) }
                    }
                }.padding(.horizontal, 40).frame(maxWidth: .infinity, maxHeight: .infinity).animation(.easeOut(duration: 0.14), value: i.id)
            } else if done > 0 { EmptyWords(title: "That’s today’s review done", words: "\(done == 1 ? "1 highlight" : "\(done) highlights") looked at. More tomorrow.") }
            else { EmptyWords(title: "Nothing to review yet", words: "Highlights from your articles come back here, five to ten a day.") }
        }
    }
}

// MARK: One article

private struct ArticleView: View {
    let open: OpenArticle, article: Article, model: ReadingModel
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                RoundButton(title: "Back  esc", symbol: "chevron.left") { model.close() }
                Button { model.close() } label: { Text(model.shelf.rawValue).foregroundStyle(Color.hub.dim) }.buttonStyle(.plain).focusable(false)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.hub.faint)
                Text(article.title).foregroundStyle(Color.hub.text).lineLimit(1)
                Spacer(minLength: 12)
                RoundButton(title: "Highlight  H", symbol: "highlighter") { model.perform(.highlight) }
                RoundButton(title: "Make an issue  C", symbol: "square.and.pencil") { model.perform(.issue) }
                RoundButton(title: "Open the original  O", symbol: "safari") { model.perform(.original) }
                RoundButton(title: "Details  ⌘I", symbol: "sidebar.right") { model.perform(.details) }
            }.font(.system(size: 13, weight: .medium)).padding(.leading, 10).padding(.trailing, 12).frame(height: 44).background(Color.hub.back.gesture(WindowDragGesture()))
            Color.hub.hairline.frame(height: 1)
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    if let bad = article.problem ?? article.incomplete {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.hub.amber)
                            Text(bad + ".").foregroundStyle(Color.hub.text).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            if article.problem == nil { PillButton(title: "Try again", keys: "R") { model.perform(.again) }; PillButton(title: "Open the page", keys: "O") { model.perform(.original) } }
                        }.font(.system(size: 12.5)).padding(.horizontal, 14).padding(.vertical, 9).background(Color.hub.group, in: RoundedRectangle(cornerRadius: 9)).padding(14)
                    }
                    if let page = open.page { ReaderView(model: model, page: page) } else { Spacer() }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
                if model.hub.shell.showsDetails { ArticlePane(article: article, model: model).frame(width: 288).transition(.move(edge: .trailing).combined(with: .opacity)) }
            }
        }.background(Color.hub.back)
    }
}

private struct ArticlePane: View {
    let article: Article, model: ReadingModel
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    ForEach(ReadingStatus.allCases, id: \.self) { s in PillButton(title: s.rawValue, keys: s == .inbox ? "I" : s == .later ? "L" : "E", isOn: s == article.status) { model.put(s) } }
                }
                ConnectionsCard(path: article.path, model: model.hub)
                if article.highlights.isEmpty { PaneCard("Highlights") { Text("Press H on a paragraph, or select some words first.").font(.system(size: 12.5)).foregroundStyle(Color.hub.faint).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8).padding(.bottom, 6) } }
                ForEach(article.highlights) { h in HighlightCard(highlight: h, path: article.path, model: model) }
            }.padding(.trailing, 14).padding(.vertical, 14)
        }.scrollIndicators(.never)
    }
}

private struct HighlightCard: View {
    let highlight: Highlight, path: String, model: ReadingModel
    @State private var hovered = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button { model.read(path, at: highlight.id) } label: {
                HStack(alignment: .top, spacing: 9) {
                    RoundedRectangle(cornerRadius: 1.5).fill(Color.hub.amber).frame(width: 3)
                    Text(highlight.quote).font(.system(size: 13, design: .serif)).foregroundStyle(Color.hub.text).lineLimit(5).multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }.fixedSize(horizontal: false, vertical: true).contentShape(Rectangle())
            }.buttonStyle(.plain).focusable(false)
            Editor(read: { model.noteText(highlight) }, write: { model.typed($0, on: highlight, in: path) }, name: "note:" + highlight.id, placeholder: "Add a note", size: 12.5, wantsFocus: model.hub.composer == nil && model.hub.focus == "note:" + highlight.id, took: model.hub.tookFocus, onSubmit: { model.saveNotes(); model.hub.blur?(); model.hub.focusList?() }, onBlur: { model.leftNote() })
        }
        .padding(11).background(Color.hub.group, in: RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hub.hairline))
        .overlay(alignment: .topTrailing) { if hovered { RoundButton(title: "Remove highlight", symbol: "xmark", isFilled: true) { model.remove(highlight, from: path) }.padding(4) } }
        .onHover { hovered = $0 }
    }
}

/// Issues, projects and articles that link here, or that this links to.
struct ConnectionsCard: View {
    let path: String, model: TaskModel
    @State private var found: [Note] = []
    var body: some View {
        // Not a Group: an empty one never starts its task.
        VStack(spacing: 0) {
            if !found.isEmpty {
                PaneCard("Linked") {
                    ForEach(found, id: \.path) { n in
                        PropertyRow(title: n.title, keys: "", isEmpty: false, icon: AnyView(Image(systemName: n.kind == .reading ? "book" : n.kind == .project ? "square.on.square" : "circle.dashed").font(.system(size: 12)).foregroundStyle(Color.hub.dim))) { model.openAny(n.path) }
                    }
                }
            }
        }.task(id: [path, "\(model.reads)"]) {
            guard let index = model.index else { return }
            let path = path, new = await Task.detached { (try? index.connections(path)) ?? [] }.value
            if new != found { found = new }
        }
    }
}

// MARK: Today

struct TodaySpace: View {
    let model: ReadingModel
    var body: some View {
        let l = model.today
        PlainPage(title: Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide)), symbol: "sun.max") {
            PillButton(title: "Open the daily note", keys: "O") { model.openNote() }
        } content: {
            if l.due.isEmpty, l.inProgress.isEmpty, l.stalled.isEmpty, l.review.isEmpty { EmptyWords(title: "Nothing needs you today", words: "What’s due, what’s in progress and what has stalled shows here.") } else {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            section("Due today", l.due)
                            section("In progress", l.inProgress)
                            section("Stalled for 7 days", l.stalled)
                            if !l.review.isEmpty {
                                heading("Highlights to review", l.review.count)
                                ItemRow(isOn: model.todayCursor == "review", height: 44, action: { model.openToday("review") }) {
                                    HStack(spacing: 12) { Image(systemName: Shelf.review.symbol).foregroundStyle(Color.hub.amber).frame(width: 18); Text(l.review[0].highlight.quote.replacing("\n", with: " ")).font(.system(size: 13.5, design: .serif)).foregroundStyle(Color.hub.text).lineLimit(1); Spacer(minLength: 0) }
                                }.id("review")
                            }
                        }.padding(6).frame(maxWidth: 900).frame(maxWidth: .infinity)
                    }.onChange(of: model.todayCursor) { if let c = model.todayCursor { scroll.scrollTo(c) } }
                }
            }
        }
    }
    private func heading(_ name: String, _ n: Int) -> some View {
        HStack(spacing: 8) { Text(name).foregroundStyle(Color.hub.text); Text("\(n)").foregroundStyle(Color.hub.faint).monospacedDigit() }.font(.system(size: 13, weight: .semibold)).padding(.horizontal, 14).padding(.top, 20).padding(.bottom, 8)
    }
    @ViewBuilder private func section(_ name: String, _ issues: [Issue]) -> some View {
        if !issues.isEmpty {
            heading(name, issues.count)
            ForEach(issues.prefix(50), id: \.path) { i in
                let w = model.hub.workspace
                ItemRow(isOn: model.todayCursor == i.path, height: 38, action: { model.openToday(i.path) }) {
                    HStack(spacing: 10) {
                        Image(nsImage: Icons.priority(i.priority))
                        Text(i.id).foregroundStyle(Color.hub.faint).monospacedDigit().frame(width: 74, alignment: .leading)
                        Image(nsImage: Icons.status(w.status(i.status) ?? Status(name: i.status, category: .backlog), w))
                        Text(i.title).foregroundStyle(Color.hub.text).lineLimit(1)
                        Spacer(minLength: 12)
                        if let d = i.due { Text(TaskModel.day(d)).foregroundStyle(d < model.hub.today.description ? Color.hub.red : Color.hub.dim) }
                    }
                }.id(name == "In progress" && i.due == nil || name != "In progress" ? i.path : name + i.path)
            }
            if issues.count > 50 { Text("and \(issues.count - 50) more in Tasks").font(.system(size: 12.5)).foregroundStyle(Color.hub.faint).padding(.horizontal, 14).padding(.vertical, 8) }
        }
    }
}
struct TodaySidebar: View {
    let model: ReadingModel
    var body: some View {
        let l = model.today
        VStack(alignment: .leading, spacing: 2) {
            HStack { Text("Today").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Color.hub.text); Spacer() }.padding(.leading, 8).frame(height: 32).padding(.bottom, 6)
            SidebarRow(title: "Due", symbol: "calendar", count: l.due.count) { model.todayCursor = l.due.first?.path }
            SidebarRow(title: "In progress", symbol: "circle.lefthalf.filled", count: l.inProgress.count) { model.todayCursor = l.inProgress.first?.path }
            SidebarRow(title: "Stalled", symbol: "hourglass", count: l.stalled.count) { model.todayCursor = l.stalled.first?.path }
            SidebarRow(title: "To review", symbol: Shelf.review.symbol, count: l.review.count) { model.openToday("review") }
            Spacer()
        }.padding(.horizontal, 8)
    }
}
