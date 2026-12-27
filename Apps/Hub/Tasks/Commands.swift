import AppKit
import HubCore

/// Everything a key or the command menu can do. The shortcut list, the menus and the key handling all come from here.
enum Command: String, CaseIterable, Sendable {
    case menu, search, help, sidebar, undo, redo
    case down, up, extendDown, extendUp, top, bottom, left, right, select, selectAll, clear, collapse, moveUp, moveDown, moveTop, moveBottom
    case filter, clearLastFilter, clearFilters, display, layout, saveView, saveViewAs, renameView, archiveView
    case newIssue, newFromTemplate, submit, details
    case open, peek, edit, status, priority, project, assign, assignToMe, addLabel, removeLabel, estimate, due, removeDue, rename, copyID, copyTitle, openInObsidian, saveTemplate, archive
    case cycle, milestone, newSubIssue, parent, removeParent, blocked, blocking, related, remind
    case markRead, readAll, clearOne, clearRead
    case newProject, projectStatus, projectStart, projectTarget, newMilestone, renameProject, archiveProject
    case goInbox, goMine, goActive, goBacklog, goAll, goProjects, goCycles, goCurrentCycle, goDrafts, goView, openProject, openFavourite
    case find, submitMore, favourite, settings
    case goToday, goReading, goReview, saveArticle

    var title: String {
        switch self {
        case .menu: "Command menu"
        case .search: "Search issues"
        case .help: "Show shortcuts"
        case .sidebar: "Show or hide the sidebar"
        case .undo: "Undo"
        case .redo: "Redo"
        case .down: "Next issue"
        case .up: "Previous issue"
        case .extendDown: "Extend selection down"
        case .extendUp: "Extend selection up"
        case .top: "First issue"
        case .bottom: "Last issue"
        case .select: "Select issue"
        case .selectAll: "Select all"
        case .clear: "Clear selection"
        case .collapse: "Collapse or expand group"
        case .newIssue: "New issue"
        case .newFromTemplate: "New issue from template"
        case .submit: "Save or submit"
        case .details: "Show or hide details"
        case .open: "Open"
        case .peek: "Preview (hold)"
        case .edit: "Edit description"
        case .project: "Add to project"
        case .saveTemplate: "Save as template"
        case .archive: "Archive"
        case .status: "Change status"
        case .priority: "Change priority"
        case .assign: "Assign"
        case .assignToMe: "Assign to me"
        case .addLabel: "Add label"
        case .removeLabel: "Remove label"
        case .estimate: "Set estimate"
        case .due: "Set due date"
        case .removeDue: "Remove due date"
        case .rename: "Rename"
        case .copyID: "Copy issue ID"
        case .copyTitle: "Copy issue title"
        case .openInObsidian: "Open in Obsidian"
        case .goMine: "Go to My Issues"
        case .goActive: "Go to active issues"
        case .goBacklog: "Go to backlog"
        case .goAll: "Go to all issues"
        case .goDrafts: "Go to drafts"
        case .goView: "Open a view"
        case .left: "Column to the left"
        case .right: "Column to the right"
        case .moveUp: "Move up"
        case .moveDown: "Move down"
        case .moveTop: "Move to the top"
        case .moveBottom: "Move to the bottom"
        case .filter: "Filter"
        case .clearLastFilter: "Clear last filter"
        case .clearFilters: "Clear all filters"
        case .display: "Display options"
        case .layout: "List or board"
        case .saveView: "Save view"
        case .saveViewAs: "Save as new view"
        case .renameView: "Rename view"
        case .archiveView: "Archive view"
        case .cycle: "Add to cycle"
        case .milestone: "Add to milestone"
        case .newSubIssue: "New sub-issue"
        case .parent: "Set parent issue"
        case .removeParent: "Remove parent"
        case .blocked: "Mark as blocked by"
        case .blocking: "Mark as blocking"
        case .related: "Related issue"
        case .remind: "Remind me or snooze"
        case .markRead: "Mark as read or unread"
        case .readAll: "Mark all as read"
        case .clearOne: "Clear notification"
        case .clearRead: "Clear all that are read"
        case .newProject: "New project"
        case .projectStatus: "Change project status"
        case .projectStart: "Set project start date"
        case .projectTarget: "Set project target date"
        case .newMilestone: "New milestone"
        case .renameProject: "Rename project"
        case .archiveProject: "Archive project"
        case .goInbox: "Go to inbox"
        case .goProjects: "Go to projects"
        case .goCycles: "Go to cycles"
        case .goCurrentCycle: "Go to the current cycle"
        case .openProject: "Open a project"
        case .openFavourite: "Open a favourite"
        case .find: "Find in this view"
        case .submitMore: "Save and start another"
        case .favourite: "Add or remove favourite"
        case .settings: "Settings"
        case .goToday: "Go to Today"
        case .goReading: "Go to Reading"
        case .goReview: "Go to the daily review"
        case .saveArticle: "Save an article"
        }
    }

