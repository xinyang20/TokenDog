import SwiftUI
import ServiceManagement
import TokenDogCore

struct PreferencesWindow: View {
    @ObservedObject var store: DesktopStore
    @ObservedObject private var quotas = QuotaCenter.shared
    @AppStorage("islandLeftMetric", store: DemoMode.defaults) private var leftMetric = IslandMetric.today
    @AppStorage("islandRightMetric", store: DemoMode.defaults) private var rightMetric = IslandMetric.cost
    @AppStorage("islandShape", store: DemoMode.defaults) private var islandShape = IslandShape.automatic
    @AppStorage("selectorGlassMode", store: DemoMode.defaults) private var glassMode = SelectorGlassMode.system
    @AppStorage("selectorTransparency", store: DemoMode.defaults) private var glassTransparency = 0.65
    @State private var editingPrices = false
    @State private var enabledLogin = false
    @State private var loginInfo: String?
    @State private var priceSearch = ""
    @State private var showsRates = true
    @State private var priceVersion = ""
    @State private var section = SettingSection.sources
    init(store: DesktopStore, section: SettingSection = .sources) {
        self.store = store
        _section = State(initialValue: section)
    }
    enum SettingSection: String, CaseIterable {
        case sources, accounts, display, prices, general
        var title: String {
            switch self {
            case .sources: String(localized: "数据来源")
            case .accounts: String(localized: "联网额度")
            case .display: String(localized: "显示")
            case .prices: String(localized: "价目")
            case .general: String(localized: "通用")
            }
        }
        var icon: String {
            switch self {
            case .sources: "externaldrive"
            case .accounts: "key"
            case .display: "menubar.rectangle"
            case .prices: "tag"
            case .general: "gearshape"
            }
        }
    }
    private var sidebarWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let label = SettingSection.allCases.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return max(155, ceil(label) + 100)
    }
    var body: some View {

        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                BrandLockup(compact: true).padding(.bottom, 14).padding(.leading, 7)
                ForEach(SettingSection.allCases, id: \.self) { item in
                    NavigationItem(title: item.title, icon: item.icon, selected: section == item) { section = item }
                }
                Spacer()
            }.padding(12).frame(width: sidebarWidth).frame(maxHeight: .infinity).background(Theme.rail)
            Rectangle().fill(Theme.border).frame(width: 1)
            Group {
                switch section {

            case .sources: pane { SourcesView(store: store) }
            case .accounts: pane { QuotaConnections(center: quotas) }
            case .display: pane {
                PageHeading(title: String(localized: "显示"), subtitle: String(localized: "主题、外观与桌面入口"))
                MenuBarSettings(store: store, quotas: quotas)
                Card {
                    @Bindable var appearance = AppearanceSettings.shared
                    VStack(alignment: .leading, spacing: 12) {
                        Picker("主题包", selection: $appearance.pack) {
                            ForEach(ThemePack.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.pickerStyle(.segmented)
                        HStack(spacing: 8) {
                            Text("主题色")
                            ForEach(AccentChoice.allCases, id: \.self) { choice in
                                let selected = appearance.accentChoice == choice
                                Button { appearance.accentChoice = choice } label: {
                                    VStack(spacing: 3) {
                                        Circle().fill(Theme.palette(for: choice).accent)
                                            .frame(width: 16, height: 16)
                                            .overlay {
                                                if selected { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.surface) }
                                            }
                                        Text(choice.label).font(Theme.small)
                                    }
                                    .padding(.vertical, 4).frame(minWidth: 44)
                                    .background(selected ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 7))
                                    .contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityLabel(choice.label)
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                        Picker("外观", selection: $appearance.mode) {
                            ForEach(DisplayAppearance.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.pickerStyle(.segmented)
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        Picker("选择器玻璃效果", selection: $glassMode) {
                            ForEach(SelectorGlassMode.allCases, id: \.self) { Text($0.title).tag($0) }
                        }.pickerStyle(.segmented)
                        if glassMode == .custom {
                            HStack {
                                Text("透明度")
                                Slider(value: $glassTransparency, in: 0...1, step: 0.05).accessibilityLabel("选择器透明度")
                                Text(glassTransparency.formatted(.percent)).monospacedDigit()
                            }
                        }
                    }
                }
                Card {
                    @Bindable var display = NumberDisplay.shared
                    Picker("数量单位", selection: $display.units) {
                        ForEach(TokenUnits.allCases, id: \.self) { Text($0.title).tag($0) }
                    }.pickerStyle(.segmented)
                }
                Card {
                    Toggle("隐藏 Dock 栏图标", isOn: $store.hideDockIcon)
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("显示灵动岛", isOn: $store.islandEnabled)
                        if store.islandEnabled {
                            Picker("形状", selection: $islandShape) { ForEach(IslandShape.allCases, id: \.self) { Text($0.title).tag($0) } }
                            Picker("左侧", selection: $leftMetric) { ForEach(IslandMetric.allCases, id: \.self) { Text($0.title).tag($0) } }
                            Picker("右侧", selection: $rightMetric) { ForEach(IslandMetric.allCases, id: \.self) { Text($0.title).tag($0) } }
                        }
                    }
                }
                Card {
                    @Bindable var display = NumberDisplay.shared
                    VStack(alignment: .leading) {
                        Picker("额度显示", selection: $display.showsRemaining) { Text("已使用").tag(false); Text("剩余").tag(true) }.pickerStyle(.segmented)
                        Picker("自动关注的服务", selection: $quotas.pinned) {
                            Text("自动选择").tag("")
                            ForEach(QuotaProvider.allCases, id: \.self) { Text($0.label).tag($0.rawValue) }
                            Text("Codex").tag("codex"); Text("Cursor").tag("cursor")
                        }
                    }
                }
            }
            case .prices: pane {
                PageHeading(title: String(localized: "模型价目"), subtitle: String(localized: "每百万 token 的标准价。先预览差异，再确认重算。"))
                Toggle("每天自动更新公开价目", isOn: $store.automaticPrices)
                if !store.priceUpdateStatus.isEmpty { Text(store.priceUpdateStatus).font(Theme.small) }
                Toggle("读取汇率", isOn: $store.readsRates)
                Picker("金额币种", selection: $store.moneyMode) {
                    ForEach(MoneyMode.allCases, id: \.self) { mode in
                        Text(mode.title).tag(mode).disabled(mode != .automatic && store.monthlyRates.isEmpty)
                    }
                }.pickerStyle(.segmented)
                if !store.fxStatus.isEmpty { Text(store.fxStatus).foregroundStyle(Theme.warning) }
                if let latest = store.monthlyRates.first {
                    DisclosureGroup(String(localized: "月汇率 · \(latest.month) · 最近读取 \(windowDate(store.monthlyRates.map(\.fetched).max()))"), isExpanded: $showsRates) {
                        ForEach(store.monthlyRates, id: \.month) { item in
                            Text(String(localized: "\(item.month)　1 USD = \(item.rate.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(4)))) CNY　\(String(item.days)) 个发布日"))
                                .help(item.first + " — " + item.last + " · " + item.source.absoluteString)
                        }
                    }
                } else { Text("尚无月汇率，美元和人民币分别显示。").font(Theme.small) }
                HStack { TextField("搜索模型", text: $priceSearch).textFieldStyle(.roundedBorder)
                    Button("更新公开价目…") { editingPrices = true }.disabled(DemoMode.isEnabled)
                    Button("全部重算") { Task { await store.reprice(all: true) } }.disabled(store.repricing)
                    if store.repricing { ProgressView(value: store.repricingFraction).accessibilityLabel("正在重算") }
                }
                Card {
                    Grid(alignment: .leading, horizontalSpacing: 15, verticalSpacing: 8) {
                        GridRow { Text("模型"); Text("输入"); Text("缓存读"); Text("输出"); Text("来源") }.font(Theme.small.bold())
                        ForEach(PriceBook.catalogModels.filter { priceSearch.isEmpty || $0.localizedCaseInsensitiveContains(priceSearch) }.prefix(100), id: \.self) { model in
                            if let price = PriceBook.rates(model: model) {
                                GridRow {
                                    Text(model).lineLimit(1); Text(price.inputPerMillion.formatted(.number.locale(AppLanguage.locale)))
                                    Text(price.cacheReadPerMillion?.formatted(.number.locale(AppLanguage.locale)) ?? "—"); Text(price.outputPerMillion.formatted(.number.locale(AppLanguage.locale)))
                                    if price.sourceURL.scheme == "https" { Link(price.currency, destination: price.sourceURL) } else { Text(String(localized: "手动 · \(price.currency)")) }
                                }.font(Theme.small).monospacedDigit()
                            }
                        }
                    }.id(priceVersion)
                }
            }
            case .general: pane {
                PageHeading(title: String(localized: "通用"), subtitle: String(localized: "账户额度的刷新独立于本地文件扫描。"))
                Card { LanguagePreference() }
                Card {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("打开主窗口、菜单栏面板或灵动岛时刷新", isOn: $store.refreshOnOpen)
                        Text("按平台分别计时：Devin 和 Cursor 超过 5 分钟，其他平台超过 1 分钟时刷新。").font(Theme.small).foregroundStyle(Theme.muted)
                    }
                }
                Card { Picker("刷新账户额度", selection: $quotas.minutes) {
                    Text("仅手动").tag(0)
                    ForEach([5,15,30], id: \.self) { Text("\($0) 分钟").tag($0) }
                } }
                Card {
                    VStack(alignment: .leading) {
                        Toggle("登录时启动 TokenDog", isOn: Binding(get: { enabledLogin }, set: { value in
                            do {
                                if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                                enabledLogin = SMAppService.mainApp.status == .enabled
                                loginInfo = SMAppService.mainApp.status == .requiresApproval ? String(localized: "请在系统设置的「登录项」中允许启动。") : nil
                            } catch { loginInfo = String(localized: "无法修改登录项。请在系统设置中检查 TokenDog 的权限。") }
                        })).disabled(DemoMode.isEnabled)
                        if let loginInfo { Text(loginInfo).font(Theme.label) }
                    }
                }
            }
        }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 840, height: 590).tint(Theme.accent)
        .onAppear { if !DemoMode.isEnabled { enabledLogin = SMAppService.mainApp.status == .enabled } }
        .sheet(isPresented: $editingPrices) { PriceUpdateView { await store.reprice(); priceVersion = PriceBook.catalogVersion } }
    }
    private func pane<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacing) { content() }.padding(Theme.pagePadding).frame(maxWidth: .infinity, alignment: .leading)
        }.background(Theme.background)
    }
}
