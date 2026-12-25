import SwiftUI
import ServiceManagement
import TokenDogCore

struct PreferencesWindow: View {
    @ObservedObject var store: DesktopStore
    @ObservedObject private var quotas = QuotaCenter.shared
    @ObservedObject private var updates = UpdateCenter.shared
    @State private var section = SettingSection.sources
    init(store: DesktopStore, section: SettingSection = .sources) {
        self.store = store
        _section = State(initialValue: section)
    }
    enum SettingSection: String, CaseIterable {
        case sources, accounts, appearance, surfaces, prices, general
        var title: String {
            switch self {
            case .sources: String(localized: "数据来源")
            case .accounts: String(localized: "联网额度")
            case .appearance: String(localized: "外观")
            case .surfaces: String(localized: "菜单栏与灵动岛")
            case .prices: String(localized: "价目")
            case .general: String(localized: "通用")
            }
        }
        var icon: String {
            switch self {
            case .sources: "externaldrive"
            case .accounts: "key"
            case .appearance: "paintpalette"
            case .surfaces: "menubar.rectangle"
            case .prices: "tag"
            case .general: "gearshape"
            }
        }
    }
    private var sidebarWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: 13, weight: .semibold)
        let label = SettingSection.allCases.map { ($0.title as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return min(254, max(155, ceil(label) + 100))
    }
    var body: some View {
        if updates.isRequired { RequiredUpdateView(center: updates).frame(width: 840, height: 590) } else { settings }
    }

    private var settings: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                BrandLockup(compact: true).padding(.bottom, 14).padding(.leading, 7)
                ForEach(SettingSection.allCases, id: \.self) { item in
                    NavigationItem(title: item.title, icon: item.icon, selected: section == item) { section = item }
                }
                Spacer()
            }.padding(12).frame(width: sidebarWidth).frame(maxHeight: .infinity).background(Theme.rail)
            Rectangle().fill(Theme.border).frame(width: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.spacing) {
                    switch section {
                    case .sources: SourcesView(store: store)
                    case .accounts: QuotaConnections(center: quotas)
                    case .appearance: AppearancePane()
                    case .surfaces: SurfacesPane(store: store, quotas: quotas)
                    case .prices: PricesPane(store: store)
                    case .general: GeneralPane(store: store)
                    }
                }.padding(Theme.pagePadding).frame(maxWidth: .infinity, alignment: .leading)
            }.id(section).background(Theme.background).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 840).frame(minHeight: 590, idealHeight: 640, maxHeight: .infinity)
        .background(ResizableWindow())
        .tint(Theme.accent).buttonStyle(DashboardButton())
    }
}

/// A Settings scene sizes its window to the content limits but leaves out the resize handle.
private struct ResizableWindow: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }
        override func layout() {
            super.layout()
            apply()
        }
        private func apply() {
            guard let window, !window.styleMask.contains(.resizable) else { return }
            window.styleMask.insert(.resizable)
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {}
}

private struct AppearancePane: View {
    @AppStorage("selectorGlassMode", store: DemoMode.defaults) private var glassMode = SelectorGlassMode.system
    @AppStorage("selectorTransparency", store: DemoMode.defaults) private var glassTransparency = 0.65
    var body: some View {
        @Bindable var appearance = AppearanceSettings.shared
        @Bindable var display = NumberDisplay.shared
        PageHeading(title: String(localized: "外观"), subtitle: String(localized: "主题包、主题色、明暗模式和数字写法"))
        SettingsGroup {
            SettingsRow(String(localized: "明暗模式")) {
                SegmentStrip(options: DisplayAppearance.allCases, value: $appearance.mode) { $0.title }
            }
            SettingsBlock(String(localized: "主题包")) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(ThemePack.allCases, id: \.self) { pack in
                        ThemePackTile(pack: pack, accent: appearance.accentChoice == .automatic ? Theme.style(for: pack).accent
                                        : Theme.palette(for: appearance.accentChoice),
                                      selected: appearance.pack == pack) { appearance.pack = pack }
                    }
                }
            }
            SettingsBlock(String(localized: "主题色")) {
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
            }
        }
        SettingsGroup {
            SettingsRow(String(localized: "选择器玻璃效果")) {
                SegmentStrip(options: SelectorGlassMode.allCases, value: $glassMode) { $0.title }
            }
            if glassMode == .custom {
                SettingsRow(String(localized: "透明度")) {
                    Slider(value: $glassTransparency, in: 0...1, step: 0.05).frame(width: 190).accessibilityLabel("选择器透明度")
                    Text(glassTransparency.formatted(.percent)).font(Theme.label).monospacedDigit().foregroundStyle(Theme.muted)
                        .frame(width: 40, alignment: .trailing)
                }
            }
            SettingsRow(String(localized: "数量单位")) {
                SegmentStrip(options: TokenUnits.allCases, value: $display.units) { $0.title }
            }
        }
    }
}

private struct GeneralPane: View {
    @ObservedObject var store: DesktopStore
    @State private var enabledLogin = false
    @State private var loginInfo: String?
    @AppStorage(SubscriptionTermSettings.enabledKey, store: DemoMode.defaults) private var subscriptionTerms = false
    var body: some View {
        PageHeading(title: String(localized: "通用"), subtitle: String(localized: "语言、登录启动、更新和会话显示"))
        SettingsGroup {
            LanguagePreference()
            SettingsToggle(String(localized: "登录时启动 TokenDog"), detail: loginInfo, isOn: Binding(get: { enabledLogin }, set: { value in
                do {
                    if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                    enabledLogin = SMAppService.mainApp.status == .enabled
                    loginInfo = SMAppService.mainApp.status == .requiresApproval ? String(localized: "请在系统设置的「登录项」中允许启动。") : nil
                } catch { loginInfo = String(localized: "无法修改登录项。请在系统设置中检查 TokenDog 的权限。") }
            })).disabled(DemoMode.isEnabled)
        }
        .onAppear { if !DemoMode.isEnabled { enabledLogin = SMAppService.mainApp.status == .enabled } }
        UpdateSettings()
        SettingsGroup(String(localized: "会话")) {
            SettingsToggle(String(localized: "隐藏 Codex 自动审核会话"),
                           detail: String(localized: "只影响会话页和总览的最近会话，用量统计不变。"), isOn: $store.hidesCodexAutoReview)
        }
        SettingsGroup(String(localized: "订阅周期")) {
            SettingsToggle(String(localized: "在额度页管理订阅周期"),
                           detail: String(localized: "在额度卡上按你填写的套餐价格显示续费提醒和回本比例。默认不读取账户信息，总览等总金额仍只显示 API 等价值。"),
                           isOn: $subscriptionTerms)
        }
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
