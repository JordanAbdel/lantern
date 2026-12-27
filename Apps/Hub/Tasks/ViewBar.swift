import HubCore
import SwiftUI

/// The filters in use.
struct FilterBar: View {
    let model: TaskModel
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Flow {
                FilterNodes(group: model.settings.filter, path: [], model: model)
                PlusButton(title: "Add a filter  F") { model.perform(.filter) }
            }.frame(maxWidth: .infinity, alignment: .leading)
            PillButton(title: "Clear", keys: "⌥⇧F") { model.perform(.clearFilters) }
        }.padding(.horizontal, 12).padding(.bottom, 10)
    }
}

private struct PlusButton: View {
    let title: String, action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            Image(systemName: "plus").font(.system(size: 11, weight: .medium)).foregroundStyle(hovered ? Color.hub.text : Color.hub.dim).frame(width: 28, height: 28).background(hovered ? Color.hub.fill : .clear, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
        }.buttonStyle(.plain).focusable(false).onHover { hovered = $0 }.help(title).accessibilityLabel(title)
    }
}

/// The filters in one group, joined by a word that switches between "and" and "or".
private struct FilterNodes: View {
    let group: FilterGroup, path: [Int], model: TaskModel
    var body: some View {
        ForEach(Array(group.of.enumerated()), id: \.offset) { n, node in
            HStack(spacing: 6) {
                if n > 0 {
                    Part(title: group.all ? "and" : "or", color: Color.hub.dim) { model.set { var g = group; g.all.toggle(); $0.filter.put(.group(g), at: path) } }
                        .help(group.all ? "All of these. Click for any of them." : "Any of these. Click for all of them.")
                }
                switch node {
                case .one(let c): FilterChip(condition: c, path: path + [n], model: model)
                case .group(let g):
                    Flow(spacing: 5) {
                        FilterNodes(group: g, path: path + [n], model: model)
                        PlusButton(title: "Add to this group") { model.palette = .filterFields(model, at: path + [n]) }
                    }.padding(.horizontal, 5).padding(.vertical, 4).overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.hub.line, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                        .accessibilityElement(children: .contain).accessibilityLabel(g.all ? "Group: all of" : "Group: any of")
                }
            }
        }
    }
}

/// Text that acts as a button, inside a chip or between two.
private struct Part<Icon: View>: View {
    let title: String, color: Color, action: () -> Void
    let icon: Icon
    init(title: String, color: Color = Color.hub.text, @ViewBuilder icon: () -> Icon = { EmptyView() }, action: @escaping () -> Void) { (self.title, self.color, self.icon, self.action) = (title, color, icon(), action) }
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) { icon; if !title.isEmpty { Text(title).lineLimit(1) } }.font(.system(size: 12, weight: .medium)).foregroundStyle(hovered ? Color.hub.text : color)
                .padding(.horizontal, 8).frame(height: 28).background(hovered ? Color.hub.fillOn : .clear).contentShape(Rectangle())
        }.buttonStyle(.plain).focusable(false).onHover { hovered = $0 }
    }
}

private struct FilterChip: View {
    let condition: FilterCondition, path: [Int], model: TaskModel
    var body: some View {
        let c = condition, names = c.values.map { c.field.name(of: $0, model) }
        HStack(spacing: 1) {
            HStack(spacing: 5) { Image(systemName: c.field.symbol).font(.system(size: 10.5, weight: .medium)); Text(c.field.name) }
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Color.hub.dim).padding(.horizontal, 8).frame(height: 28).background(Color.hub.fill)
            Part(title: c.op.name(c.values.count), color: Color.hub.dim) { model.palette = .filterOperators(model, at: path) }.background(Color.hub.fill)
            Part(title: names.count > 2 ? "\(names.count) chosen" : names.joined(separator: ", ")) {
                HStack(spacing: -3) { ForEach(c.values.prefix(3), id: \.self) { v in if !c.field.isDate, c.field != .title { IconView(icon: c.field.icon(of: v, model), workspace: model.workspace).scaleEffect(0.86) } } }
            } action: { model.palette = .filterValues(model, c.field, addingTo: path, isNew: false) }.background(Color.hub.fill).help(names.joined(separator: ", "))
            Part(title: "", color: Color.hub.faint) { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)) } action: { model.set { $0.filter.put(nil, at: path) } }.background(Color.hub.fill).accessibilityLabel("Remove this filter")
        }.clipShape(RoundedRectangle(cornerRadius: 7)).fixedSize(horizontal: true, vertical: false)
    }
}

