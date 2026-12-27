import HubCore
import Observation
import SwiftUI

/// A new issue being written. Its properties sit in an ordinary `Issue`, so every picker works on it.
@Observable final class Composer {
    static let path = "\u{0}new"
    var issue = Issue(id: "New issue", path: path)
    var text = ""
    /// The saved draft this came from, if it did.
    let draft: String?
    var template: String?
    var makesMore = false
    var isWide = false
    var asks = false
    var isSending = false

    init(_ new: NewIssue, draft: String? = nil, status: String) {
        self.draft = draft
        issue.status = new.status ?? status
        (issue.title, text, issue.priority, issue.estimate, issue.labels) = (new.title, new.body, new.priority, new.estimate, new.labels)
        (issue.project, issue.milestone, issue.cycle, issue.parent, issue.assignee, issue.due) = (new.project, new.milestone, new.cycle, new.parent, new.assignee, new.due)
    }

    var new: NewIssue {
        var n = NewIssue(title: issue.title)
        (n.body, n.status, n.priority, n.estimate, n.labels) = (text, issue.status, issue.priority, issue.estimate, issue.labels)
        (n.project, n.milestone, n.cycle, n.parent, n.assignee, n.due) = (issue.project, issue.milestone, issue.cycle, issue.parent, issue.assignee, issue.due)
        return n
    }
    /// Properties alone aren't worth keeping.
    var isEmpty: Bool { (issue.title + text).allSatisfy(\.isWhitespace) }

    /// Fills in what the template has. Anything already written stays.
    func apply(_ t: Template) {
        template = t.name
        if issue.title.allSatisfy(\.isWhitespace) { issue.title = t.issue.title }
        if text.allSatisfy(\.isWhitespace) { text = t.issue.body } else if !t.issue.body.isEmpty { text += "\n\n" + t.issue.body }
        if let s = t.issue.status { issue.status = s }
        if t.issue.priority != .none { issue.priority = t.issue.priority }
        if let e = t.issue.estimate { issue.estimate = e }
        for l in t.issue.labels where !issue.has(label: l) { issue.labels.append(l) }
        if let p = t.issue.project { issue.project = p }
        if let a = t.issue.assignee { issue.assignee = a }
    }
}

struct ComposerView: View {
    @Bindable var composer: Composer
    let model: TaskModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(composer.draft != nil ? "Draft" : composer.issue.parent.map { "New sub-issue of \($0)" } ?? "New issue").lineLimit(1).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Color.hub.dim)
                Chip(title: composer.template ?? "Template", keys: "⌥C", isEmpty: composer.template == nil) { Image(systemName: "doc.text").font(.system(size: 11)) } action: { model.perform(.newFromTemplate) }
                Spacer()
                RoundButton(title: composer.isWide ? "Smaller" : "Larger", symbol: composer.isWide ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") { withAnimation(.easeOut(duration: 0.14)) { composer.isWide.toggle() } }
                RoundButton(title: "Close  esc", symbol: "xmark") { model.leaveComposer() }
            }.padding(.leading, 20).padding(.trailing, 10).padding(.top, 10)
            // One that's on its way out mustn't take the keyboard from the next.
            Editor(read: { composer.issue.title }, write: { composer.issue.title = $0 }, name: "title", placeholder: "Issue title", size: 18, weight: .semibold, isTitle: true, isEditable: !composer.isSending, wantsFocus: model.composer === composer && model.focus == "title", took: model.tookFocus, onReturn: { model.focus = "body" }, onSubmit: model.submit)
                .padding(.horizontal, 20).padding(.top, 14)
            ScrollView {
                Editor(read: { composer.text }, write: { composer.text = $0 }, name: "body", placeholder: "Add a description…", isEditable: !composer.isSending, leastHeight: composer.isWide ? 340 : 96, wantsFocus: model.composer === composer && model.focus == "body", took: model.tookFocus, onSubmit: model.submit, onLink: model.open(link:))
                    .padding(.horizontal, 20).padding(.vertical, 10)
            }.scrollIndicators(.automatic).frame(maxHeight: composer.isWide ? 400 : 260).fixedSize(horizontal: false, vertical: true)
            IssueChips(issue: composer.issue, model: model, showsEmpty: true).padding(.horizontal, 18).padding(.bottom, 14).padding(.top, 4)
            Color.hub.line.frame(height: 1)
            HStack(spacing: 14) {
                if composer.draft == nil { PillButton(title: "Save as draft") { model.saveAsDraft() }.disabled(composer.isEmpty).opacity(composer.isEmpty ? 0.5 : 1) }
                Spacer()
                Toggle("Create more", isOn: $composer.makesMore).toggleStyle(.switch).controlSize(.mini).font(.system(size: 12.5)).foregroundStyle(Color.hub.dim).focusable(false)
                MainButton(title: "Create issue", keys: "⌘↩", isOff: composer.isSending) { model.submit() }
            }.padding(.horizontal, 14).frame(height: 52)
        }
        .frame(width: composer.isWide ? 880 : 720)
        .modifier(Raised(radius: 14))
        .overlay { if composer.asks { ask } }
        .onChange(of: composer.new) { model.keepComposer() }
        .accessibilityElement(children: .contain).accessibilityLabel("New issue")
    }

    private var ask: some View {
        ZStack {
            Color.hub.scrim.clipShape(RoundedRectangle(cornerRadius: 14))
            VStack(alignment: .leading, spacing: 8) {
                Text("Keep this as a draft?").font(.system(size: 14.5, weight: .semibold)).foregroundStyle(Color.hub.text)
                Text("You’ll find it under Drafts.").font(.system(size: 13)).foregroundStyle(Color.hub.dim)
                HStack(spacing: 8) {
                    PillButton(title: "Discard", keys: "⌘⌫") { model.discardComposer() }
                    Spacer()
                    PillButton(title: "Keep writing", keys: "esc") { composer.asks = false; model.focus = "title" }
                    MainButton(title: "Save draft", keys: "↩") { model.saveAsDraft() }
                }.padding(.top, 10)
            }.padding(18).frame(width: 410).modifier(Raised(radius: 12))
        }
    }
}

