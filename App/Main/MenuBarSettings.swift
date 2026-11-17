import SwiftUI
import TokenDogCore

struct MenuBarSettings: View {
    @ObservedObject var store: DesktopStore
    @ObservedObject var quotas: QuotaCenter

    var body: some View {
        let options = quotas.menuQuotaOptions(at: .now)
        Card {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("显示菜单栏入口", isOn: $store.menuBarEnabled)
                    .font(Theme.heading)
                    .accessibilityHint("控制整个菜单栏入口")
                HStack(spacing: 20) {
                    ThemedPicker("图标", selection: $store.menuConfiguration.icon, options:
                        [.init(value: MenuIconChoice.dog, title: "TokenDog"), .init(value: .paw, title: String(localized: "爪印"))]
                        + (store.menuConfiguration.commonTool.map { [.init(value: MenuIconChoice.tool($0), title: $0.label)] } ?? [])
                        + [.init(value: .hidden, title: String(localized: "隐藏图标"), disabled: store.menuConfiguration.metrics.isEmpty)])
                    .frame(maxWidth: .infinity, alignment: .leading)
                    LabeledContent("指标排列") {
                        SegmentStrip(options: [false, true], value: $store.menuConfiguration.stacked) {
                            $0 ? String(localized: "上下两行") : String(localized: "单行")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                HStack(alignment: .top, spacing: 20) {
                    MenuMetricSlot(title: String(localized: "第一项"), choice: $store.menuConfiguration.first, options: options)
                    MenuMetricSlot(title: String(localized: "第二项"), choice: $store.menuConfiguration.second, options: options)
                }
                Divider()
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("关注的额度").font(Theme.label.weight(.semibold))
                        Text("菜单栏面板和灵动岛共用").font(Theme.small).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Toggle("自动选择", isOn: Binding(get: { quotas.trackedMenuQuotas == nil }, set: {
                        quotas.setTrackedMenuQuotas($0 ? nil : [])
                    }))
                }
                if let selected = quotas.trackedMenuQuotas {
                    Text("已选 \(selected.count) / 3").font(Theme.small).foregroundStyle(Theme.muted)
                    let available = Set(options.map(\.id))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 205), alignment: .leading)], alignment: .leading) {
                        ForEach(options) { option in
                            trackingToggle(option.title, id: option.id, selected: selected)
                        }
                        ForEach(selected.filter { !available.contains($0) }, id: \.self) { id in
                            trackingToggle(id.unavailableTitle, id: id, selected: selected)
                        }
                    }
                    if options.isEmpty && selected.isEmpty {
                        Text("读取额度后可选择要关注的窗口。").font(Theme.small).foregroundStyle(Theme.muted)
                    }
                }
            }
        }
    }

    private func trackingToggle(_ title: String, id: MenuQuotaID, selected: [MenuQuotaID]) -> some View {
        Toggle(title, isOn: Binding(get: { selected.contains(id) }, set: { enabled in
            let current = quotas.trackedMenuQuotas ?? []
            quotas.setTrackedMenuQuotas(enabled ? current + [id] : current.filter { $0 != id })
        }))
        .toggleStyle(.checkbox).tint(Theme.accent)
        .disabled(selected.count >= 3 && !selected.contains(id))
    }
}

struct MenuMetricSlot: View {
    let title: String
    @Binding var choice: MenuMetricChoice?
    let options: [MenuQuotaOption]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.label.weight(.semibold)).foregroundStyle(Theme.ink)
            MenuMetricSettings(choice: $choice, options: options)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
    }
}

private struct MenuMetricSettings: View {
    @Binding var choice: MenuMetricChoice?
    let options: [MenuQuotaOption]

    var body: some View {
        LabeledContent(String(localized: "指标")) {
            ThemedMenu(title: String(localized: "指标"), value: title, entries: entries) { open, hovering in
                DropdownField(text: title, open: open, hovering: hovering)
            }
        }
        if let period {
            ThemedPicker("时段", selection: Binding(get: { period }, set: { changePeriod($0) }), values: MenuPeriod.allCases) { $0.title }
        }
        switch choice {
        case .tokens, .dollars, .speed:
            ThemedPicker("工具", selection: Binding(get: { choice?.tool }, set: { changeTool($0) }),
                         values: [nil] + SourceKind.allCases.map(Optional.some)) { $0?.label ?? String(localized: "全部工具") }
        default:
            EmptyView()
        }
    }

    private func entries() -> [DropdownEntry] {
        func usage(_ id: String, _ name: String, matches: Bool, separated: Bool = false, make: @escaping () -> MenuMetricChoice) -> DropdownEntry {
            DropdownEntry(id: id, title: name, selected: matches, separated: separated) { choice = make() }
        }
        return [
            DropdownEntry(id: "none", title: String(localized: "无"), selected: choice == nil) { choice = nil },
            usage("tokens", String(localized: "Token 用量"), matches: { if case .tokens = choice { true } else { false } }(), separated: true) {
                .tokens(period ?? .today, choice?.tool)
            },
            usage("dollars", String(localized: "API 等价值"), matches: { if case .dollars = choice { true } else { false } }()) {
                .dollars(period ?? .today, choice?.tool)
            },
            usage("speed", String(localized: "输出速度"), matches: { if case .speed = choice { true } else { false } }()) { .speed(choice?.tool) },
            quotaEntry(String(localized: "额度百分比"), field: \.percentText, make: MenuMetricChoice.percent, separated: true),
            quotaEntry(String(localized: "重置倒计时"), field: \.countdownText, make: MenuMetricChoice.reset),
            quotaEntry(String(localized: "余额"), field: \.balanceText, make: MenuMetricChoice.balance),
        ]
    }

    private var period: MenuPeriod? {
        switch choice {
        case .tokens(let period, _), .dollars(let period, _): period
        default: nil
        }
    }

    private var title: String {
        switch choice {
        case .tokens: return String(localized: "Token 用量")
        case .dollars: return String(localized: "API 等价值")
        case .speed: return String(localized: "输出速度")
        case .percent(let id): return quotaTitle(String(localized: "额度百分比"), id)
        case .reset(let id): return quotaTitle(String(localized: "重置倒计时"), id)
        case .balance(let id): return quotaTitle(String(localized: "余额"), id)
        case nil: return String(localized: "无")
        }
    }

    private func quotaTitle(_ metric: String, _ id: MenuQuotaID) -> String {
        let option = options.first { $0.id == id }
        return metric + " · " + (option?.title ?? String(localized: "\(id.tool?.label ?? id.provider)（暂不可用）"))
    }

    private func quotaEntry(_ title: String, field: KeyPath<MenuQuotaOption, String?>,
                            make: @escaping (MenuQuotaID) -> MenuMetricChoice, separated: Bool = false) -> DropdownEntry {
        let children = options.filter { $0[keyPath: field] != nil }.enumerated().map { index, option in
            DropdownEntry(id: title + String(index), title: option.title, selected: choice == make(option.id)) { choice = make(option.id) }
        }
        return DropdownEntry(id: title, title: title, separated: separated, children: children)
    }

    private func changePeriod(_ period: MenuPeriod) {
        switch choice {
        case .tokens(_, let source): choice = .tokens(period, source)
        case .dollars(_, let source): choice = .dollars(period, source)
        default: break
        }
    }

    private func changeTool(_ source: SourceKind?) {
        switch choice {
        case .tokens(let period, _): choice = .tokens(period, source)
        case .dollars(let period, _): choice = .dollars(period, source)
        case .speed: choice = .speed(source)
        default: break
        }
    }
}
