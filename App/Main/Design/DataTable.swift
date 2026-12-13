import AppKit
import SwiftUI

/// A name in a table header. A name that carries a key orders the table when clicked.
struct ColumnTitle<Key: Hashable> {
    let text: String
    var key: Key?
    var ascendingFirst = false
    init(_ text: String, _ key: Key? = nil, ascendingFirst: Bool = false) {
        self.text = text
        self.key = key
        self.ascendingFirst = ascendingFirst
    }
}

struct TableSort<Key: Hashable>: Equatable {
    var key: Key
    var ascending = false
    mutating func choose(_ title: ColumnTitle<Key>) {
        guard let next = title.key else { return }
        if next == key { ascending.toggle() } else { (key, ascending) = (next, title.ascendingFirst) }
    }
}

struct DataColumn<Row, Key: Hashable>: Identifiable {
    let id: String
    /// Header lines from top to bottom. A two-line header names the two lines of the cells below it.
    let titles: [[ColumnTitle<Key>]]
    let min: CGFloat
    let ideal: CGFloat
    /// When the table is too narrow, the columns with the lowest rank are hidden first. A column without a rank stays.
    var rank: Int?
    let cell: @MainActor (Row) -> AnyView

    init<Cell: View>(_ id: String, _ titles: [[ColumnTitle<Key>]], min: CGFloat, ideal: CGFloat, rank: Int? = nil,
                     @ViewBuilder cell: @escaping @MainActor (Row) -> Cell) {
        self.id = id
        self.titles = titles
        self.min = min
        self.ideal = ideal
        self.rank = rank
        self.cell = { AnyView(cell($0)) }
    }

    var name: String { titles.map { $0.map(\.text).joined(separator: " / ") }.joined(separator: " / ") }

    /// The header never truncates, so a column is at least as wide as its longest header line in the current language.
    @MainActor var headerWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        func width(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }
        return titles.map { line in
            line.reduce(0) { $0 + width($1.text) } + CGFloat(line.count - 1) * (width("/") + 8) + (line.contains { $0.key != nil } ? 10 : 0)
        }.max() ?? 0
    }
}

enum ColumnFit {
    /// The width of each column that fits in the available space, and nil for the hidden ones.
    static func widths(min: [CGFloat], ideal: [CGFloat], rank: [Int?], spacing: CGFloat, available: CGFloat) -> [CGFloat?] {
        var shown = Array(min.indices)
        func gaps() -> CGFloat { spacing * CGFloat(max(0, shown.count - 1)) }
        func least() -> CGFloat { shown.reduce(0) { $0 + min[$1] } }
        while least() + gaps() > available,
              let drop = shown.filter({ rank[$0] != nil }).min(by: { (rank[$0]!, -$0) < (rank[$1]!, -$1) }) {
            shown.removeAll { $0 == drop }
        }
        let room = available - gaps(), floor = least()
        let wanted = shown.reduce(0) { $0 + max(min[$1], ideal[$1]) }
        var result = [CGFloat?](repeating: nil, count: min.count)
        for index in shown {
            let target = max(min[index], ideal[index])
            if room >= wanted { result[index] = wanted > 0 ? target * room / wanted : 0 }
            else if room > floor { result[index] = min[index] + (target - min[index]) * (room - floor) / (wanted - floor) }
            else { result[index] = min[index] }
        }
        return result
    }
}

/// A themed table with clickable header names, an optional selection and an optional detail below one row.
struct DataTable<Row: Identifiable, Key: Hashable>: View {
    let rows: [Row]
    let columns: [DataColumn<Row, Key>]
    @Binding var sort: TableSort<Key>
    var selection: Binding<Row.ID?>?
    var expanded: Row.ID?
    var rowHeight: CGFloat = 44
    /// The list returns to its first row when this value changes.
    var position: AnyHashable = 0
    var emptyText = ""
    var activate: (@MainActor (Row) -> Void)?
    var detail: (@MainActor (Row) -> AnyView)?

    @FocusState private var focused: Bool
    // The key handler reads these copies. A binding or a list captured by its closure can be out of date.
    @State private var cursor: Row.ID?
    @State private var order: [Row.ID] = []
    private let inset: CGFloat = 14, spacing: CGFloat = 10
    private enum Anchor { case top }
    private struct Placed: Identifiable {
        let column: DataColumn<Row, Key>
        let width: CGFloat
        var id: String { column.id }
    }

