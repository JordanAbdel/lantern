import HubCore
import SwiftUI

/// One issue, filling the panel over the list.
struct IssuePage: View {
    @Bindable var doc: IssueDoc
    let issue: Issue, model: TaskModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Color.hub.hairline.frame(height: 1)
            HStack(spacing: 0) {
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) { content }
                            .padding(.horizontal, 48).padding(.top, 34).padding(.bottom, 60).frame(maxWidth: 820).frame(maxWidth: .infinity)
                    }
                    .onChange(of: model.focus) { if model.focus == "comment" { scroll.scrollTo("comment", anchor: .bottom) } }
                    .onAppear { if model.focus == "comment" { scroll.scrollTo("comment", anchor: .bottom) } }
                }
                if model.shell.showsDetails { DetailsView(issue: issue, model: model).frame(width: 268).transition(.move(edge: .trailing).combined(with: .opacity)) }
            }
        }
        .background(Color.hub.back)
        .onChange(of: doc.text) { model.typed(in: doc) }
        .onChange(of: doc.title) { model.typed(in: doc) }
        .onChange(of: doc.comment) { model.keepComment(doc) }
    }

    private var header: some View {
        HStack(spacing: 8) {
            RoundButton(title: "Back  esc", symbol: "chevron.left") { model.closeIssue() }
            Button { model.closeIssue() } label: { Text(model.title).foregroundStyle(Color.hub.dim) }.buttonStyle(.plain).focusable(false)
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.hub.faint)
            Text(issue.id).foregroundStyle(Color.hub.dim).monospacedDigit()
            Text(issue.title).foregroundStyle(Color.hub.text).lineLimit(1)
            Spacer(minLength: 12)
            if let (at, of) = model.place { Text("\(at) / \(of)").monospacedDigit().foregroundStyle(Color.hub.faint).padding(.trailing, 2) }
            StarButton(path: doc.path, model: model)
            RoundButton(title: "Previous issue  K", symbol: "chevron.up") { model.perform(.up) }
            RoundButton(title: "Next issue  J", symbol: "chevron.down") { model.perform(.down) }
            RoundButton(title: "Command menu  ⌘K", symbol: "command") { model.perform(.menu) }
            RoundButton(title: "Details  ⌘I", symbol: "sidebar.right") { model.perform(.details) }
        }.font(.system(size: 13, weight: .medium)).padding(.leading, 10).padding(.trailing, 12).frame(height: 44).background(Color.hub.back.gesture(WindowDragGesture()))
    }

    @ViewBuilder private var content: some View {
        ForEach(notices, id: \.self) { n in
            Label(n, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12.5)).foregroundStyle(Color.hub.amber).padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.hub.group, in: RoundedRectangle(cornerRadius: 8)).padding(.bottom, 14)
        }
        ForEach(model.conflicts(of: issue)) { OtherVersion(note: $0, model: model).padding(.bottom, 14) }
        if let parent = issue.parent {
            Button { model.open(link: "[[" + parent) } label: {
                HStack(spacing: 6) { Text("Sub-issue of").foregroundStyle(Color.hub.faint); Text(model.issues.first { $0.id == parent }.map { "\($0.id)  \($0.title)" } ?? parent).foregroundStyle(Color.hub.dim).lineLimit(1) }.font(.system(size: 12.5, weight: .medium))
            }.buttonStyle(.plain).focusable(false).padding(.bottom, 10)
        }
        Editor(read: { doc.title }, write: { doc.title = $0 }, name: "title", placeholder: "Issue title", size: 24, weight: .semibold, isTitle: true, isEditable: doc.canEdit, wantsFocus: model.doc === doc && model.composer == nil && model.focus == "title", took: model.tookFocus, onReturn: { model.focus = "body" }, onSubmit: { model.blur?() }, onBlur: { model.save(doc) })
        Editor(read: { doc.text }, write: { doc.text = $0 }, name: "body", placeholder: doc.base == nil ? "" : "Add a description…", size: 14.5, isEditable: doc.canEdit, leastHeight: 60, wantsFocus: model.doc === doc && model.composer == nil && model.focus == "body", took: model.tookFocus, onSubmit: { model.blur?() }, onBlur: { model.save(doc) }, onLink: model.open(link:))
            .padding(.top, 14)
        let children = model.issues.filter { $0.parent == issue.id }
        if !children.isEmpty { list("Sub-issues", children, "\(children.count { model.workspace.category($0.status).isClosed }) / \(children.count)") }
        HStack(spacing: 8) {
            PillButton(title: "Add sub-issue", keys: "⇧⌘O") { model.perform(.newSubIssue) }
            Menu {
                Button("Blocked by…") { model.perform(.blocked) }
                Button("Blocking…") { model.perform(.blocking) }
                Button("Related to…") { model.perform(.related) }
            } label: { Text("Link an issue").font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.hub.dim).padding(.horizontal, 11).frame(height: 28).overlay(Capsule().strokeBorder(Color.hub.line)).contentShape(Capsule()) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        }.padding(.top, children.isEmpty ? 22 : 8)
        relation(.blockedBy)
        relation(.blocks)
        relation(.related)
        heading("Activity").padding(.bottom, 12)
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Entry.timeline(doc)) { e in
                switch e {
                case .change(_, let a): change(a)
                case .comment(_, let c): CommentView(comment: c, doc: doc, model: model)
                }
            }
            newComment.id("comment")
        }
    }

    private var notices: [String] {
        var out: [String] = []
        if let p = model.problems[issue.path] { out.append(p) }
        if doc.needsSaving { if !model.helperIsUp { out.append("Not saved yet. It will be saved when the background helper is running again.") } else if let p = doc.problem { out.append("Not saved yet. \(p)") } }
        return out
    }

    private func heading(_ s: String, _ detail: String = "") -> some View {
        HStack(spacing: 8) { Text(s).font(.system(size: 14, weight: .semibold)).foregroundStyle(Color.hub.text); Text(detail).font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.hub.faint) }.padding(.top, 30)
    }
    private func list(_ name: String, _ issues: [Issue], _ detail: String = "") -> some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(name, detail).padding(.bottom, 6)
            ForEach(issues, id: \.path) { i in LinkedIssue(issue: i, model: model) }
        }
    }
    @ViewBuilder private func relation(_ how: Relation) -> some View {
        let found = issue.linked(how, in: model.issues).compactMap { id in model.issues.first { $0.id == id } }
        if !found.isEmpty {
            heading(how.name).padding(.bottom, 6)
            ForEach(found, id: \.path) { i in LinkedIssue(issue: i, model: model) { model.relate([issue], how, i) } }
        }
    }

    private func change(_ a: Activity) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(Color.hub.line).frame(width: 7, height: 7).padding(.horizontal, 6)
            Text(Entry.says(a, model)).foregroundStyle(Color.hub.dim).fixedSize(horizontal: false, vertical: true)
            Text(a.at.formatted(.relative(presentation: .named))).foregroundStyle(Color.hub.faint).help(a.at.formatted(date: .complete, time: .shortened))
        }.font(.system(size: 12.5))
    }

    private var newComment: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Editor(read: { doc.comment }, write: { doc.comment = $0 }, name: "comment", placeholder: "Leave a comment…", size: 13.5, isEditable: doc.canEdit && !doc.isPosting, leastHeight: 40, wantsFocus: model.doc === doc && model.composer == nil && model.focus == "comment", took: model.tookFocus, onSubmit: { model.post(doc) }, onLink: model.open(link:)).padding(.horizontal, 14).padding(.top, 12)
            RoundButton(title: "Comment  ⌘↩", symbol: "arrow.up", isFilled: true) { model.post(doc) }.padding(8).disabled(doc.isPosting)
        }.background(Color.hub.group, in: RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hub.line)).padding(.top, 6)
    }
}

