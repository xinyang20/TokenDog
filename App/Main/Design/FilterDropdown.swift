import SwiftUI

struct FilterDropdown: View {
    struct Item: Identifiable {
        let id: String
        let title: String
        var last: Date?
    }

    struct Group: Identifiable {
        let id: String
        let items: [Item]
    }

    let title: String
    let labelWidth: CGFloat
    let value: String
    let all: String
    let selected: String?
    let items: [Item]
    let groups: [Group]
    let select: (String?) -> Void

    @State private var open = false
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(Theme.label).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: labelWidth, alignment: .leading)
            Button { open.toggle() } label: {
                HStack(spacing: 8) {
                    Text(value).lineLimit(nil).multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .font(Theme.label.weight(.medium))
                        .foregroundStyle(selected == nil ? Theme.ink : Theme.accent)
                    Spacer(minLength: 4)
                    Image(systemName: open ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
                }.padding(.horizontal, 10).padding(.vertical, 6).frame(minHeight: 30)
                    .background(open || selected != nil ? Theme.selection : hovering ? Theme.layer : Theme.surface,
                                in: RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(open || hovering ? Theme.accent : Theme.border) }
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).onHover { hovering = $0 }
                .accessibilityLabel(title).accessibilityValue(value).help(value)
                .popover(isPresented: $open, arrowEdge: .top) {
                    FilterOptionsList(all: all, selected: selected, items: items, groups: groups) { id in
                        open = false
                        select(id)
                    }
                }
        }
    }
}

private struct FilterOptionsList: View {
    let all: String
    let selected: String?
    let items: [FilterDropdown.Item]
    let groups: [FilterDropdown.Group]
    let select: (String?) -> Void
    @State private var vendor: String?
    @State private var hovered: Key?
    @FocusState private var focused: Key?
    @State private var contentHeight: CGFloat = 0

    private enum Key: Hashable { case all, vendor(String), item(String), back }
    private struct Row: Identifiable {
        let id: Key
        let title: String
        let selected: Bool
    }
    private var rows: [Row] {
        if let group = groups.first(where: { $0.id == vendor }) {
            return [Row(id: .back, title: group.id, selected: false)] + group.items.map(itemRow)
        }
        let first = Row(id: .all, title: all, selected: selected == nil)
        if groups.isEmpty { return [first] + items.map(itemRow) }
        return [first] + groups.map { group in
            Row(id: .vendor(group.id), title: group.id, selected: group.items.contains { $0.id == selected })
        }
    }
    private func itemRow(_ item: FilterDropdown.Item) -> Row {
        Row(id: .item(item.id), title: item.title, selected: item.id == selected)
    }

    var body: some View {
        let choices = rows
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let maximumWidth: CGFloat = 400
        let width = choices.reduce(CGFloat(232)) { width, row in
            guard width < maximumWidth else { return width }
            let labelWidth = (row.title as NSString).size(withAttributes: [.font: font]).width
            return min(maximumWidth, max(width, ceil(labelWidth) + 74))
        }
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(choices) { row in
                        Button { activate(row.id) } label: {
                            HStack(spacing: 8) {
                                if row.id == .back { Image(systemName: "chevron.left") }
                                Text(row.title).lineLimit(nil).multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 6)
                                if row.selected { Image(systemName: "checkmark") }
                                if case .vendor = row.id { Image(systemName: "chevron.right") }
                            }.font(Theme.label.weight(row.selected || row.id == .back ? .semibold : .regular))
                                .padding(.horizontal, 10).padding(.vertical, 5).frame(minHeight: 28)
                                .foregroundStyle(row.selected || row.id == .back ? Theme.accent : Theme.ink)
                                .background(row.selected ? Theme.selection : hovered == row.id || focused == row.id ? Theme.layer : .clear,
                                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .contentShape(Rectangle())
                        }.buttonStyle(.plain).id(row.id).focused($focused, equals: row.id)
                            .onHover { inside in
                                if inside { hovered = row.id } else if hovered == row.id { hovered = nil }
                            }
                            .help(row.title)
                            .accessibilityAddTraits(row.selected ? .isSelected : [])
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .frame(height: min(240, contentHeight > 0 ? contentHeight : CGFloat(min(choices.count, 8) * 30)))
            .clipShape(listShape)
            .padding(6)
            .frame(width: width)
            .presentationBackground(Theme.surface)
            .onMoveCommand { direction in
                let index = choices.firstIndex { $0.id == focused } ?? 0
                switch direction {
                case .up, .down:
                    let next = choices[max(0, min(choices.count - 1, index + (direction == .down ? 1 : -1)))].id
                    proxy.scrollTo(next)
                    focused = next
                case .left where vendor != nil: activate(.back)
                case .right:
                    if case .vendor = choices[index].id { activate(choices[index].id) }
                default: break
                }
            }
            .task(id: vendor) {
                let target = choices.first(where: { $0.selected })?.id ?? choices[0].id
                proxy.scrollTo(target)
                focused = target
            }
        }
    }

    private var listShape: some Shape {
        if #available(macOS 26, *) {
            return AnyShape(ConcentricRectangle(corners: .concentric(minimum: .fixed(12))))
        }
        return AnyShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func activate(_ key: Key) {
        hovered = nil
        switch key {
        case .all: select(nil)
        case .item(let id): select(id)
        case .vendor(let name): vendor = name
        case .back: vendor = nil
        }
    }
}
