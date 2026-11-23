import AppKit
import SwiftUI
import TokenDogCore
import XCTest
@testable import TokenDog

extension XCTestCase {
    func removeFixture(_ folder: URL, after service: TokenDogService) {
        addTeardownBlock { [weak service] in
            // Disappearing SwiftUI views may still be cancelling reads on this database.
            for _ in 0..<30 where service != nil { try await Task.sleep(for: .milliseconds(50)) }
            if service == nil { try FileManager.default.removeItem(at: folder) }
        }
    }

    @MainActor func workspaceFixture() async throws -> DesktopStore {
        let folder = FileManager.default.temporaryDirectory.appending(path: "TokenDog-visual-" + UUID().uuidString)
        let file = folder.appending(path: "demo.sqlite")
        try DemoMode.populate(at: file)
        let service = try TokenDogService(databaseURL: file)
        removeFixture(folder, after: service)
        let store = DesktopStore()
        try await store.useDemonstrationService(service)
        return store
    }
}

@MainActor final class WorkspaceAppearanceTests: XCTestCase {
    func testQuotaPageWithBothDesktopReadings() async throws {
        let quotas = QuotaCenter(demoState: .ready)
        let now = Date.now
        let reset = now.addingTimeInterval(2 * 86400)
        let window = CodexQuotaWindow(limitID: "codex", label: "Codex", slot: "secondary",
            usedPercent: 42, windowMinutes: 10080, resetsAt: reset, observedAt: now, provider: "openai")
        quotas.acceptCodex(.init(windows: [window], snapshot: .init(observedAt: now, metrics: [])))
        try quotas.acceptCursor(.init(snapshot: .init(observedAt: now, metrics: [
            QuotaMetric("Cursor Models（月）", 36, "%", reset),
            QuotaMetric("Other Models（月）", 12, "%", reset),
            QuotaMetric("Grok Bot（周）", 7, "%", now.addingTimeInterval(7000))
        ], plan: "旧版 Cursor"), scope: "demo-cursor"))
        XCTAssertEqual(quotas.currentSource("cursor"), "Cursor 官方读数")
        XCTAssertEqual(quotas.currentSource("codex"), "Codex app-server")
        XCTAssertEqual(QuotaCenter.providerKeys.filter(quotas.isUnconfiguredProvider), ["deepSeek", "devin", "glmGlobal", "geminiWeb"])
        try await capture(QuotaView(center: quotas), name: "quota-official",
                          size: CGSize(width: 1200, height: 750), dark: false)
    }

    func testWorkspaceSettingsMenuAndIslandInBothAppearances() async throws {
        let previousPaths = DemoMode.defaults.object(forKey: "sourcePaths")
        let paths = Dictionary(uniqueKeysWithValues: SourceKind.allCases.map { ($0.rawValue, "/Demo/sources/" + $0.rawValue) })
        DemoMode.defaults.set(paths, forKey: "sourcePaths")
        defer { DemoMode.defaults.set(previousPaths, forKey: "sourcePaths") }
        let store = try await workspaceFixture()
        let originalMenu = store.menuConfiguration, originalMenuEnabled = store.menuBarEnabled
        defer {
            store.menuBarEnabled = originalMenuEnabled
            store.menuConfiguration = originalMenu
        }
        store.menuConfiguration = .init(icon: .paw, stacked: true, first: .tokens(.today, .dsh), second: .dollars(.week, .cursor))
        let previousIsland = store.islandConfiguration, islandWasEnabled = store.islandEnabled
        store.islandEnabled = true
        store.islandConfiguration = .init(left: .tokens(.today, nil), right: .speed(nil))
        defer { store.islandConfiguration = previousIsland; store.islandEnabled = islandWasEnabled }

        let quotas = QuotaCenter(demoState: .ready)
        let appearance = AppearanceSettings.shared
        let previousPack = appearance.pack, previousMode = appearance.mode
        defer { appearance.pack = previousPack; appearance.mode = previousMode }
        let service = try XCTUnwrap(store.queryService)
        let days = TrendRange(bucket: .day).periods(now: .now, calendar: TrendRange.calendar)
        let points = try await service.series(.init(interval: DateInterval(start: days.first!.start, end: days.last!.end)), bucket: .day, by: .source)
        XCTAssertEqual(Set(points.map(\.key)), Set(SourceKind.tools.map(\.rawValue)))
        for pack in ThemePack.allCases {
            appearance.pack = pack
            for dark in [false, true] {
                appearance.mode = dark ? .dark : .light
                let mode = (pack == .standard ? "default" : pack.rawValue) + "-" + (dark ? "dark" : "light")
                for page in Page.allCases {
                    store.page = page

                    try await capture(MainWindow(store: store, quotaCenter: quotas), name: mode + "-" + String(describing: page),
                        size: CGSize(width: 1180,height: 800), dark: dark)
                }
                try await capture(StackedTrend(points: points, periods: days, bucket: .day, by: .source, dollars: false) { _ in }
                    .padding(18).background(Theme.surface), name: mode + "-trend", size: CGSize(width: 900, height: 240), dark: dark)
                store.menuBarEnabled = !dark
                try await capture(PreferencesWindow(store: store, section: .surfaces), name: mode + "-menu-settings", size: nil, dark: dark)
                try await capture(StatusPanel(store: store, quotas: quotas), name: mode + "-menu", size: nil, dark: dark)
                var pointer = NSPoint.zero
                let island = IslandController(pointerLocation: { pointer }, expandDelay: 0, collapseDelay: 0)
                store.scans.harnessMonitor.configure(watching: true, sources: [.dsh], demo: true)
                XCTAssertEqual(store.scans.live.compactValue, "48 tok/s")
                let previousWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
                island.setShape(.pill)
                island.configure(enabled: true, store: store, quotas: quotas, onOpen: {})
                defer { island.configure(enabled: false, store: store, onOpen: {}) }
                let panel = try XCTUnwrap(NSApp.windows.first {
                    $0.identifier?.rawValue == "TokenDog.Island" && !previousWindows.contains(ObjectIdentifier($0))
                })
                let content = try XCTUnwrap(panel.contentView)
                panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let surface = try XCTUnwrap(island.layout).surface
                pointer = NSPoint(x: surface.midX, y: surface.maxY - 6)
                island.pointerChanged()
                XCTAssertTrue(island.expanded)
                try await Task.sleep(for: .milliseconds(700))
                XCTAssertTrue(island.expanded)
                try attach(content, name: mode + "-pill")
            }
        }
    }