    var body: some View {
        GeometryReader { area in
            // A scroller that is always shown takes its width from the rows, not from the header above them.
            let gutter = NSScroller.preferredScrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
            let widths = ColumnFit.widths(min: columns.map { max($0.min, $0.headerWidth) }, ideal: columns.map(\.ideal), rank: columns.map(\.rank),
                                          spacing: spacing, available: area.size.width - inset * 2 - gutter)
            let placed = zip(columns, widths).compactMap { column, width in width.map { Placed(column: column, width: $0) } }
            let hidden = zip(columns, widths).filter { $0.1 == nil }.map(\.0.name)
            VStack(spacing: 0) {
                header(placed, hidden: hidden).padding(.trailing, gutter)
                Rectangle().fill(Theme.border).frame(height: 0.7)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 0) {
                            Color.clear.frame(height: 0).id(Anchor.top)
                            // One child for each row keeps the heights uniform, so the length of the list is known before every row is drawn.
                            LazyVStack(spacing: 0) {
                                ForEach(rows) { row in
                                    VStack(spacing: 0) {
                                        DataTableRow(cells: placed.map { ($0.id, $0.width, $0.column.cell(row)) }, inset: inset, spacing: spacing, height: rowHeight,
                                                     selected: selection?.wrappedValue == row.id, interactive: selection != nil || activate != nil) {
                                            focused = true
                                            selection?.wrappedValue = row.id
                                            activate?(row)
                                        }
                                        if expanded == row.id, let detail {
                                            detail(row).padding(.horizontal, inset).padding(.vertical, 12)
                                                .frame(maxWidth: .infinity, alignment: .leading).background(Theme.layer.opacity(0.4))
                                        }
                                        Rectangle().fill(Theme.border.opacity(0.55)).frame(height: 0.7).padding(.horizontal, inset)
                                    }.id(row.id)
                                }
                            }
                        }
                    }
                    .onChange(of: position) { proxy.scrollTo(Anchor.top, anchor: .top) }
                    // After a row is chosen, the arrow keys move the selection and keep it in view. Escape clears it.
                    .focusable(selection != nil).focusEffectDisabled().focused($focused)
                    .onKeyPress(keys: [.upArrow, .downArrow, .escape]) { press in
                        guard let selection, let cursor else { return .ignored }
                        if press.key == .escape {
                            selection.wrappedValue = nil
                            return .handled
                        }
                        // The chosen row can be on another page after the order or the data changed.
                        guard let index = order.firstIndex(of: cursor) else { return .ignored }
                        let next = index + (press.key == .downArrow ? 1 : -1)
                        if order.indices.contains(next) {
                            self.cursor = order[next]
                            selection.wrappedValue = order[next]
                            proxy.scrollTo(order[next])
                        }
                        return .handled
                    }
                }
            }
        }
        .onChange(of: rows.map(\.id), initial: true) { order = $1 }
        .onChange(of: selection?.wrappedValue, initial: true) { cursor = $1 ?? nil }
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.border, lineWidth: 0.7).allowsHitTesting(false) }
        .overlay { if rows.isEmpty && !emptyText.isEmpty { Text(emptyText).foregroundStyle(Theme.muted) } }
    }

    private func header(_ placed: [Placed], hidden: [String]) -> some View {
        HStack(alignment: .center, spacing: spacing) {
            ForEach(placed) { item in
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(item.column.titles.indices, id: \.self) { line in
                        HStack(spacing: 4) {
                            ForEach(item.column.titles[line].indices, id: \.self) { index in
                                if index > 0 { Text(verbatim: "/").foregroundStyle(Theme.muted.opacity(0.6)) }
                                SortTitle(title: item.column.titles[line][index], sort: $sort)
                            }
                        }
                    }
                }.frame(width: item.width, alignment: .leading)
            }
        }
        .font(Theme.small).padding(.horizontal, inset).padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .trailing) {
            if !hidden.isEmpty {
                let note = String(localized: "窗口较窄，已隐藏：\(hidden.formatted(.list(type: .and).locale(AppLanguage.locale)))")
                Image(systemName: "ellipsis").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted)
                    .frame(width: 22, height: 22).contentShape(Rectangle()).padding(.trailing, 4)
                    .help(note).accessibilityLabel(note)
            }
        }
        .background(Theme.layer.opacity(0.45))
    }
}

private struct SortTitle<Key: Hashable>: View {
    let title: ColumnTitle<Key>
    @Binding var sort: TableSort<Key>
    @State private var hovering = false

    var body: some View {
        if title.key == nil {
            Text(title.text).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
        } else {
            let active = title.key == sort.key
            Button { sort.choose(title) } label: {
                HStack(spacing: 2) {
                    Text(title.text).fontWeight(active ? .semibold : .regular).lineLimit(1).fixedSize()
                    if active {
                        Image(systemName: sort.ascending ? "chevron.up" : "chevron.down").font(.system(size: 7, weight: .bold))
                    }
                }
                .foregroundStyle(active ? Theme.accent : hovering ? Theme.ink : Theme.muted).contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(false).onHover { hovering = $0 }
            .help(String(localized: "点击排序，再次点击切换升序或降序"))
            .accessibilityAddTraits(active ? .isSelected : [])
        }
    }
}

private struct DataTableRow: View {
    let cells: [(id: String, width: CGFloat, view: AnyView)]
    let inset: CGFloat, spacing: CGFloat, height: CGFloat
    let selected: Bool
    let interactive: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let line = HStack(spacing: spacing) {
            ForEach(cells, id: \.id) { cell in cell.view.frame(width: cell.width, alignment: .leading) }
        }
        .padding(.horizontal, inset).frame(minHeight: height).frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Theme.selection : hovering && interactive ? Theme.layer.opacity(0.6) : .clear)
        .overlay(alignment: .leading) { if selected { Rectangle().fill(Theme.accent).frame(width: 3) } }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // A control inside a cell keeps its own click. The rest of the row answers as one button.
        if interactive {
            Button(action: action) { line }.buttonStyle(RowPress()).focusable(false).accessibilityAddTraits(selected ? [.isSelected] : [])
        } else {
            line.accessibilityElement(children: .combine)
        }
    }

    private struct RowPress: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label.opacity(configuration.isPressed ? 0.8 : 1) }
    }
}
