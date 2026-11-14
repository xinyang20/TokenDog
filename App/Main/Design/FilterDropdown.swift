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

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(Theme.label).foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: labelWidth, alignment: .leading)
            ThemedMenu(title: title, value: value, minWidth: 232, arrowEdge: .top, entries: entries) { open, hovering in
                DropdownField(text: value, active: selected != nil, wraps: true, open: open, hovering: hovering)
            }
        }
    }

    private func entries() -> [DropdownEntry] {
        let first = DropdownEntry(id: "all", title: all, selected: selected == nil) { select(nil) }
        func entry(_ item: Item) -> DropdownEntry {
            DropdownEntry(id: "item:" + item.id, title: item.title, selected: item.id == selected) { select(item.id) }
        }
        if groups.isEmpty { return [first] + items.map(entry) }
        return [first] + groups.map { DropdownEntry(id: "group:" + $0.id, title: $0.id, children: $0.items.map(entry)) }
    }
}
