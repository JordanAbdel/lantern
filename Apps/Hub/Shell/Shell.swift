import HubCore
import SwiftUI

/// One part of Hub. Tasks is the first; reading, files and the graph join it here.
/// To add one: a case, its name and symbol, then its sidebar and its content in `RootView`.
enum Space: String, CaseIterable, Codable {
    case today, tasks, reading
    var title: String { switch self { case .today: "Today  G T"; case .tasks: "Tasks  G E"; case .reading: "Reading  G R" } }
    var symbol: String { switch self { case .today: "sun.max"; case .tasks: "checkmark.square"; case .reading: "book" } }
}

/// What belongs to the window and not to any one part of Hub.
@Observable final class Shell {
    var space = Space.tasks
    var showsSidebar = true
    var showsDetails = true
}

/// The rail, the sidebar and the panel they sit beside. Everything that floats goes on top.
struct RootView: View {
    let shell: Shell, model: TaskModel

    var body: some View {
        HStack(spacing: 0) {
            rail
            if shell.showsSidebar {
                Group { switch shell.space { case .tasks: TaskSidebar(model: model); case .today: TodaySidebar(model: model.reading); case .reading: ReadingSidebar(model: model.reading) } }
                    .padding(.top, 38).frame(width: 216).transition(.move(edge: .leading).combined(with: .opacity))
            }
            // Tasks stay underneath, so coming back is instant and nothing scrolls.
            ZStack {
                TaskSpace(model: model).accessibilityHidden(shell.space != .tasks).allowsHitTesting(shell.space == .tasks)
                switch shell.space { case .tasks: EmptyView(); case .today: TodaySpace(model: model.reading); case .reading: ReadingSpace(model: model.reading) }
            }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.hub.back)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hub.line))
                .padding([.vertical, .trailing], 8)
        }
        .background(Color.hub.backdrop.gesture(WindowDragGesture()))
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            // The list stays in reach under a preview, so there's no scrim.
            if model.peeksSince != nil, let i = model.current { PeekView(issue: i, model: model).padding(.top, 96).padding(.leading, shell.showsSidebar ? 268 : 80) }
        }
        .overlay(alignment: .top) {
            if let c = model.composer {
                ZStack(alignment: .top) {
                    Color.hub.scrim.ignoresSafeArea().onTapGesture { if !c.isSending, !c.asks { model.hideComposer() } }.accessibilityHidden(true)
                    ComposerView(composer: c, model: model).id(ObjectIdentifier(c)).padding(.top, 96)
                }
            }
        }
        .overlay {
            if model.palette != nil || model.showsHelp {
                Color.hub.scrim.ignoresSafeArea().onTapGesture { model.palette = nil; model.showsHelp = false }.accessibilityHidden(true)
            }
        }
        .overlay(alignment: .top) { if let p = model.palette { PaletteView(palette: p, model: model).id(ObjectIdentifier(p)).padding(.top, 84) } }
        .overlay { if model.showsHelp { HelpView(space: shell.space) } }
        .overlay(alignment: .bottom) { bottom }
        .tint(Color.hub.accent)
    }

    private var rail: some View {
        VStack(spacing: 6) {
            ForEach(Space.allCases, id: \.self) { s in
                RailButton(title: s.title, symbol: s.symbol, isOn: s == shell.space) { model.enter(s) }
            }
            RailButton(title: "Search  /", symbol: "magnifyingglass") { model.perform(.search) }
            Spacer()
            RailButton(title: "Shortcuts  ?", symbol: "questionmark.circle") { model.perform(.help) }
            RailButton(title: shell.showsSidebar ? "Hide sidebar  [" : "Show sidebar  [", symbol: "sidebar.left") { model.perform(.sidebar) }
        }
        // Wide enough for the window buttons when the sidebar isn't there to hold them.
        .padding(.top, 44).padding(.bottom, 12).frame(width: shell.showsSidebar ? 52 : 80)
    }

    private var bottom: some View {
        VStack(spacing: 8) {
            if let t = model.toast {
                HStack(spacing: 8) {
                    Image(systemName: t.isProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").foregroundStyle(t.isProblem ? Color.hub.red : Color.hub.green)
                    Text(t.text).foregroundStyle(Color.hub.text).lineLimit(4).fixedSize(horizontal: false, vertical: true)
                    if let path = t.open { PillButton(title: "Open") { model.openAny(path) } }
                }
                .font(.system(size: 12.5, weight: .medium)).padding(.horizontal, 14).padding(.vertical, 10).frame(maxWidth: 520, alignment: .center).fixedSize(horizontal: true, vertical: false)
                .modifier(Raised(radius: 10))
            }
            if shell.space == .tasks, !model.selection.isEmpty, model.doc == nil, model.composer == nil {
                HStack(spacing: 10) {
                    Text("\(model.selection.count) selected").font(.system(size: 12.5, weight: .medium)).monospacedDigit().foregroundStyle(Color.hub.text)
                    PillButton(title: "Actions", keys: "⌘K") { model.perform(.menu) }
                    RoundButton(title: "Clear selection  esc", symbol: "xmark") { model.perform(.clear) }
                }.padding(.leading, 14).padding(.trailing, 6).frame(height: 42).modifier(Raised(radius: 12))
            }
        }.padding(.bottom, 24)
    }
}

