import SwiftUI
import TokenDogCore

#if DEBUG
@MainActor enum MenuTestScene {
    static weak var store: DesktopStore?
    static var environment: EnvironmentValues?
}
#endif

@MainActor final class ResidentAppDelegate: NSObject, NSApplicationDelegate {
    var showDashboard: (() -> Void)?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showDashboard?()
        return false
    }
}

@main
struct TokenDogApp: App {
    @NSApplicationDelegateAdaptor(ResidentAppDelegate.self) private var delegate
    @AppStorage("islandShape", store: DemoMode.defaults) private var islandShape = IslandShape.automatic
    @AppStorage(AgyBilling.key, store: DemoMode.defaults) private var agyBilling = Data()
    @StateObject private var store = DesktopStore()
    @ObservedObject private var updates = UpdateCenter.shared
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
#if DEBUG
    @Environment(\.self) private var testSceneEnvironment
#endif
    init() {
        AppearanceSettings.shared.apply()
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            if !UpdateCenter.shared.isRequired { QuotaCenter.shared.start() }
            UpdateCenter.shared.start()
        }
    }
    var body: some Scene {
        Window("TokenDog", id: "dashboard") {
            MainWindow(store: store).environment(\.locale, AppLanguage.locale).frame(minWidth: 880, minHeight: 590)
        }
            .defaultSize(width: 1170, height: 780)
            .onChange(of: true, initial: true) {
#if DEBUG
                if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
                    MenuTestScene.store = store
                    MenuTestScene.environment = testSceneEnvironment
                }
#endif
                // A menu-bar scene can suppress automatic restoration even when the icon is hidden.
                delegate.showDashboard = { openWindow(id: "dashboard") }
                DispatchQueue.main.async { openWindow(id: "dashboard") }
            }
            .onChange(of: store.hideDockIcon, initial: true) { _, hide in
                NSApp.setActivationPolicy(hide ? .accessory : .regular)
            }
            .onChange(of: islandShape, initial: true) { store.island.setShape(islandShape) }
            .onChange(of: agyBilling) { _, data in
                guard let service = store.queryService else { return }
                Task {
                    do {
                        try await service.setAntigravityProPeriods(AgyBilling.periods(data))
                        try await store.reload()
                    } catch { store.error = error.localizedDescription }
                }
            }
            .onChange(of: updates.isRequired, initial: true) { _, required in
                if required { store.suspend(); QuotaCenter.shared.suspend() }
                else if store.suspended {
                    if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil { QuotaCenter.shared.start() }
                    Task { await store.resume() }
                }
            }
            .onChange(of: store.islandEnabled && !updates.isRequired, initial: true) { _, enabled in
                store.island.configure(enabled: enabled, store: store, onOpen: {
                    openWindow(id: "dashboard")
                    NSApp.activate(ignoringOtherApps: true)
                }, onSettings: {
                    openSettings()
                    NSApp.activate(ignoringOtherApps: true)
                })
            }
        MenuBarExtra(isInserted: menuBarInsertion) { StatusPanel(store: store).environment(\.locale, AppLanguage.locale) } label: { MenuLabel(store: store) }
            .menuBarExtraStyle(.window)
        Settings { PreferencesWindow(store: store).environment(\.locale, AppLanguage.locale) }
            .windowResizability(.contentSize)
    }

    private var menuBarInsertion: Binding<Bool> {
        Binding(get: { store.menuBarEnabled }, set: { visible in
            // AppKit may echo the current insertion state while SwiftUI is updating its scene.
            guard store.menuBarEnabled != visible else { return }
            Task { @MainActor in
                if store.menuBarEnabled != visible { store.menuBarEnabled = visible }
            }
        })
    }
}

struct MainWindow: View {
    @ObservedObject var store: DesktopStore
    var quotaCenter: QuotaCenter = .shared
    @ObservedObject var updates: UpdateCenter = .shared
    var body: some View {
        if updates.isRequired { RequiredUpdateView(center: updates) } else { workspace }
    }

