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
                    Picker("图标", selection: $store.menuConfiguration.icon) {
                        Text("TokenDog").tag(MenuIconChoice.dog)
                        Text("爪印").tag(MenuIconChoice.paw)
                        if let tool = store.menuConfiguration.commonTool {
                            Text(tool.label).tag(MenuIconChoice.tool(tool))
                        }
                        Text("隐藏图标").tag(MenuIconChoice.hidden)
                            .disabled(store.menuConfiguration.metrics.isEmpty)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Picker("指标排列", selection: $store.menuConfiguration.stacked) {
                        Text("单行").tag(false)
                        Text("上下两行").tag(true)
                    }.pickerStyle(.segmented)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                HStack(alignment: .top, spacing: 20) {
                    slot(String(localized: "第一项"), choice: $store.menuConfiguration.first, options: options)
                    slot(String(localized: "第二项"), choice: $store.menuConfiguration.second, options: options)
                }
                Divider()
                HStack {
                    Text("展开页关注的额度").font(Theme.label.weight(.semibold))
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

    private func slot(_ title: String, choice: Binding<MenuMetricChoice?>, options: [MenuQuotaOption]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(Theme.label.weight(.semibold)).foregroundStyle(Theme.ink)
            MenuMetricSettings(choice: choice, options: options)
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
            Menu {
                Button("无") { choice = nil }
                Divider()
                Button("Token 用量") { choice = .tokens(period ?? .today, choice?.tool) }
                Button("API 等价值") { choice = .dollars(period ?? .today, choice?.tool) }
                Button("输出速度") { choice = .speed(choice?.tool) }
                Divider()
                quotaMenu("额度百分比", field: \.percentText, make: MenuMetricChoice.percent)
                quotaMenu("重置倒计时", field: \.countdownText, make: MenuMetricChoice.reset)
                quotaMenu("余额", field: \.balanceText, make: MenuMetricChoice.balance)
            } label: { Text(title).lineLimit(1) }
            .fixedSize(horizontal: false, vertical: true)
        }
        if let period {
            Picker("时段", selection: Binding(get: { period }, set: { changePeriod($0) })) {
                ForEach(MenuPeriod.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
        switch choice {
        case .tokens, .dollars, .speed:
            Picker("工具", selection: Binding(get: { choice?.tool }, set: { changeTool($0) })) {
                Text("全部工具").tag(SourceKind?.none)
                ForEach(SourceKind.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
            }
        default:
            EmptyView()
        }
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

    private func quotaMenu(_ title: String, field: KeyPath<MenuQuotaOption, String?>,
                          make: @escaping (MenuQuotaID) -> MenuMetricChoice) -> some View {
        let available = options.filter { $0[keyPath: field] != nil }
        return Menu(title) {
            ForEach(available, id: \.id) { option in
                Button(option.title) { choice = make(option.id) }
            }
        }.disabled(available.isEmpty)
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