// MARK: Pieces

/// A property, with its icon, that opens its picker.
struct Chip<Icon: View>: View {
    let title: String
    var keys = "", isEmpty = false
    @ViewBuilder let icon: Icon
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) { icon.foregroundStyle(Color.hub.dim); Text(title).lineLimit(1) }
                .font(.system(size: 12.5, weight: .medium)).foregroundStyle(isEmpty && !hovered ? Color.hub.dim : Color.hub.text).padding(.leading, 8).padding(.trailing, 10).frame(height: 26).frame(maxWidth: 220).fixedSize(horizontal: true, vertical: false)
                .background(hovered ? Color.hub.fillOn : Color.hub.fill, in: Capsule()).overlay(Capsule().strokeBorder(Color.hub.line)).contentShape(Capsule())
        }.buttonStyle(.plain).focusable(false).onHover { hovered = $0 }.help(keys.isEmpty ? title : "\(title)  \(keys)")
    }
}

struct MainButton: View {
    let title: String
    var keys = "", isOff = false
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) { Text(title); if !keys.isEmpty { Text(keys).opacity(0.65) } }
                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Color.hub.onAccent).padding(.horizontal, 13).frame(height: 30)
                .background(Color.hub.accent.opacity(isOff ? 0.45 : hovered ? 0.88 : 1), in: Capsule()).contentShape(Capsule())
        }.buttonStyle(.plain).focusable(false).disabled(isOff).onHover { hovered = $0 }
    }
}

/// The issue's properties as chips. The dialog offers empty ones too; the preview shows only what's set.
struct IssueChips: View {
    let issue: Issue, model: TaskModel
    var showsEmpty = false

    var body: some View {
        let target = [issue]
        Flow {
            Chip(title: issue.status, keys: "S") { Image(nsImage: Icons.status(model.workspace.status(issue.status) ?? Status(name: issue.status, category: .backlog), model.workspace)) } action: { model.palette = .status(model, target) }
            if showsEmpty || issue.priority != .none { Chip(title: issue.priority == .none ? "Priority" : issue.priority.name, keys: "P", isEmpty: issue.priority == .none) { Image(nsImage: Icons.priority(issue.priority)) } action: { model.palette = .priority(model, target) } }
            if showsEmpty || issue.assignee != nil { Chip(title: issue.assignee.map(TaskModel.person) ?? "Assignee", keys: "A", isEmpty: issue.assignee == nil) { Group { if issue.assignee == nil { Image(systemName: "person").font(.system(size: 11)) } else { Image(nsImage: Icons.person(issue.assignee)) } } } action: { model.palette = .assign(model, target) } }
            if showsEmpty || issue.project != nil { Chip(title: issue.project.map { model.projects[$0] ?? $0 } ?? "Project", keys: "⇧P", isEmpty: issue.project == nil) { Image(systemName: "square.on.square").font(.system(size: 11)) } action: { model.palette = .project(model, target) } }
            if let s = issue.milestone { Chip(title: s, keys: "⇧M") { Image(systemName: "diamond").font(.system(size: 11)) } action: { model.palette = .milestone(model, target) } }
            if issue.cycle != nil || showsEmpty && !model.cycleList.isEmpty { Chip(title: issue.cycle.map(model.cycleName) ?? "Cycle", keys: "⇧C", isEmpty: issue.cycle == nil) { Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 11)) } action: { model.palette = .cycle(model, target) } }
            if showsEmpty, let p = issue.parent { Chip(title: "Under \(p)", keys: "⇧⌘P") { Image(systemName: "list.bullet.indent").font(.system(size: 11)) } action: { model.palette = .parent(model, target) } }
            ForEach(issue.labels, id: \.self) { l in Chip(title: l) { Circle().fill(Color(nsColor: Theme.label(l))).frame(width: 8, height: 8) } action: { model.palette = .removeLabel(model, target) } }
            if showsEmpty { Chip(title: issue.labels.isEmpty ? "Labels" : "Add", keys: "L", isEmpty: true) { Image(systemName: "tag").font(.system(size: 11)) } action: { model.palette = .addLabel(model, target) } }
            if showsEmpty || issue.estimate != nil { Chip(title: issue.estimate.map(TaskModel.points) ?? "Estimate", keys: "⇧E", isEmpty: issue.estimate == nil) { Image(systemName: "gauge.with.dots.needle.33percent").font(.system(size: 11)) } action: { model.palette = .estimate(model, target) } }
            if showsEmpty || issue.due != nil { Chip(title: issue.due.map(TaskModel.day) ?? "Due date", keys: "⌘D", isEmpty: issue.due == nil) { Image(systemName: "calendar").font(.system(size: 11)) } action: { model.palette = .due(model, target) } }
        }
    }
}