// MARK: Pieces every part of Hub shares

/// Menus, dialogs and messages: a solid surface lifted off the page.
struct Raised: ViewModifier {
    var radius: CGFloat
    func body(content: Content) -> some View {
        content.background(Color.hub.raised, in: RoundedRectangle(cornerRadius: radius)).clipShape(RoundedRectangle(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Color.hub.line)).shadow(color: .black.opacity(0.35), radius: 28, y: 14)
    }
}

/// A shortcut, one key cap for each key.
struct Keys: View {
    let keys: String
    init(_ keys: String) { self.keys = keys }
    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(keys.split(separator: " ").enumerated()), id: \.offset) { _, k in
                Text(k).font(.system(size: 11, weight: .medium)).foregroundStyle(Color.hub.dim).padding(.horizontal, 5).frame(minWidth: 20, minHeight: 20).background(Color.hub.fill, in: RoundedRectangle(cornerRadius: 5)).overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.hub.line))
            }
        }
    }
}

struct RailButton: View {
    let title: String, symbol: String
    var isOn = false
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .medium)).foregroundStyle(isOn ? Color.hub.text : Color.hub.dim).frame(width: 34, height: 34)
                .background(isOn ? Color.hub.fillOn : hovered ? Color.hub.fill : .clear, in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
        }.buttonStyle(.plain).focusable(false).onHover { hovered = $0 }.help(title).accessibilityLabel(title).accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct RoundButton: View {
    let title: String, symbol: String
    var isFilled = false
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(hovered || isFilled ? Color.hub.text : Color.hub.dim).frame(width: 28, height: 28)
                .background(hovered ? Color.hub.fillOn : isFilled ? Color.hub.fill : .clear, in: Circle()).overlay(Circle().strokeBorder(isFilled ? Color.hub.line : .clear)).contentShape(Circle())
        }.buttonStyle(.plain).focusable(false).onHover { hovered = $0 }.help(title).accessibilityLabel(title)
    }
}

struct PillButton: View {
    let title: String
    var keys = "", isOn = false
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).foregroundStyle(isOn || hovered ? Color.hub.text : Color.hub.dim)
                if !keys.isEmpty { Text(keys).foregroundStyle(Color.hub.faint) }
            }
            .font(.system(size: 12.5, weight: .medium)).padding(.horizontal, 11).frame(height: 28)
            .background(isOn ? Color.hub.fillOn : hovered ? Color.hub.fill : .clear, in: Capsule()).overlay(Capsule().strokeBorder(Color.hub.line)).contentShape(Capsule())
        }.buttonStyle(.plain).focusable(false).onHover { hovered = $0 }.accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct SidebarRow: View {
    let title: String, symbol: String
    var count: Int?, isOn = false
    let action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 18)
                Text(title).lineLimit(1)
                Spacer()
                if let count, count > 0 { Text(count.formatted()).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Color.hub.faint) }
            }
            .font(.system(size: 13, weight: .medium)).foregroundStyle(isOn ? Color.hub.text : Color.hub.dim).padding(.horizontal, 8).frame(height: 30)
            .background(isOn ? Color.hub.fillOn.opacity(0.75) : hovered ? Color.hub.fill : .clear, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        }.buttonStyle(.plain).focusable(false).onHover { hovered = $0 }.accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct HelpView: View {
    let space: Space
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Shortcuts").font(.system(size: 17, weight: .semibold)).foregroundStyle(Color.hub.text)
            HStack(alignment: .top, spacing: 40) {
                if space == .tasks {
                    column([.issue])
                    column([.selection, .inbox])
                    column([.view, .go])
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Reading").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.hub.faint).padding(.bottom, 2)
                        ForEach(ReadingKey.allCases, id: \.self) { k in HStack { Text(k.title).foregroundStyle(Color.hub.text); Spacer(minLength: 16); Keys(Command.symbols(k.keys[0])) }.font(.system(size: 12.5)) }
                    }.frame(width: 232)
                    column([.go])
                }
                column([.general])
            }
        }
        .padding(28).modifier(Raised(radius: 16))
    }
    private func column(_ groups: [Command.Group]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(groups, id: \.self) { g in
                Text(g.rawValue).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.hub.faint).padding(.top, g == groups.first ? 0 : 14).padding(.bottom, 2)
                ForEach(Command.allCases.filter { $0.group == g && !$0.keys.isEmpty }, id: \.self) { c in
                    HStack { Text(c.title).foregroundStyle(Color.hub.text); Spacer(minLength: 16); Keys(Command.symbols(c.keys[0])) }.font(.system(size: 12.5))
                }
            }
        }.frame(width: 232)
    }
}
