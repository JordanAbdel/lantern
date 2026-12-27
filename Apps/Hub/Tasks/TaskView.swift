import HubCore
import SwiftUI

struct TaskSidebar: View {
    let model: TaskModel
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Tasks").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(Color.hub.text)
                Spacer()
                RoundButton(title: "New issue  C", symbol: "square.and.pencil", isFilled: true) { model.perform(.newIssue) }
            }.padding(.leading, 8).frame(height: 32).padding(.bottom, 6)
            SidebarRow(title: "Inbox", symbol: "tray", count: model.inboxUnread, isOn: model.page == .inbox) { model.go(.inbox, model.tab) }
            SidebarRow(title: "My Issues", symbol: "person.crop.circle", count: model.mineOpen, isOn: model.page == .mine) { model.go(.mine, .active) }
            SidebarRow(title: "All Issues", symbol: "square.stack", isOn: model.page == .all) { model.go(.all, model.tab) }
            SidebarRow(title: "Projects", symbol: "square.on.square", isOn: model.page == .projects || model.page == .project) { model.go(.projects, .all) }
            SidebarRow(title: "Cycles", symbol: "arrow.triangle.2.circlepath", isOn: model.page == .cycles || model.page == .cycle) { model.go(.cycles, .all) }
            SidebarRow(title: "Drafts", symbol: "pencil.line", count: model.drafts.count, isOn: model.page == .drafts) { model.go(.drafts, model.tab) }
            if !model.favourites.isEmpty {
                Text("Favourites").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.hub.faint).padding(.leading, 8).frame(height: 28).padding(.top, 14)
                ForEach(model.favourites, id: \.path) { f in
                    SidebarRow(title: f.title, symbol: f.symbol, isOn: model.doc?.path == f.path || model.doc == nil && model.viewPath == f.path) { model.openFavourite(f.path) }
                        .contextMenu { Button("Remove from favourites") { model.toggleFavourite(f.path) } }
                }
            }
            HStack {
                Text("Views").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.hub.faint)
                Spacer()
                if model.page.isIssues { RoundButton(title: "Save what’s showing as a view", symbol: "plus") { model.perform(.saveViewAs) } }
            }.padding(.leading, 8).frame(height: 28).padding(.top, 14)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(model.savedViews) { v in
                        SidebarRow(title: v.name, symbol: v.symbol, isOn: model.viewPath == v.path) { model.go(.view, .all, view: v.path) }
                            .contextMenu {
                                Button("Rename…") { model.go(.view, .all, view: v.path); model.perform(.renameView) }
                                Button("Archive") { model.archive([v.path], named: "the view \(v.name)") }
                            }
                    }
                    if model.savedViews.isEmpty { Text("Filters and layouts you save show here.").font(.system(size: 12)).foregroundStyle(Color.hub.faint).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8) }
                }
            }.scrollIndicators(.never)
        }.padding(.horizontal, 8)
    }
}

/// The list, with whatever is open lying over it. The list stays put underneath, so going back is instant and nothing scrolls.
struct TaskSpace: View {
    let model: TaskModel
    var body: some View {
        let issue = model.doc.map { d in model.issues.first { $0.path == d.path } ?? d.issue }
        ZStack {
            TaskView(model: model).accessibilityHidden(issue != nil || !model.page.isIssues)
            if !model.page.isIssues { PlanPages(model: model).accessibilityHidden(issue != nil) }
            if let doc = model.doc, let issue { IssuePage(doc: doc, issue: issue, model: model).id(ObjectIdentifier(doc)) }
        }
    }
}