private struct CommentView: View {
    let comment: IssueBody.Comment, doc: IssueDoc, model: TaskModel
    @State private var hovered = false

    var body: some View {
        let isEditing = doc.editing?.old.isSame(as: comment) == true
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "text.bubble").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.hub.dim)
                Text(comment.date?.formatted(.relative(presentation: .named)) ?? comment.stamp).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.hub.dim).help(comment.stamp)
                Spacer()
                Menu {
                    Button("Edit") { doc.editing = (comment, comment.text); model.focus = "edit" }.disabled(!doc.canEdit)
                    Button("Copy") { model.copy(comment.text) }
                    Divider()
                    Button("Delete", role: .destructive) { model.change(comment, to: nil, in: doc) }.disabled(!doc.canEdit)
                } label: { Image(systemName: "ellipsis").foregroundStyle(Color.hub.dim) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().opacity(hovered || isEditing ? 1 : 0.35).accessibilityLabel("Comment options")
            }
            if isEditing {
                Editor(read: { doc.editing?.text ?? "" }, write: { doc.editing?.text = $0 }, name: "edit", placeholder: "Comment", size: 13.5, wantsFocus: model.doc === doc && model.composer == nil && model.focus == "edit", took: model.tookFocus, onSubmit: { model.saveEditedComment(doc) }, onLink: model.open(link:))
                HStack(spacing: 8) { Spacer(); PillButton(title: "Cancel") { doc.editing = nil }; MainButton(title: "Save", keys: "⌘↩") { model.saveEditedComment(doc) } }
            } else {
                Editor(read: { comment.text }, name: "Comment", size: 13.5, isEditable: false, onLink: model.open(link:))
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12).background(Color.hub.back, in: RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hub.line)).onHover { hovered = $0 }
    }
}