    /// The first is the one shown.
    var keys: [String] {
        switch self {
        case .menu: ["cmd+k"]
        case .search: ["/"]
        case .help: ["?"]
        case .sidebar: ["["]
        case .undo: ["cmd+z"]
        case .redo: ["shift+cmd+z"]
        case .down: ["down", "j"]
        case .up: ["up", "k"]
        case .extendDown: ["shift+down", "shift+j"]
        case .extendUp: ["shift+up", "shift+k"]
        case .top: ["cmd+up", "home"]
        case .bottom: ["cmd+down", "end"]
        case .select: ["x"]
        case .selectAll: ["cmd+a"]
        case .clear: ["esc"]
        case .collapse: ["t"]
        case .newIssue: ["c"]
        case .newFromTemplate: ["opt+c"]
        case .submit: ["cmd+return"]
        case .details: ["cmd+i"]
        case .open: ["return"]
        case .peek: ["space"]
        case .edit: ["e"]
        case .project: ["shift+p"]
        case .archive: ["cmd+delete"]
        case .status: ["s"]
        case .priority: ["p"]
        case .assign: ["a"]
        case .assignToMe: ["i"]
        case .addLabel: ["l"]
        case .removeLabel: ["shift+l"]
        case .estimate: ["shift+e"]
        case .due: ["cmd+d"]
        case .removeDue: ["shift+cmd+d"]
        case .rename: ["r"]
        case .copyID: ["cmd+."]
        case .copyTitle, .openInObsidian, .saveTemplate, .goDrafts, .saveView, .saveViewAs, .renameView, .archiveView, .removeParent, .newProject, .projectStatus, .projectStart, .projectTarget, .newMilestone, .renameProject, .archiveProject: []
        case .cycle: ["shift+c"]
        case .milestone: ["shift+m"]
        case .newSubIssue: ["shift+cmd+o"]
        case .parent: ["shift+cmd+p"]
        case .blocked: ["m b"]
        case .blocking: ["m x"]
        case .related: ["m r"]
        case .remind: ["h"]
        case .markRead: ["u"]
        case .readAll: ["opt+u"]
        case .clearOne: ["delete"]
        case .clearRead: ["shift+delete"]
        case .goInbox: ["g i"]
        case .goProjects: ["g p"]
        case .goCycles: ["g c"]
        case .goCurrentCycle: ["g v"]
        case .openProject: ["o p"]
        case .openFavourite: ["o f"]
        case .find: ["cmd+f"]
        case .submitMore: ["shift+cmd+return"]
        case .favourite: ["opt+f"]
        case .settings: ["cmd+,"]
        case .goToday: ["g t"]
        case .goReading: ["g r"]
        case .goReview: ["g h"]
        case .saveArticle: ["opt+s"]
        case .goMine: ["g m"]
        case .goActive: ["g a"]
        case .goBacklog: ["g b"]
        case .goAll: ["g e"]
        case .goView: ["o v"]
        case .left: ["left"]
        case .right: ["right"]
        case .moveUp: ["opt+up"]
        case .moveDown: ["opt+down"]
        case .moveTop: ["opt+shift+up"]
        case .moveBottom: ["opt+shift+down"]
        case .filter: ["f"]
        case .clearLastFilter: ["shift+f"]
        case .clearFilters: ["opt+shift+f"]
        case .display: ["shift+v"]
        case .layout: ["cmd+b"]
        }
    }

    var symbol: String {
        switch self {
        case .menu: "command"
        case .search: "magnifyingglass"
        case .help: "keyboard"
        case .sidebar: "sidebar.left"
        case .undo: "arrow.uturn.backward"
        case .redo: "arrow.uturn.forward"
        case .select, .selectAll, .extendDown, .extendUp: "checklist"
        case .clear: "xmark"
        case .newIssue: "square.and.pencil"
        case .newFromTemplate, .saveTemplate: "doc.text"
        case .submit: "arrow.up"
        case .details: "sidebar.right"
        case .open: "arrow.up.left.and.arrow.down.right"
        case .peek: "eye"
        case .edit: "text.alignleft"
        case .project: "square.on.square"
        case .archive: "archivebox"
        case .status: "square.lefthalf.filled"
        case .priority: "chevron.up.2"
        case .assign, .assignToMe: "person"
        case .addLabel, .removeLabel: "tag"
        case .estimate: "gauge.with.dots.needle.33percent"
        case .due, .removeDue: "calendar"
        case .rename: "pencil"
        case .copyID, .copyTitle: "doc.on.doc"
        case .openInObsidian: "arrow.up.forward.app"
        case .goMine, .goActive, .goBacklog, .goAll, .goDrafts: "arrow.right"
        case .filter, .clearLastFilter, .clearFilters: "line.3.horizontal.decrease"
        case .display: "slider.horizontal.3"
        case .layout: "square.split.2x1"
        case .saveView, .saveViewAs, .renameView, .goView: "rectangle.stack"
        case .archiveView, .archiveProject: "archivebox"
        case .cycle, .goCycles, .goCurrentCycle: "arrow.triangle.2.circlepath"
        case .milestone, .newMilestone: "diamond"
        case .newSubIssue, .parent, .removeParent: "list.bullet.indent"
        case .blocked, .blocking, .related: "arrow.triangle.branch"
        case .remind: "bell"
        case .markRead, .readAll, .clearOne, .clearRead, .goInbox: "tray"
        case .newProject, .projectStatus, .renameProject, .goProjects, .openProject: "square.on.square"
        case .projectStart, .projectTarget: "calendar"
        case .favourite, .openFavourite: "star"
        case .find: "magnifyingglass"
        case .settings: "gearshape"
        case .goToday: "sun.max"
        case .goReading, .goReview: "book"
        case .saveArticle: "link.badge.plus"
        case .submitMore: "arrow.up"
        default: "arrow.up.arrow.down"
        }
    }

