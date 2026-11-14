import SwiftUI

struct DropdownEntry: Identifiable {
    enum Role { case choice, action, destructive }
    let id: String
    let title: String
    var selected = false
    var disabled = false
    var role = Role.choice
    var separated = false
    var children: [DropdownEntry]?
    var perform: () -> Void = {}
}

struct DropdownField: View {
    let text: String
    var active = false
    var wraps = false
    let open: Bool
    let hovering: Bool
    var body: some View {
        HStack(spacing: 8) {
            Text(text).lineLimit(wraps ? nil : 1).truncationMode(.middle).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: wraps)
                .font(Theme.label.weight(.medium))
                .foregroundStyle(active ? Theme.accent : Theme.ink)
            Spacer(minLength: 4)
            Image(systemName: open ? "chevron.up" : "chevron.down")
                .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
        }.padding(.horizontal, 10).padding(.vertical, 6).frame(minHeight: 30)
            .background(open || active ? Theme.selection : hovering ? Theme.layer : Theme.surface,
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(open || hovering ? Theme.accent : Theme.border) }
            .contentShape(Rectangle())
    }
}

struct ThemedMenu<Label: View>: View {
    let title: String
    var value = ""
    var minWidth: CGFloat = 200
    var arrowEdge: Edge = .bottom
    let entries: () -> [DropdownEntry]
    @ViewBuilder let label: (_ open: Bool, _ hovering: Bool) -> Label
    @State private var open = false
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button { open.toggle() } label: { label(open, hovering && enabled).opacity(enabled ? 1 : 0.5) }
            .buttonStyle(.plain).onHover { hovering = $0 }
            .accessibilityLabel(title).accessibilityValue(value).help(value.isEmpty ? title : value)
            .popover(isPresented: $open, arrowEdge: arrowEdge) {
                ThemedDropdownList(entries: entries(), minWidth: minWidth) { open = false }
            }
    }
}

struct ThemedPicker<Value: Hashable>: View {
    struct Option {
        let value: Value
        let title: String
        var disabled = false
        var separated = false
    }
    let title: String
    @Binding var selection: Value
    let options: [Option]
    var fills = false

    init(_ title: String.LocalizationValue, selection: Binding<Value>, options: [Option], fills: Bool = false) {
        self.title = String(localized: title)
        _selection = selection
        self.options = options
        self.fills = fills
    }
    init(_ title: String.LocalizationValue, selection: Binding<Value>, values: [Value], fills: Bool = false, name: (Value) -> String) {
        self.init(title, selection: selection, options: values.map { Option(value: $0, title: name($0)) }, fills: fills)
    }

    var body: some View {
        let current = options.first { $0.value == selection }?.title ?? ""
        LabeledContent(title) {
            ThemedMenu(title: title, value: current, entries: {
                options.enumerated().map { index, option in
                    DropdownEntry(id: String(index), title: option.title, selected: option.value == selection,
                                  disabled: option.disabled, separated: option.separated) { selection = option.value }
                }
            }) { open, hovering in
                DropdownField(text: current, open: open, hovering: hovering)
                    .fixedSize(horizontal: !fills, vertical: false)
            }
        }
    }
}

struct ThemedDropdownList: View {
    let entries: [DropdownEntry]
    var minWidth: CGFloat = 232
    let dismiss: () -> Void
    @State private var submenu: String?
    @State private var hovered: String?
    @State private var cursor: String?
    @FocusState private var listFocused: Bool
    @State private var contentHeight: CGFloat = 0

    private static let back = "\u{1}back"
    private struct Row: Identifiable {
        let id: String
        let entry: DropdownEntry?
        let title: String
        let selected: Bool
        var isBack: Bool { entry == nil }
        var hasChildren: Bool { entry?.children != nil }
        var disabled: Bool { entry.map { $0.disabled || $0.children?.isEmpty == true } ?? false }
    }
    private var rows: [Row] {
        if let parent = entries.first(where: { $0.id == submenu }), let children = parent.children {
            return [Row(id: Self.back, entry: nil, title: parent.title, selected: false)] + children.map(row)
        }
        return entries.map(row)
    }
    private func row(_ entry: DropdownEntry) -> Row {
        Row(id: entry.id, entry: entry, title: entry.title,
            selected: entry.selected || entry.children?.contains { $0.selected } == true)
    }

    var body: some View {
        let choices = rows
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let maximumWidth: CGFloat = 400
        let width = choices.reduce(minWidth) { width, row in
            guard width < maximumWidth else { return width }
            let labelWidth = (row.title as NSString).size(withAttributes: [.font: font]).width
            return min(maximumWidth, max(width, ceil(labelWidth) + 74))
        }
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(choices) { row in
                        if row.entry?.separated == true && row.id != choices.first?.id {
                            Rectangle().fill(Theme.border).frame(height: 1).padding(.horizontal, 6).padding(.vertical, 3)
                        }
                        line(row)
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .frame(height: min(240, contentHeight > 0 ? contentHeight : CGFloat(min(choices.count, 8) * 30)))
            .clipShape(listShape)
            .padding(6)
            .frame(width: width)
            .presentationBackground(Theme.surface)
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow, .return, .space]) { press in
                let index = choices.firstIndex { $0.id == cursor } ?? 0
                switch press.key {
                case .upArrow, .downArrow:
                    let next = choices[max(0, min(choices.count - 1, index + (press.key == .downArrow ? 1 : -1)))].id
                    proxy.scrollTo(next)
                    cursor = next
                case .leftArrow where submenu != nil: activate(choices[0])
                case .rightArrow where choices[index].hasChildren: activate(choices[index])
                case .return, .space: if choices.indices.contains(index) { activate(choices[index]) }
                default: return .ignored
                }
                return .handled
            }
            .task(id: submenu) {
                let target = choices.first(where: { $0.selected && !$0.isBack })?.id ?? choices.first?.id
                proxy.scrollTo(target)
                cursor = target
                listFocused = true
            }
        }
    }

    private func line(_ row: Row) -> some View {
        let emphasis = row.selected || row.isBack
        let color: Color = row.disabled ? Theme.muted.opacity(0.6)
            : row.entry?.role == .destructive ? Theme.danger : emphasis ? Theme.accent : Theme.ink
        return Button { activate(row) } label: {
            HStack(spacing: 8) {
                if row.isBack { Image(systemName: "chevron.left") }
                Text(row.title).lineLimit(nil).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 6)
                if row.selected && row.entry?.role == .choice { Image(systemName: "checkmark") }
                if row.hasChildren { Image(systemName: "chevron.right") }
            }.font(Theme.label.weight(emphasis ? .semibold : .regular))
                .padding(.horizontal, 10).padding(.vertical, 5).frame(minHeight: 28)
                .foregroundStyle(color)
                .background(row.selected && !row.isBack ? Theme.selection
                            : !row.disabled && (hovered == row.id || cursor == row.id) ? Theme.layer : .clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).id(row.id).focusable(false)
            .onHover { inside in
                if inside { hovered = row.id; cursor = row.id } else if hovered == row.id { hovered = nil }
            }
            .help(row.title)
            .accessibilityAddTraits(row.selected ? .isSelected : [])
    }

    private var listShape: some Shape {
        if #available(macOS 26, *) {
            return AnyShape(ConcentricRectangle(corners: .concentric(minimum: .fixed(12))))
        }
        return AnyShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func activate(_ row: Row) {
        hovered = nil
        if row.isBack { submenu = nil; return }
        guard let entry = row.entry, !row.disabled else { return }
        if entry.children != nil { submenu = entry.id; return }
        dismiss()
        entry.perform()
    }
}