/// The issue list with its header.
struct TaskView: View {
    let model: TaskModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: model.savedView?.symbol ?? (model.page == .mine ? "person.crop.circle" : model.page == .project ? "square.on.square" : model.page == .cycle ? "arrow.triangle.2.circlepath" : "square.stack")).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.hub.dim)
                Text(model.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.hub.text)
                if model.isEdited { Text("Changed").font(.system(size: 12)).foregroundStyle(Color.hub.faint) }
                if model.page.isOfFile, let path = model.viewPath { StarButton(path: path, model: model) }
                Spacer()
                RoundButton(title: "Command menu  ⌘K", symbol: "command") { model.perform(.menu) }
                if hasPane { RoundButton(title: "Details  ⌘I", symbol: "sidebar.right") { model.perform(.details) } }
            }.padding(.leading, 20).padding(.trailing, 12).frame(height: 44).background(Color.hub.back.gesture(WindowDragGesture()))
            Color.hub.hairline.frame(height: 1)
            HStack(spacing: 6) {
                if model.page != .view { ForEach(TaskTab.allCases, id: \.self) { t in PillButton(title: t.title, isOn: t == model.tab) { model.go(model.page, t) } } }
                else { PillButton(title: "Filter", keys: "F") { model.perform(.filter) } }
                Spacer()
                if model.isEdited || !model.settings.filter.of.isEmpty {
                    Text(model.visible.count == 1 ? "1 issue" : "\(model.visible.count.formatted()) issues").font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.hub.faint).padding(.trailing, 4)
                    if model.isEdited { PillButton(title: "Reset") { model.resetView() }; PillButton(title: "Save") { model.saveView() } }
                    if model.page != .view || model.isEdited { PillButton(title: model.page == .view ? "Save as new" : "Save view") { model.perform(.saveViewAs) } }
                }
                if model.page != .view { RoundButton(title: "Filter  F", symbol: "line.3.horizontal.decrease") { model.perform(.filter) } }
                RoundButton(title: model.settings.display.isBoard ? "Show as a list  ⌘B" : "Show as a board  ⌘B", symbol: model.settings.display.isBoard ? "list.bullet" : "square.split.2x1") { model.perform(.layout) }
                RoundButton(title: "Display options  ⇧V", symbol: "slider.horizontal.3", isFilled: model.showsDisplay) { model.perform(.display) }
            }.padding(.horizontal, 12).frame(height: 46)
            if model.find != nil { FindBar(model: model) }
            if !model.settings.filter.of.isEmpty { FilterBar(model: model) }
            if let problem = model.savedView?.problem { warning(problem + ". Fix it in Obsidian.") }
            if !model.helperIsUp { banner }
            HStack(spacing: 0) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                if hasPane, model.shell.showsDetails { PlanPane(model: model).frame(width: 268).transition(.move(edge: .trailing).combined(with: .opacity)) }
            }
        }
        .overlay(alignment: .topTrailing) {
            if model.showsDisplay {
                ZStack(alignment: .topTrailing) {
                    Color.clear.contentShape(Rectangle()).onTapGesture { model.showsDisplay = false }.accessibilityHidden(true)
                    DisplayPanel(model: model).padding(.top, 88).padding(.trailing, 12)
                }
            }
        }
    }

    private var banner: some View { warning(HubClient.down) }
    private func warning(_ words: String) -> some View {
        Label(words, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12.5)).foregroundStyle(Color.hub.amber)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 9).background(Color.hub.group)
    }

    private var hasPane: Bool { model.page == .project || model.page == .cycle }
    private var isFiltered: Bool { !model.settings.filter.isEmpty || model.find?.isEmpty == false }

    @ViewBuilder private var content: some View {
        if let board = model.board, !board.columns.isEmpty || !board.hidden.isEmpty {
            BoardView(model: model, board: board, cursor: model.cursor, selection: model.selection, display: model.settings.display, projects: model.projects, problems: model.problems)
        } else if !model.rows.isEmpty {
            IssueList(model: model, rows: model.rows, cursor: model.cursor, selection: model.selection, projects: model.projects, problems: model.problems, display: model.settings.display)
        } else if model.isLoaded {
            VStack(spacing: 8) {
                Text(model.issues.isEmpty ? "No issues yet" : isFiltered ? "No issues match" : "Nothing in \(model.tab == .all || model.page == .view ? model.title : model.tab.title.lowercased() + " issues")").font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.hub.text)
                Text(model.issues.isEmpty ? "Press C to write one, or type “task” and a title in the launcher." : isFiltered ? "⇧F takes off the last filter, and ⌥⇧F takes off all of them." : hasPane ? "Press C to write one here, or ⇧P or ⇧C on an issue to add it." : "Press G then E to see every issue.").font(.system(size: 13)).foregroundStyle(Color.hub.dim)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else { ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity) }
    }
}

struct StarButton: View {
    let path: String, model: TaskModel
    var body: some View {
        let on = model.workspace.favourites.contains(path)
        RoundButton(title: on ? "Remove from favourites  ⌥F" : "Add to favourites  ⌥F", symbol: on ? "star.fill" : "star") { model.toggleFavourite(path) }
    }
}