    func testR4CurrencyWindowsModelsAndWallAppearances() async throws {
        let store = try await workspaceFixture()
        let service = try XCTUnwrap(store.queryService)
        let quotas = QuotaCenter(demoState: .ready)
        let samples = quotas.currentWindowSamples(for: "go", scope: "demo")
        let history = quotas.windowHistory
        let oldMode = store.moneyMode
        let oldWall = DemoMode.defaults.object(forKey: "wall.threeD")
        let oldRates = DemoMode.defaults.object(forKey: "prices.showsRates")
        defer {
            store.moneyMode = oldMode; DemoMode.defaults.set(oldWall,forKey:"wall.threeD")
            DemoMode.defaults.set(oldRates, forKey: "prices.showsRates")
        }
        DemoMode.defaults.set(true, forKey: "prices.showsRates")
        XCTAssertFalse(store.automaticPrices)
        XCTAssertTrue(store.readsRates)
        XCTAssertFalse(store.monthlyRates.isEmpty)
        let size = CGSize(width: 1120, height: 800)
        let session = try XCTUnwrap(store.query.dashboard?.recentSessions.first)
        store.selectedSession = .init(source:session.metadata.source,id:session.metadata.id)
        for mode in MoneyMode.allCases {
            store.moneyMode = mode
            try await capture(DashboardView(store:store),name:"r4-overview-" + mode.rawValue,size:size,dark:false)
            try await capture(SessionsView(store:store),name:"r4-session-" + mode.rawValue,size:size,dark:false)
        }
        store.moneyMode = .automatic
        for dark in [false,true] {
            let tone = dark ? "-dark" : "-light"
            try await capture(ModelsView(store:store),name:"r4-models" + tone,size:size,dark:dark)
            try await capture(QuotaView(center:quotas,service:service),name:"r4-cards" + tone,size:size,dark:dark)
            let detail = ScopedWindowUsage(plan:.openCodeGo,scope:"demo",samples:samples,history:history,
                                           service:service,cache:.init(),revision:0,reload:0,detail:true,open:{})
            try await capture(detail.padding(),name:"r4-windows" + tone,size:size,dark:dark)
            try await capture(SessionsView(store:store),name:"r4-session" + tone,size:size,dark:dark)
            for threeD in [false,true] {
                DemoMode.defaults.set(threeD,forKey:"wall.threeD")
                try await capture(DashboardView(store:store),name:"r4-wall-" + (threeD ? "3D" : "2D") + tone,size:size,dark:dark)
            }
        }
        try await capture(PreferencesWindow(store:store,section:.prices),name:"r4-rates",size:CGSize(width:980,height:820),dark:false)
    }

    func testR5SessionGroupingAndDetailAppearances() async throws {
        let store = try await workspaceFixture()
        let oldGrouping = store.sessionGrouping
        defer { store.sessionGrouping = oldGrouping }
        let session = try XCTUnwrap(store.query.dashboard?.recentSessions.first)
        let size = CGSize(width: 1100, height: 780)
        for dark in [false, true] {
            let mode = dark ? "-dark" : "-light"
            for group in SessionGrouping.allCases {
                store.selectedSession = nil
                store.sessionGrouping = group
                store.selectedProject = group == .project ? session.metadata.project : nil
                try await capture(SessionsView(store: store), name: "r5-sessions-" + group.rawValue + mode, size: size, dark: dark)
            }
            store.selectedSession = session.stableID
            try await capture(SessionsView(store: store), name: "r5-session-detail" + mode, size: size, dark: dark)
        }
    }

    private func capture<V: View>(_ view: V, name: String, size: CGSize?, dark: Bool) async throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        let frame = CGRect(origin: .zero, size: size ?? host.fittingSize)
        let window = NSWindow(contentRect: frame, styleMask: [.titled,.resizable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setContentSize(frame.size)
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(260))
        if size == nil { window.setContentSize(host.fittingSize) }
        try attach(host, name: name)
    }

    private func attach(_ view: NSView, name: String) throws {
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(bitmap)
        let attachment = XCTAttachment(image: image)
        attachment.name = "workspace-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