/// Everything about how issues are shown. The arrows and the mouse both work.
struct DisplayPanel: View {
    let model: TaskModel
    var body: some View {
        let d = model.settings.display
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) { half("List", "list.bullet", on: !d.isBoard) { $0.isBoard = false }; half("Board", "square.split.2x1", on: d.isBoard) { $0.isBoard = true } }
                .padding(4).background(Color.hub.fill, in: RoundedRectangle(cornerRadius: 9)).modifier(Lit(row: .layout, model: model, radius: 11)).padding(.bottom, 8)
            choice(.group, d.isBoard ? "Columns" : "Grouping", Grouping.allCases, d.group, \.name) { $0.group = $1 }
            choice(.sub, d.isBoard ? "Lanes" : "Sub-grouping", Grouping.allCases, d.sub, \.name) { $0.sub = $1 }
            choice(.order, "Ordering", Ordering.allCases, d.order, \.name) { $0.order = $1 }
            switcher(.reversed, "Reverse the order", d.isReversed, isOff: d.order == .manual) { $0.isReversed = $1 }
            Color.hub.line.frame(height: 1).padding(.vertical, 8)
            switcher(.subIssues, "Show sub-issues", d.subIssues) { $0.subIssues = $1 }
            switcher(.empty, d.isBoard ? "Show empty columns" : "Show empty groups", d.showsEmpty) { $0.empty = $1 }
            Color.hub.line.frame(height: 1).padding(.vertical, 8)
            Text("Show on each issue").font(.system(size: 12, weight: .medium)).foregroundStyle(Color.hub.dim).padding(.leading, 6).padding(.bottom, 6)
            Flow(spacing: 5) {
                ForEach(Property.allCases, id: \.self) { p in
                    let on = d.shows(p)
                    Button { model.set { $0.display.toggle(p) } } label: {
                        Text(p.name).font(.system(size: 12, weight: .medium)).foregroundStyle(on ? Color.hub.text : Color.hub.faint).padding(.horizontal, 9).frame(height: 25)
                            .background(on ? Color.hub.fillOn : .clear, in: RoundedRectangle(cornerRadius: 7)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.hub.line)).contentShape(Rectangle())
                    }.buttonStyle(.plain).focusable(false).accessibilityAddTraits(on ? .isSelected : []).modifier(Lit(row: .property(p), model: model, radius: 9))
                }
            }.padding(.horizontal, 6)
            if d != Display() || !d.hidden.isEmpty {
                HStack { Spacer(); PillButton(title: "Back to usual") { model.set { $0.display = model.page == .view ? (model.savedView?.settings ?? model.base).display : Display() } } }.padding(.top, 10)
            }
        }.padding(12).frame(width: 330).modifier(Raised(radius: 12)).accessibilityElement(children: .contain).accessibilityLabel("Display options")
    }

    private func half(_ title: String, _ symbol: String, on: Bool, _ change: @escaping (inout Display) -> Void) -> some View {
        Button { model.set { change(&$0.display) } } label: {
            HStack(spacing: 6) { Image(systemName: symbol).font(.system(size: 11, weight: .medium)); Text(title) }.font(.system(size: 12.5, weight: .medium)).foregroundStyle(on ? Color.hub.text : Color.hub.dim)
                .frame(maxWidth: .infinity).frame(height: 28).background(on ? Color.hub.fillOn : .clear, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle())
        }.buttonStyle(.plain).focusable(false).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func choice<T: Hashable>(_ row: DisplayRow, _ title: String, _ all: [T], _ now: T, _ name: KeyPath<T, String>, _ change: @escaping (inout Display, T) -> Void) -> some View {
        HStack {
            Text(title).foregroundStyle(Color.hub.dim)
            Spacer()
            Menu {
                ForEach(all, id: \.self) { v in Button { model.set { change(&$0.display, v) } } label: { if v == now { Label(v[keyPath: name], systemImage: "checkmark") } else { Text(v[keyPath: name]) } } }
            } label: {
                HStack(spacing: 6) { Text(now[keyPath: name]).foregroundStyle(Color.hub.text); Image(systemName: "chevron.up.chevron.down").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(Color.hub.faint) }
                    .padding(.horizontal, 10).frame(width: 138, height: 26, alignment: .trailing).background(Color.hub.fill, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize().focusable(false).accessibilityLabel(title).accessibilityValue(now[keyPath: name])
        }.font(.system(size: 12.5, weight: .medium)).padding(.horizontal, 6).frame(height: 34).modifier(Lit(row: row, model: model, radius: 8))
    }

    private func switcher(_ row: DisplayRow, _ title: String, _ on: Bool, isOff: Bool = false, _ change: @escaping (inout Display, Bool) -> Void) -> some View {
        HStack {
            Text(title).foregroundStyle(Color.hub.dim)
            Spacer()
            Toggle(title, isOn: Binding { on } set: { v in model.set { change(&$0.display, v) } }).toggleStyle(.switch).controlSize(.mini).labelsHidden().focusable(false)
        }.font(.system(size: 12.5, weight: .medium)).padding(.horizontal, 6).frame(height: 32).modifier(Lit(row: row, model: model, radius: 8)).disabled(isOff).opacity(isOff ? 0.45 : 1)
    }
}

/// Marks the row the arrows are on.
private struct Lit: ViewModifier {
    let row: DisplayRow, model: TaskModel, radius: CGFloat
    func body(content: Content) -> some View {
        content.overlay { if DisplayRow.all[model.displayRow] == row { RoundedRectangle(cornerRadius: radius).strokeBorder(Color.hub.accent.opacity(0.7), lineWidth: 1.5).allowsHitTesting(false) } }
    }
}
