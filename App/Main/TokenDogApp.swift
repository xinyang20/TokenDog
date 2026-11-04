import SwiftUI
import ServiceManagement

@main
struct TokenDogApp: App {
    @StateObject private var store = DesktopStore()
    init() {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil { QuotaCenter.shared.start() }
    }

    var body: some Scene {
        Window("TokenDog", id: "dashboard") {
            MainWindow(store: store)
                .frame(minWidth: 820, minHeight: 540)
        }
        .defaultSize(width: 1080, height: 740)
        MenuBarExtra("TokenDog", systemImage: "chart.xyaxis.line") {
            StatusMenu(store: store)
        }
    }
}

struct StatusMenu: View {
    @ObservedObject var store: DesktopStore
    @ObservedObject private var quotas = QuotaCenter.shared
    @Environment(\.openWindow) private var openWindow

    init(store: DesktopStore) { self.store = store }

    var body: some View {
        Text("今日用量  \(store.overview.today.tokenText) token")
        Text("API 估值  \(store.overview.today.costText)")
        Text(quotas.summary)
        Divider()
        Button("打开 TokenDog") { show(.dashboard) }
        Button("订阅与额度") { show(.quota) }
        Button("立即刷新额度") { quotas.refreshAll() }
        Button("刷新本地数据") { store.refresh() }.disabled(store.isScanning || store.enabled.isEmpty)
        Toggle("显示灵动岛", isOn: $store.islandEnabled)
            .onChange(of: store.islandEnabled) { _, value in
                store.island.configure(enabled: value, store: store) { show(.dashboard) }
            }
        Divider()
        Button("退出 TokenDog") { NSApp.terminate(nil) }
    }

    private func show(_ page: Page) {
        store.page = page
        openWindow(id: "dashboard")
        NSApp.activate(ignoringOtherApps: true)
    }
}

struct MainWindow: View {
    @ObservedObject var store: DesktopStore
    @Environment(\.openWindow) private var openWindow
    private struct ReportKey: Equatable {
        let filter: UsageFilter
        let revision: Int
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $store.page) {
                Section("工作空间") {
                    ForEach(Page.allCases, id: \.self) { page in Label(page.rawValue, systemImage: page.symbol).tag(page) }
                }
            }
            .navigationSplitViewColumnWidth(min: 145, ideal: 170, max: 210)
            .safeAreaInset(edge: .bottom) {
                Label("本地用量账本", systemImage: "internaldrive")
                    .font(.caption).foregroundStyle(.secondary).padding()
            }
        } detail: {
            switch store.page {
            case .dashboard: DashboardView(store: store)
            case .projects: ProjectView(store: store)
            case .quota: QuotaView()
            case .sources: SourcesView(store: store)
            }
        }
        .tint(.green)
        .task { await store.bootstrap(); configureIsland() }
        .task(id: ReportKey(filter: store.filter, revision: store.revision)) { await store.updateReport() }
        .onChange(of: store.islandEnabled) { _, _ in configureIsland() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in store.refresh() }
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
