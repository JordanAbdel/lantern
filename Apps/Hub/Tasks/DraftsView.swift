import HubCore
import SwiftUI

struct DraftsView: View {
    let model: TaskModel
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "pencil.line").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.hub.dim)
                Text("Drafts").font(.system(size: 13, weight: .medium)).foregroundStyle(Color.hub.text)
                Spacer()
                RoundButton(title: "New issue  C", symbol: "square.and.pencil") { model.perform(.newIssue) }
            }.padding(.leading, 20).padding(.trailing, 12).frame(height: 44).background(Color.hub.back.gesture(WindowDragGesture()))
            Color.hub.hairline.frame(height: 1)
            if model.drafts.isEmpty {
                VStack(spacing: 8) {
                    Text("No drafts").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.hub.text)
                    Text("Issues and comments you haven’t finished are kept here.").font(.system(size: 13)).foregroundStyle(Color.hub.dim)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { scroll in
                    ScrollView { LazyVStack(spacing: 0) { ForEach(model.drafts) { d in DraftRow(draft: d, model: model).id(d.id) } }.padding(6) }
                        .onChange(of: model.draftCursor) { if let c = model.draftCursor { scroll.scrollTo(c) } }
                }
            }
        }.background(Color.hub.back)
    }
}

private struct DraftRow: View {
    let draft: Draft, model: TaskModel
    @State private var hovered = false
    var body: some View {
        let issue = draft.issue, on = draft.commentPath.flatMap { p in model.issues.first { $0.path == p } }
        let title = draft.commentPath != nil ? "Comment on \(on.map { "\($0.id)  \($0.title)" } ?? "an issue that’s gone")" : issue.map { $0.title.allSatisfy(\.isWhitespace) ? "Untitled" : $0.title } ?? "This draft can’t be read"
        let words = (issue?.body ?? (draft.commentPath != nil ? draft.json : "")).split(whereSeparator: \.isNewline).joined(separator: " ")
        HStack(spacing: 12) {
            Image(systemName: draft.commentPath != nil ? "text.bubble" : "square.dashed").font(.system(size: 13, weight: .medium)).foregroundStyle(Color.hub.dim).frame(width: 18)
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.hub.text).lineLimit(1).layoutPriority(1)
            Text(words).font(.system(size: 13)).foregroundStyle(Color.hub.faint).lineLimit(1)
            Spacer(minLength: 8)
            if hovered { RoundButton(title: "Discard  ⌘⌫", symbol: "trash") { model.discard(draft) } }
            Text(draft.updated.formatted(.relative(presentation: .named))).font(.system(size: 12)).foregroundStyle(Color.hub.faint)
        }
        .padding(.horizontal, 14).frame(height: 40).background(model.draftCursor == draft.id ? Color.hub.cursor : hovered ? Color.hub.hover : .clear, in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
        .onTapGesture { model.draftCursor = draft.id; model.resume(draft) }.onHover { hovered = $0 }
        .accessibilityElement(children: .combine).accessibilityAddTraits(model.draftCursor == draft.id ? [.isButton, .isSelected] : .isButton)
    }
}
