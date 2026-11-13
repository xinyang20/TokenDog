import SwiftUI
import TokenDogCore

struct WindowFilterBar: View {
    @ObservedObject var store: DesktopStore
    @State private var showing = false
    var body: some View {
        HStack(spacing: 2) {
            ForEach(DatePreset.allCases.filter { $0.toolbarSlot == $0 }, id: \.self) { preset in
                let active = preset == store.filter.preset.toolbarSlot
                let next = preset.selecting(from: store.filter.preset)
                SelectorItem(title: label(active ? store.filter.preset : preset), active: active, widthTitle: label(preset)) {
                    store.filter.preset = next
                    store.filter.focusedDate = nil
                    if preset == .custom { showing = true }
                }.help((preset == .week || preset == .month) ? "点击切换到" + next.rawValue : label(preset))
            }
            Divider().frame(height: 14).padding(.horizontal, 3)
            Button {
                showing.toggle()
            } label: {
                Image(systemName: "line.3.horizontal.decrease").frame(width: 31, height: 25)
                    .foregroundStyle(Theme.accent).contentShape(Capsule())
            }
            .buttonStyle(.plain).accessibilityLabel("筛选").help("筛选用量")
            .popover(isPresented: $showing) { FilterPanel(store: store, query: store.query) }
        }.font(Theme.small.weight(.medium)).padding(3).modifier(SelectorTrack()).fixedSize()
            .onChange(of: store.filter.preset) { _, preset in
                store.filter.focusedDate = nil
                if preset == .custom { showing = true }
            }
    }
    private func label(_ p: DatePreset) -> String {
        switch p {
        case .week: "7 天"
        case .month: "30 天"
        case .year: "今年"
        default: p.rawValue
        }
    }
}

private struct FilterPanel: View {
    @ObservedObject var store: DesktopStore
    @ObservedObject var query: ViewQueries
    private enum Boundary { case start, end }
    @State private var editingDate: Boundary?
    private enum Order: String, CaseIterable { case recent = "最近使用", name = "拼音 A–Z" }
    @AppStorage("filter.choiceOrder", store: DemoMode.defaults) private var order = Order.recent
    private struct Request: Equatable {
        let interval: DateInterval?
        let revision: Int
        let service: ObjectIdentifier?
    }
    private var request: Request {
        Request(interval: store.filter.ledger().interval, revision: store.revision, service: store.queryService.map(ObjectIdentifier.init))
    }
    private typealias Option = FilterDropdown.Item
    private func sorted(_ items: [Option]) -> [Option] {
        items.sorted { a, b in
            if order == .recent, a.last != b.last { return (a.last ?? .distantPast) > (b.last ?? .distantPast) }
            let comparison = a.title.compare(b.title, options: [.caseInsensitive, .numeric], range: nil,
                                             locale: Locale(identifier: "zh_CN@collation=pinyin"))
            return comparison == .orderedSame ? a.id < b.id : comparison == .orderedAscending
        }
    }
    private func options(_ dim: LedgerDimension) -> [Option] {
        let rows = query.choicesInterval == request.interval ? query.choices[dim] ?? [] : []
        if dim == .source {
            return sorted(SourceKind.allCases.map { source in
                Option(id: source.rawValue, title: source.label, last: rows.first { $0.key == source.rawValue }?.lastActive)
            })
        }
        var items = rows.map { row in
            let title: String = switch dim {
            case .model: ShortFormat.model(row.displayName)
            case .project: row.displayName.isEmpty ? "未归属" : row.displayName
            case .provider: channelTitle(row.displayName)
            case .source: row.displayName
            }
            return Option(id: row.key, title: title, last: row.lastActive)
        }
        if dim == .project {
            let names = Dictionary(grouping: items, by: \.title)
            items = items.map { item in
                guard names[item.title, default: []].count > 1, item.id.hasPrefix("/") else { return item }
                return Option(id: item.id, title: item.id, last: item.last)
            }
        }
        return sorted(items)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("筛选用量").font(Theme.heading)
            HStack {
                Text("选项排序").font(Theme.label).foregroundStyle(Theme.muted)
                    .frame(width: 52, alignment: .leading)
                SegmentStrip(options: Order.allCases, value: $order, name: { $0.rawValue })
            }.help("工具、项目和模型的排列顺序")
            dropdown("工具", .source, selected: store.filter.source?.rawValue) {
                store.filter.source = $0.flatMap(SourceKind.init(rawValue:))
            }
            dropdown("项目", .project, selected: store.filter.project) { store.filter.project = $0 }
            dropdown("模型", .model, selected: store.filter.model.map(FilterModel.family)) { key in
                var filter = store.filter
                filter.model = key
                filter.includesModelVariants = key != nil
                store.filter = filter
            }
            dropdown("计费渠道", .provider, selected: store.filter.billingChannel) { store.filter.billingChannel = $0 }
            Toggle("只看 Grok Bot 活动", isOn: $store.filter.grokBotOnly)
            if store.filter.preset == .custom {
                HStack {
                    boundary(.start, title: "开始", date: store.filter.start)
                    Spacer(minLength: 4)
                    boundary(.end, title: "结束", date: store.filter.end)
                }
                if let editingDate {
                    CalendarEditor(initial: editingDate == .start ? store.filter.start : store.filter.end) { day in
                        var filter = store.filter
                        if editingDate == .start {
                            filter.start = day
                            filter.end = max(filter.end, day)
                        } else {
                            filter.end = day
                            filter.start = min(filter.start, day)
                        }
                        filter.focusedDate = nil
                        store.filter = filter
                        self.editingDate = nil
                    }.id(editingDate)
                }
            }
            Button("清除筛选") {
                store.filter.source = nil
                store.filter.project = nil
                store.filter.billingChannel = nil
                store.filter.model = nil
                store.filter.focusedDate = nil
                store.filter.grokBotOnly = false
            }
            .buttonStyle(DashboardButton())
        }.tint(Theme.accent).padding(Theme.padding).frame(width: 300).background(Theme.background)
            .task(id: request) { if let service = store.queryService { await query.loadChoices(service: service, interval: request.interval) } }
    }
    private func boundary(_ side: Boundary, title: String, date: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.small).foregroundStyle(Theme.muted)
            CalendarFieldButton(title: title, date: date, showsLabel: false, active: editingDate == side) {
                editingDate = editingDate == side ? nil : side
            }
        }
    }
    private func dropdown(_ title: String, _ dimension: LedgerDimension, selected: String?, select: @escaping (String?) -> Void) -> some View {
        let items = options(dimension)
        let all = dimension == .source ? "所有工具" : "全部"
        let current = items.first { $0.id == selected }?.title ?? selected.map { value in
            switch dimension {
            case .model: ShortFormat.model(value)
            case .project: value.isEmpty ? "未归属" : value
            case .provider: channelTitle(value)
            case .source: SourceKind(rawValue: value)?.label ?? value
            }
        } ?? all
        let byVendor = dimension == .model ? Dictionary(grouping: items) { FilterModel.vendor($0.id) } : [:]
        let vendors = byVendor.map { vendor, rows in Option(id: vendor, title: vendor, last: rows.compactMap(\.last).max()) }
        let groups = sorted(vendors).map { FilterDropdown.Group(id: $0.id, items: byVendor[$0.id] ?? []) }
        return FilterDropdown(title: title, value: current, all: all, selected: selected, items: items, groups: groups, select: select)
    }
}

