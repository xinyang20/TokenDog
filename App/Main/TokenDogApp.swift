import SwiftUI
import TokenDogCore

@main
struct TokenDogApp: App {
    @StateObject private var store = DesktopStore()
    init() {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil { QuotaCenter.shared.start() }
    }
    var body: some Scene {
        Window("TokenDog", id: "dashboard") {
            MainWindow(store: store).frame(minWidth: 880, minHeight: 590)
        }
        .defaultSize(width: 1170, height: 780)
        MenuBarExtra { StatusPanel(store: store) } label: { MenuLabel(store: store) }
            .menuBarExtraStyle(.window)
        Settings { PreferencesWindow(store: store) }
    }
}

struct MainWindow: View {
    @ObservedObject var store: DesktopStore
    var quotaCenter: QuotaCenter = .shared
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        NavigationSplitView {
            List(selection: $store.page) {
                Section("工作空间") {
                    ForEach(Page.allCases, id: \.self) { page in Label(page.rawValue, systemImage: page.symbol).tag(page) }
                }
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 168, max: 200)
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    if store.isScanning {
                        ProgressView(value: Double(store.scans.finished), total: Double(max(1,store.scans.planned)))
                        Text("正在扫描 · " + (store.activeSource?.label ?? "准备中")).font(Theme.small)
                    }
                    SettingsLink { Label("设置", systemImage: "gearshape") }.buttonStyle(.plain)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }
        } detail: {
            Group {
                switch store.page {
                case .dashboard: DashboardView(store: store)
                case .projects: ProjectView(store: store)
                case .sessions: SessionsView(store: store)
                case .models: ModelsView(store: store)
                case .quota: QuotaView(center: quotaCenter, service: store.queryService, codexRoot: store.paths[.codex], ledgerRevision: store.revision)
                }
            }.background(Theme.background)
        }
        .toolbar { ToolbarItem { WindowFilterBar(store: store) } }
        .tint(Theme.accent)
        .task { await store.bootstrap(); configureIsland() }
        .task(id: store.filter) { await store.updateReport() }
        .onChange(of: store.islandEnabled) { _, _ in configureIsland() }
        .sheet(isPresented: $store.welcome) { WelcomeView(store: store) }
        .alert("TokenDog", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("好") { store.error = nil }
        } message: { Text(store.error ?? "") }
    }

    private func configureIsland() {
        store.island.configure(enabled: store.islandEnabled, store: store) {
            store.page = .dashboard
            openWindow(id: "dashboard")
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

struct WelcomeView: View {
    @ObservedObject var store: DesktopStore
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "waveform.path.ecg").font(.largeTitle).foregroundStyle(Theme.accent)
            Text(store.isScanning ? "正在读取本机用量" : store.scans.needsSetup ? "发现本机的用量记录" : "首次扫描完成").font(Theme.title)
            Text("TokenDog 只在本机整理项目、模型和会话。扫描完成后，没有用量记录的来源会自动关闭。").foregroundStyle(Theme.muted)
            ForEach(SourceKind.allCases, id: \.self) { kind in
                HStack {
                    Label(kind.label, systemImage: Theme.symbol(kind)); Spacer()
                    Text(store.activeSource == kind ? "正在扫描" : store.statuses[kind] ?? "等待读取").font(Theme.label)
                }
            }
            if store.isScanning { ProgressView(value: Double(store.scans.finished), total: Double(store.scans.planned)) }
            HStack {
                Spacer()
                Button(store.isScanning ? "转到后台" : "关闭") { dismiss() }
                if store.scans.needsSetup && !store.isScanning {
                    Button("开始扫描") { store.scans.discover() }.buttonStyle(.borderedProminent)
                }
            }
        }.padding(26).frame(width: 460).tint(Theme.accent)
    }
}