    enum Group: String, CaseIterable { case issue = "Issue", project = "Project", inbox = "Inbox", selection = "List", view = "View", go = "Go to", general = "General" }
    var group: Group {
        switch self {
        case .newIssue, .newFromTemplate, .submit, .details, .menu, .search, .help, .sidebar, .undo, .redo: .general
        case .down, .up, .extendDown, .extendUp, .top, .bottom, .left, .right, .select, .selectAll, .clear, .collapse, .moveUp, .moveDown, .moveTop, .moveBottom: .selection
        case .filter, .clearLastFilter, .clearFilters, .display, .layout, .saveView, .saveViewAs, .renameView, .archiveView: .view
        case .goMine, .goActive, .goBacklog, .goAll, .goDrafts, .goView, .goInbox, .goProjects, .goCycles, .goCurrentCycle, .openProject, .openFavourite, .goToday, .goReading, .goReview: .go
        case .markRead, .readAll, .clearOne, .clearRead: .inbox
        case .newProject, .projectStatus, .projectStart, .projectTarget, .newMilestone, .renameProject, .archiveProject: .project
        case .find: .view
        case .submitMore, .favourite, .settings, .saveArticle: .general
        default: .issue
        }
    }
    /// Commands that change or use the chosen issues.
    var needsIssue: Bool { group == .issue }
    /// What still makes sense while a new issue is being written.
    var worksInComposer: Bool { [.menu, .newFromTemplate, .saveTemplate, .submit, .submitMore, .cycle, .milestone, .parent, .removeParent, .status, .priority, .project, .assign, .assignToMe, .addLabel, .removeLabel, .estimate, .due, .removeDue].contains(self) }
    /// Makes sense outside Tasks.
    var worksAnywhere: Bool { group == .go || [.menu, .search, .help, .sidebar, .undo, .redo, .newIssue, .newFromTemplate, .newProject, .settings, .saveArticle].contains(self) }
    /// Works while a text box has the keyboard.
    var worksWhileTyping: Bool { [.menu, .copyID, .submit, .submitMore, .newSubIssue, .parent, .find, .settings, .due, .removeDue].contains(self) }
    /// Means nothing once an issue fills the panel.
    var isForLists: Bool { group == .view || [.top, .bottom, .extendDown, .extendUp, .select, .selectAll, .collapse, .peek, .open, .left, .right, .moveUp, .moveDown, .moveTop, .moveBottom].contains(self) }

    static let map = KeyMap(allCases.flatMap { c in c.keys.map { (keys: $0, command: c) } })

    /// "shift+cmd+d" as ⇧⌘D, "g m" as G M.
    static func symbols(_ keys: String) -> String {
        keys.split(separator: " ").map { part in
            part.split(separator: "+").map { k in
                switch k {
                case "cmd": "⌘"
                case "shift": "⇧"
                case "opt": "⌥"
                case "up": "↑"
                case "down": "↓"
                case "left": "←"
                case "right": "→"
                case "esc": "esc"
                case "return": "↩"
                case "delete": "⌫"
                case "space": "Space"
                default: k.uppercased()
                }
            }.joined()
        }.joined(separator: " ")
    }
}

extension NSEvent {
    /// The key as text, such as "shift+cmd+d". Letters name their shift; other keys are named by what they type, so "?" is "?".
    var hubKey: String? {
        guard let c = charactersIgnoringModifiers, let first = c.unicodeScalars.first else { return nil }
        let special: [UInt16: String] = [125: "down", 126: "up", 123: "left", 124: "right", 36: "return", 76: "return", 53: "esc", 48: "tab", 49: "space", 51: "delete", 115: "home", 119: "end"]
        var name = special[keyCode] ?? c.lowercased()
        let flags = modifierFlags.intersection([.command, .shift, .option, .control])
        if special[keyCode] == nil, first.value < 32 { return nil }
        var prefix = ""
        if flags.contains(.control) { prefix += "ctrl+" }
        if flags.contains(.option) { prefix += "opt+" }
        if flags.contains(.shift), special[keyCode] != nil || first.properties.isAlphabetic { prefix += "shift+" }
        if flags.contains(.command) { prefix += "cmd+" }
        if name == " " { name = "space" }
        return prefix + name
    }
}