/// The version that couldn't be joined with the vault's, kept beside it.
private struct OtherVersion: View {
    let note: Note, model: TaskModel
    @State private var isOpen = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch").foregroundStyle(Color.hub.amber)
                Text("This was changed in two places at once. The other version was kept.").foregroundStyle(Color.hub.text).fixedSize(horizontal: false, vertical: true)
                Spacer()
                PillButton(title: isOpen ? "Hide" : "Show") { isOpen.toggle() }
                PillButton(title: "Archive it") { model.archive([note.path], named: "the other version") }
            }.font(.system(size: 12.5))
            if isOpen { Editor(read: { (try? model.index?.text(note.path)).flatMap(\.self) ?? "" }, name: "The other version", size: 12.5, isEditable: false, onLink: model.open(link:)) }
        }.padding(12).background(Color.hub.group, in: RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hub.line))
    }
}

private struct LinkedIssue: View {
    let issue: Issue, model: TaskModel
    var unlink: (() -> Void)?
    @State private var hovered = false
    var body: some View {
        Button { model.openIssue(issue.path) } label: {
            HStack(spacing: 10) {
                Image(nsImage: Icons.status(model.workspace.status(issue.status) ?? Status(name: issue.status, category: .backlog), model.workspace))
                Text(issue.id).foregroundStyle(Color.hub.faint).monospacedDigit()
                Text(issue.title).foregroundStyle(Color.hub.text).lineLimit(1)
                Spacer(minLength: 8)
                if let unlink, hovered { RoundButton(title: "Unlink", symbol: "xmark", action: unlink) }
                Image(nsImage: Icons.person(issue.assignee))
            }.font(.system(size: 13, weight: .medium)).padding(.horizontal, 8).frame(height: 34).background(hovered ? Color.hub.hover : .clear, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        }.buttonStyle(.plain).focusable(false).onHover { hovered = $0 }
    }
}

/// The column of properties.
private struct DetailsView: View {
    let issue: Issue, model: TaskModel
    var body: some View {
        let target = [issue]
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                card("Properties") {
                    row(issue.status, "S") { Image(nsImage: Icons.status(model.workspace.status(issue.status) ?? Status(name: issue.status, category: .backlog), model.workspace)) } _: { model.palette = .status(model, target) }
                    row(issue.priority == .none ? "Set priority" : issue.priority.name, "P", issue.priority == .none) { Image(nsImage: Icons.priority(issue.priority)) } _: { model.palette = .priority(model, target) }
                    row(issue.assignee.map(TaskModel.person) ?? "Assign", "A", issue.assignee == nil) { if issue.assignee == nil { symbol("person") } else { Image(nsImage: Icons.person(issue.assignee)) } } _: { model.palette = .assign(model, target) }
                    row(issue.estimate.map(TaskModel.points) ?? "Set estimate", "⇧E", issue.estimate == nil) { symbol("gauge.with.dots.needle.33percent") } _: { model.palette = .estimate(model, target) }
                    row(issue.due.map(TaskModel.day) ?? "Set due date", "⌘D", issue.due == nil) { symbol("calendar") } _: { model.palette = .due(model, target) }
                }
                card("Labels") {
                    Flow {
                        ForEach(issue.labels, id: \.self) { l in Chip(title: l) { Circle().fill(Color(nsColor: Theme.label(l))).frame(width: 8, height: 8) } action: { model.palette = .removeLabel(model, target) } }
                        Chip(title: "Add label", keys: "L", isEmpty: true) { Image(systemName: "plus").font(.system(size: 10, weight: .semibold)) } action: { model.palette = .addLabel(model, target) }
                    }.padding(.horizontal, 8).padding(.vertical, 4)
                }
                card("Project") {
                    row(issue.project.map { model.projects[$0] ?? $0 } ?? "Add to project", "⇧P", issue.project == nil) { symbol("square.on.square") } _: { model.palette = .project(model, target) }
                    if issue.milestone != nil || model.projectList.first(where: { $0.name == issue.project })?.milestones.isEmpty == false { row(issue.milestone ?? "Add to milestone", "⇧M", issue.milestone == nil) { symbol("diamond") } _: { model.palette = .milestone(model, target) } }
                    if issue.cycle != nil || !model.cycleList.isEmpty { row(issue.cycle.map { "Cycle \(model.cycleName($0))" } ?? "Add to cycle", "⇧C", issue.cycle == nil) { symbol("arrow.triangle.2.circlepath") } _: { model.palette = .cycle(model, target) } }
                }
                ConnectionsCard(path: issue.path, model: model)
                VStack(alignment: .leading, spacing: 4) {
                    fact("Created", when(issue.created)); fact("Updated", when(issue.updated))
                    if let c = issue.completed { fact("Closed", when(c)) }
                }.padding(.top, 4)
            }.padding(.trailing, 14).padding(.vertical, 14)
        }.scrollIndicators(.never)
    }
    private func when(_ s: String) -> String { (try? Date(s, strategy: .iso8601))?.formatted(.dateTime.day().month(.abbreviated).year().hour().minute()) ?? s }
    private func symbol(_ s: String) -> some View { Image(systemName: s).font(.system(size: 12)).foregroundStyle(Color.hub.dim) }
    private func card(_ name: String, @ViewBuilder _ rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 1) { Text(name).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.hub.faint).padding(.horizontal, 8).padding(.bottom, 5); rows() }
            .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(Color.hub.group, in: RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hub.hairline))
    }
    private func fact(_ name: String, _ value: String, inset: CGFloat = 16) -> some View {
        HStack { Text(name).foregroundStyle(Color.hub.faint); Spacer(minLength: 8); Text(value).foregroundStyle(Color.hub.dim).lineLimit(1) }.font(.system(size: 12)).padding(.horizontal, inset).frame(height: 22)
    }
    private func row(_ title: String, _ keys: String, _ isEmpty: Bool = false, @ViewBuilder _ icon: () -> some View, _ action: @escaping () -> Void) -> some View { PropertyRow(title: title, keys: keys, isEmpty: isEmpty, icon: AnyView(icon()), action: action) }
}