    private var workspace: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 5) {
                BrandLockup().padding(.horizontal, 8).padding(.top, 12).padding(.bottom, 21)
                ForEach(Page.allCases, id: \.self) { page in
                    NavigationItem(title: page.title, icon: page.symbol, selected: store.page == page) { store.openSidebar(page) }
                        .accessibilityIdentifier("workspace." + page.symbol)
                }
                Spacer()
                if store.isScanning {
                    SignalBar(ratio: Double(store.scans.finished) / Double(max(1, store.scans.planned)))
                    Text(String(localized: "正在扫描 · ") + (store.activeSource?.label ?? String(localized: "准备中"))).font(Theme.small)
                } else if let updated = store.query.compact.updated {
                    HStack(spacing: 6) {
                        Circle().fill(Theme.good).frame(width: 6, height: 6)
                        Text("本地账本已更新").font(Theme.small).foregroundStyle(Theme.muted)
                    }.help(updated.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale))).padding(.horizontal, 8)
                }
                UpdateEntry(center: updates) { updates.showsDetails = true }.padding(.top, 7)
                SettingsLink { Label("设置", systemImage: "gearshape").frame(maxWidth: .infinity, alignment: .leading) }
                    .buttonStyle(DashboardButton()).padding(.top, 7)
            }
            .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(Theme.rail).navigationSplitViewColumnWidth(min: 164, ideal: 178, max: 205)
        } detail: {
            Group {
                switch store.page {
                case .dashboard: DashboardView(store: store)
                case .sessions: SessionsView(store: store)
                case .requests: RequestAnalyticsView(store: store)
                case .models: ModelsView(store: store)
                case .quota: QuotaView(center: quotaCenter, service: store.queryService, codexRoot: store.paths[.codex], ledgerRevision: store.revision)
                }
            }.background(Theme.background)
        }
        .toolbar {
            if #available(macOS 26, *) {
                ToolbarItem { WindowFilterBar(store: store) }.sharedBackgroundVisibility(.hidden)
            } else {
                ToolbarItem { WindowFilterBar(store: store) }
            }
        }
        .tint(Theme.accent)
        .task { await store.bootstrap() }
        .task(id: store.filter) { await store.updateReport() }
        .sheet(isPresented: $store.welcome) { WelcomeView(store: store) }
        .sheet(isPresented: Binding(get: { updates.showsDetails && updates.available != nil && !store.welcome },
                                    set: { if !$0 { updates.showsDetails = false } })) { UpdateSheet(center: updates) }
        .alert("TokenDog", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("好") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }

}

struct WelcomeView: View {
    @ObservedObject var store: DesktopStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "waveform.path.ecg").font(.largeTitle).foregroundStyle(Theme.accent)
            Text(store.isScanning ? String(localized: "正在读取本机用量") : store.scans.needsSetup ? String(localized: "发现本机的用量记录") : String(localized: "首次扫描完成")).font(Theme.title)
            Text("TokenDog 只在本机整理项目、模型和会话。扫描完成后，没有用量记录的来源会自动关闭。").foregroundStyle(Theme.muted)
            ForEach(SourceKind.tools, id: \.self) { kind in
                HStack {
                    Label { Text(kind.label) } icon: { SourceBrandMark(source: kind) }; Spacer()
                    Text(store.activeSource?.tool == kind ? String(localized: "正在扫描") : discoveryStatus(for: kind)).font(Theme.label)
                }
            }
            if store.isScanning { ProgressView(value: Double(store.scans.finished), total: Double(store.scans.planned)) }
            HStack {
                Spacer()
                Button(store.isScanning ? String(localized: "转到后台") : String(localized: "关闭")) { dismiss() }
                if store.scans.needsSetup && !store.isScanning {
                    Button("开始扫描") { store.scans.discover() }.buttonStyle(.borderedProminent)
                }
            }
        }.padding(26).frame(width: 460).tint(Theme.accent)
    }

    private func discoveryStatus(for tool: SourceKind) -> String {
        let sources = tool.toolSources
        let active = sources.filter(store.enabled.contains)
        let messages = (active.isEmpty ? sources : active).compactMap { store.statuses[$0] }
        var seen = Set<String>()
        return messages.isEmpty ? String(localized: "等待读取") : messages.filter { seen.insert($0).inserted }.joined(separator: " · ")
    }
}
