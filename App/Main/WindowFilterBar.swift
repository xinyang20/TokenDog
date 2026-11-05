import SwiftUI
import TokenDogCore

struct WindowFilterBar: View {
    @ObservedObject var store: DesktopStore
    @State private var showing = false
    var body: some View {
        HStack(spacing: 2) {
            ForEach(DatePreset.allCases, id: \.self) { preset in
                let selected = preset == store.filter.preset
                Button {
                    store.filter.preset = preset
                    store.filter.focusedDate = nil
                    if preset == .custom { showing = true }
                } label: {
                    Text(label(preset)).padding(.horizontal, 9).frame(height: 25)
                        .foregroundStyle(selected ? Theme.accent : Theme.muted)
                        .background(selected ? Theme.surface : .clear, in: Capsule())
                }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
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
        }.font(Theme.small.weight(.medium)).padding(3).background(Theme.layer, in: Capsule())
            .overlay { Capsule().strokeBorder(Theme.border, lineWidth: 1).allowsHitTesting(false) }.fixedSize()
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
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("筛选用量").font(Theme.heading)
            Picker("工具", selection: $store.filter.source) {
                Text("所有工具").tag(nil as SourceKind?)
                ForEach(SourceKind.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
            }
            groupPicker("项目", .project, $store.filter.project)
            groupPicker("模型", .model, $store.filter.model)
            groupPicker("计费渠道", .provider, $store.filter.billingChannel)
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
        }.padding(Theme.padding).frame(width: 300).background(Theme.background)
            .task { if let service = store.queryService { await query.loadChoices(service: service) } }
    }
    private func boundary(_ side: Boundary, title: String, date: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.small).foregroundStyle(Theme.muted)
            CalendarFieldButton(title: title, date: date, showsLabel: false, active: editingDate == side) {
                editingDate = editingDate == side ? nil : side
            }
        }
    }
    private func groupPicker(_ label: String, _ dim: LedgerDimension, _ selection: Binding<String?>)
        -> some View
    {
        Picker(label, selection: selection) {
            Text("全部").tag(nil as String?)
            ForEach(query.choices[dim] ?? [], id: \.key) { row in
                Text(
                    dim == .project
                        ? ShortFormat.project(row.displayName)
                        : dim == .model ? ShortFormat.model(row.displayName) : row.displayName
                )
                .tag(Optional(row.key))
            }
        }
    }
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
            if let c = store.filter.billingChannel { chip(c) { store.filter.billingChannel = nil } }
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