struct PropertyRow: View {
    let title: String, keys: String, isEmpty: Bool, icon: AnyView, action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) { icon.frame(width: 18); Text(title).foregroundStyle(isEmpty ? Color.hub.faint : Color.hub.text).lineLimit(1); Spacer(minLength: 4); if hovered { Text(keys).foregroundStyle(Color.hub.faint) } }
                .font(.system(size: 13, weight: .medium)).padding(.horizontal, 8).frame(height: 30).background(hovered ? Color.hub.fillOn : .clear, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        }.buttonStyle(.plain).focusable(false).onHover { hovered = $0 }
    }
}

/// A look at the highlighted issue without leaving the list.
struct PeekView: View {
    let issue: Issue, model: TaskModel
    var body: some View {
        let text = (try? model.index?.text(issue.path)).flatMap(\.self), about = text.map(IssueText.description) ?? "", comments = text.map(IssueText.comments)?.count ?? 0
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(issue.id).foregroundStyle(Color.hub.dim).monospacedDigit()
                if comments > 0 { Label("\(comments)", systemImage: "text.bubble").foregroundStyle(Color.hub.faint).accessibilityLabel(comments == 1 ? "1 comment" : "\(comments) comments") }
                Spacer()
                PillButton(title: "Open", keys: "↩") { model.perform(.open) }
            }.font(.system(size: 12.5, weight: .medium)).padding(.bottom, 10)
            Text(issue.title).font(.system(size: 19, weight: .semibold)).foregroundStyle(Color.hub.text).fixedSize(horizontal: false, vertical: true)
            IssueChips(issue: issue, model: model).padding(.top, 12).padding(.bottom, 14)
            Color.hub.line.frame(height: 1)
            ScrollView {
                Editor(read: { about.isEmpty ? "No description" : about }, name: "Description", isEditable: false, onLink: model.open(link:)).opacity(about.isEmpty ? 0.5 : 1).padding(.vertical, 14)
            }.frame(maxHeight: 380).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 6).frame(width: 680).modifier(Raised(radius: 14))
        .accessibilityElement(children: .contain).accessibilityLabel("Preview of \(issue.id)")
    }
}