private func channelTitle(_ value: String) -> String {
    String(value.prefix { $0 != "（" && $0 != "(" }).trimmingCharacters(in: .whitespaces)
}

struct FilterChips: View {
    @ObservedObject var store: DesktopStore
    var body: some View {
        ViewThatFits(in: .horizontal) {
            labels
            ScrollView(.horizontal) { labels }
        }
    }
    private var labels: some View {
        HStack(spacing: 6) {
            if let s = store.filter.source { chip(s.label) { store.filter.source = nil } }
            if let p = store.filter.project {
                chip(
                    ShortFormat.project(
                        store.query.choices[.project]?.first { $0.key == p }?.displayName ?? p)
                ) { store.filter.project = nil }
            }
            if let m = store.filter.model { chip(ShortFormat.model(m)) { store.filter.model = nil } }
            if let c = store.filter.billingChannel { chip(channelTitle(c)) { store.filter.billingChannel = nil } }
            if store.filter.grokBotOnly { chip("Grok Bot") { store.filter.grokBotOnly = false } }
            if let time = store.filter.focusedDate {
                chip(
                    time.start.formatted(
                        date: .abbreviated, time: time.duration <= 3600 ? .shortened : .omitted)
                ) { store.filter.focusedDate = nil }
            }
        }
    }
    private func chip(_ title: String, _ clear: @escaping () -> Void) -> some View {
        Button(action: clear) {
            HStack(spacing: 5) {
                Text(title)
                Image(systemName: "xmark").font(.system(size: 9))
            }
            .font(Theme.small).padding(.horizontal, 9).padding(.vertical, 5).background(
                Theme.layer, in: Capsule())
        }
        .buttonStyle(.plain).foregroundStyle(Theme.ink)
    }
}

struct QueryNotice: View {
    let phase: QueryPhase
    var noun = "用量"
    var retry: () -> Void
    @Environment(\.openSettings) private var openSettings
    var body: some View {
        Card {
            HStack(spacing: Theme.padding) {
                if phase == .loading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: phase == .failed ? "exclamationmark.circle" : "tray").font(.title2)
                        .foregroundStyle(Theme.muted)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(
                        phase == .loading ? "正在读取\(noun)" : phase == .failed ? "\(noun)暂时无法读取" : "此范围还没有\(noun)"
                    ).font(Theme.heading)
                    Text(
                        phase == .loading
                            ? "可以继续切换页面，记录会在后台载入。"
                            : phase == .failed ? "请重新查询。如果问题持续，可在设置中检查数据来源。" : "试试更大的时间范围，或前往设置查看已启用的来源。"
                    )
                    .font(Theme.label).foregroundStyle(Theme.muted)
                }
                Spacer()
                if phase == .failed {
                    Button("重试", action: retry)
                } else if phase == .empty {
                    Button("打开设置") { openSettings() }
                }
            }.padding(.vertical, 10)
        }
    }
}
