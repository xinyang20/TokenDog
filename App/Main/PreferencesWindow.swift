import SwiftUI
import ServiceManagement
import TokenDogCore

struct PreferencesWindow: View {
    @ObservedObject var store: DesktopStore
    @ObservedObject private var quotas = QuotaCenter.shared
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
                Card {
                    Toggle("隐藏 Codex 自动审核会话", isOn: $store.hidesCodexAutoReview)
                }
                MenuBarSettings(store: store, quotas: quotas)
                Card {
                    @Bindable var appearance = AppearanceSettings.shared
                    VStack(alignment: .leading, spacing: 12) {
                        Text("主题包")
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                            ForEach(ThemePack.allCases, id: \.self) { pack in
                                ThemePackTile(pack: pack, accent: appearance.accentChoice == .automatic ? Theme.style(for: pack).accent
                                                : Theme.palette(for: appearance.accentChoice),
                                              selected: appearance.pack == pack) { appearance.pack = pack }
                            }
                        }
                        Text("主题色")
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 72), spacing: 6)], alignment: .leading, spacing: 6) {
                            ForEach(AccentChoice.allCases, id: \.self) { choice in
                                let selected = appearance.accentChoice == choice
                                Button { appearance.accentChoice = choice } label: {
                                    VStack(spacing: 3) {
                                        Circle().fill(Theme.palette(for: choice).accent)
                                            .frame(width: 16, height: 16)
                                            .overlay {
                                                if selected { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.surface) }
                                            }
                                        Text(choice.label).font(Theme.small).lineLimit(1).minimumScaleFactor(0.8)
                                    }
                                    .padding(.vertical, 4).frame(maxWidth: .infinity)
                                    .background(selected ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 7))
                                    .contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityLabel(choice.label)
                                    .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                        LabeledContent("外观") {
                            SegmentStrip(options: DisplayAppearance.allCases, value: $appearance.mode) { $0.title }
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("选择器玻璃效果") {
                            SegmentStrip(options: SelectorGlassMode.allCases, value: $glassMode) { $0.title }
                        }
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
                    LabeledContent("数量单位") {
                        SegmentStrip(options: TokenUnits.allCases, value: $display.units) { $0.title }
                    }
                }
                Card {
                    Toggle("隐藏 Dock 栏图标", isOn: $store.hideDockIcon)
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("显示灵动岛", isOn: $store.islandEnabled)
                        if store.islandEnabled {
                            ThemedPicker("形状", selection: $islandShape, values: IslandShape.allCases) { $0.title }
                            let options = quotas.menuQuotaOptions(at: .now)
                            HStack(alignment: .top, spacing: 20) {
                                MenuMetricSlot(title: String(localized: "左侧"), choice: $store.islandConfiguration.left, options: options)
                                MenuMetricSlot(title: String(localized: "右侧"), choice: $store.islandConfiguration.right, options: options)
                            }
                        }
                    }
                }
                Card {
                    @Bindable var display = NumberDisplay.shared
                    VStack(alignment: .leading) {
                        LabeledContent("额度显示") {
                            SegmentStrip(options: [false, true], value: $display.showsRemaining) { $0 ? String(localized: "剩余") : String(localized: "已使用") }
                        }
                        ThemedPicker("自动关注的服务", selection: $quotas.pinned,
                                     options: [.init(value: "", title: String(localized: "自动选择"))]
                                        + QuotaProvider.allCases.map { .init(value: $0.rawValue, title: $0.label) }
                                        + [.init(value: "codex", title: "Codex"), .init(value: "cursor", title: "Cursor"), .init(value: "claude", title: "Claude")])
                    }
                }
            }
            case .prices: pane {
                PageHeading(title: String(localized: "模型价目"), subtitle: String(localized: "每百万 token 的标准价。先预览差异，再确认重算。"))
                Toggle("每天自动更新公开价目", isOn: $store.automaticPrices)
                if !store.priceUpdateStatus.isEmpty { Text(store.priceUpdateStatus).font(Theme.small) }
                Toggle("读取汇率", isOn: $store.readsRates)
                LabeledContent("金额币种") {
                    SegmentStrip(options: MoneyMode.allCases, value: $store.moneyMode,
                                 disabled: { $0 != .automatic && store.monthlyRates.isEmpty }) { $0.title }
                }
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
                        Toggle("打开主窗口或菜单栏面板时刷新", isOn: $store.refreshOnOpen)
                        Text("按平台分别计时：Devin 和 Cursor 超过 5 分钟，其他平台超过 1 分钟时刷新。").font(Theme.small).foregroundStyle(Theme.muted)
                    }
                }
                Card { ThemedPicker("刷新账户额度", selection: $quotas.minutes, values: [0, 5, 15, 30]) {
                    $0 == 0 ? String(localized: "仅手动") : String(localized: "\($0) 分钟")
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

private struct ThemePackTile: View {
    let pack: ThemePack
    let accent: Theme.AccentPalette
    let selected: Bool
    let action: () -> Void
    var body: some View {
        let style = Theme.style(for: pack)
        let corner = min(style.radius, 12) / 3
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 0) {
                    style.rail.frame(width: 20)
                    Rectangle().fill(style.border).frame(width: 1)
                    VStack(alignment: .leading, spacing: 5) {
                        Capsule().fill(style.ink).frame(width: 48, height: 5)
                        Capsule().fill(style.muted).frame(width: 30, height: 4)
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: corner)
                                .fill(LinearGradient(colors: [accent.heroStart, accent.heroEnd], startPoint: .topLeading, endPoint: .bottomTrailing))
                                .overlay(alignment: .bottomLeading) { Capsule().fill(accent.heroAccent).frame(width: 16, height: 3).padding(4) }
                            RoundedRectangle(cornerRadius: corner).fill(style.surface)
                                .overlay { RoundedRectangle(cornerRadius: corner).strokeBorder(style.border, lineWidth: 1) }
                                .overlay(alignment: .bottomLeading) { Capsule().fill(accent.accent).frame(width: 16, height: 3).padding(4) }
                        }.frame(height: 22)
                    }.padding(8).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 64).background(style.background)
                .clipShape(RoundedRectangle(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(style.border, lineWidth: 1) }
                Text(pack.title).font(.system(size: 13, weight: selected ? .semibold : .regular, design: style.titleDesign))
                    .foregroundStyle(selected ? Theme.accent : Theme.ink).lineLimit(1).padding(.leading, 2)
            }
            .padding(6)
            .background(selected ? Theme.selection : .clear, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? Theme.accent : .clear, lineWidth: 1.5) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(pack.title).accessibilityAddTraits(selected ? .isSelected : [])
    }
}
