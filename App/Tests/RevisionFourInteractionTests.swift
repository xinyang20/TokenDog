import AppKit
import SwiftUI
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class RevisionFourInteractionTests: XCTestCase {
    private func window<V: View>(_ view: V, size: CGSize) -> (NSWindow, NSView) {
        let host = NSHostingView(rootView: view.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding().background(Theme.background).foregroundStyle(Theme.ink))
        let window = NSWindow(contentRect: .init(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        return (window, host)
    }

    func testCardSwitchesAndPersistsItsVisibleWindow() async throws {
        let center = QuotaCenter(demoState: .ready)
        let scope = "demo"
        let plan = SubscriptionPlan.openCodeGo
        let key = "quota.window." + plan.rawValue + "." + scope
        let previous = DemoMode.defaults.object(forKey: key)
        defer { DemoMode.defaults.set(previous, forKey: key) }
        DemoMode.defaults.removeObject(forKey: key)
        let samples = center.visibleWindowSamples(for: "go", scope: scope)
        let five = try XCTUnwrap(samples.first { $0.cycle == .fiveHours })
        let weekly = try XCTUnwrap(samples.first { $0.cycle == .weekly })
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let db = folder.appending(path: "synthetic.sqlite")
        let ledger = try UsageLedger(url: db)
        let service = try TokenDogService(databaseURL: db)
        removeFixture(folder, after: service)
        try ledger.upsert([(-86_400.0, 93), (-60.0, 8)].map { age, tokens in
            UsageEvent(id: String(tokens), source: .openCode, sessionID: "example", model: "deepseek-v4-flash",
                       provider: "opencode-go", timestamp: Date.now.addingTimeInterval(age), input: tokens,
                       output: 0, cacheRead: 0, cacheWrite: 0)
        })
        func card() -> (NSWindow, NSView) {
            window(ScopedWindowUsage(plan: plan, scope: scope, samples: samples, history: center.windowHistory,
                                     service: service, cache: .init(), revision: 1, reload: 0, detail: false, open: {}),
                   size: CGSize(width: 500, height: 220))
        }
        let (first, view) = card()
        defer { first.orderOut(nil); first.contentView = nil }
        try await Task.sleep(for: .milliseconds(200))
        let labels = try visibleLabels(in: view)
        XCTAssertTrue(labels.contains { $0.0.contains("101 token") }, String(describing: labels))
        let segment = try XCTUnwrap(labels.first { $0.0.replacingOccurrences(of: " ", with: "").contains("5小时") }, String(describing: labels))
        let x = segment.1.x - (segment.0.contains("每周") ? 24 : 0)
        try click(CGPoint(x: x, y: segment.1.y), in: first)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(DemoMode.defaults.string(forKey: key), five.pool.rawValue + "/" + five.windowKey)
        let (next, reopened) = card()
        defer { next.orderOut(nil); next.contentView = nil }
        try await Task.sleep(for: .milliseconds(200))
        let text = try visibleLabels(in: reopened).map(\.0).joined(separator: " ")
        XCTAssertTrue(text.contains("8 token") && !text.contains("101 token"), text)
        let line = try XCTUnwrap(center.visibleLines(for: "go").first { $0.label == five.label })
        center.setVisible(false, provider: "go", line: line.id)
        XCTAssertEqual(center.visibleWindowSamples(for: "go", scope: scope).map(\.windowKey), [weekly.windowKey])
    }

    func testDisablingWindowUsageHidesLocalSummaryAndPreservesQuotaHistory() async throws {
        let center = QuotaCenter(demoState: .ready)
        let samples = center.visibleWindowSamples(for: "go", scope: "demo")
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let db = folder.appending(path: "usage.sqlite")
        let ledger = try UsageLedger(url: db)
        let service = try TokenDogService(databaseURL: db)
        removeFixture(folder, after: service)
        try ledger.upsert([UsageEvent(id: "fixture", source: .openCode, sessionID: "sample", model: "deepseek-v4-flash",
                                     provider: "opencode-go", timestamp: .now.addingTimeInterval(-60), input: 113,
                                     output: 0, cacheRead: 0, cacheWrite: 0)])
        for detail in [false, true] {
            func view(_ enabled: Bool) -> some View {
                ScopedWindowUsage(plan: .openCodeGo, scope: "demo", samples: samples, history: center.windowHistory,
                                  service: service, cache: .init(), revision: 1, reload: 0, detail: detail,
                                  showsWindowUsage: enabled, open: {})
                    .padding().frame(width: 680, height: 600, alignment: .topLeading)
                    .background(Theme.background).foregroundStyle(Theme.ink)
            }
            let host = NSHostingView(rootView: view(true))
            let panel = NSWindow(contentRect: .init(x: 0, y: 0, width: 680, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
            panel.contentView = host
            panel.orderBack(nil)
            defer { panel.orderOut(nil); panel.contentView = nil }
            for enabled in [true, false, true] {
                host.rootView = view(enabled)
                try await Task.sleep(for: .milliseconds(250))
                let labels = try visibleLabels(in: host).map(\.0).joined(separator: " ")
                XCTAssertEqual(labels.contains("113 token"), enabled, labels)
                XCTAssertTrue(labels.contains(detail ? "78%" : "详情"), labels)
                if !enabled { XCTAssertFalse(labels.contains("同期用量暂无数据"), labels) }
            }
        }
    }

    func testFactoryCardAtNarrowWidthSwitchesPoolAndKeepsPeriod() async throws {
        let scope = "synthetic-picker"
        let key = "quota.window." + SubscriptionPlan.factory.rawValue + "." + scope
        let previous = DemoMode.defaults.object(forKey: key)
        defer { DemoMode.defaults.set(previous, forKey: key) }
        DemoMode.defaults.removeObject(forKey: key)
        let periods: [(String, SubscriptionCycle, Int)] = [("fiveHour", .fiveHours, 300), ("weekly", .weekly, 10080), ("monthly", .monthly, 43200)]
        let samples = [SubscriptionPool.factoryStandard, .factoryCore].flatMap { pool in
            periods.map { name, cycle, duration in
                SubscriptionWindowSample(plan: .factory, pool: pool, scope: scope, windowKey: name, label: name,
                    cycle: cycle, observedAt: .now, durationMinutes: duration, percentUsed: 10)
            }
        }
        let (panel, host) = window(ScopedWindowUsage(plan: .factory, scope: scope, samples: samples, history: [],
            service: nil, cache: .init(), revision: 1, reload: 0, detail: false, open: {}), size: CGSize(width: 250, height: 240))
        defer { panel.orderOut(nil); panel.contentView = nil }
        func tap(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(160))
            let labels = try visibleLabels(in: host)
            let label = try XCTUnwrap(labels.first { $0.0 == name }, String(describing: labels))
            try click(label.1, in: panel)
            try await Task.sleep(for: .milliseconds(60))
        }
        try await tap("30d")
        XCTAssertEqual(DemoMode.defaults.string(forKey: key), "factoryStandard/monthly")
        try await tap("Core")
        XCTAssertEqual(DemoMode.defaults.string(forKey: key), "factoryCore/monthly")
        try await tap("5h")
        XCTAssertEqual(DemoMode.defaults.string(forKey: key), "factoryCore/fiveHour")
    }

    func testFactoryStandardAloneShowsOnlyPeriods() async throws {
        let samples = [("fiveHour", 300), ("weekly", 10080)].map { key, duration in
            SubscriptionWindowSample(plan: .factory, pool: .factoryStandard, scope: "standard-only", windowKey: key,
                label: key, cycle: duration == 300 ? .fiveHours : .weekly, observedAt: .now, durationMinutes: duration)
        }
        let (panel, host) = window(ScopedWindowUsage(plan: .factory, scope: "standard-only", samples: samples, history: [],
            service: nil, cache: .init(), revision: 1, reload: 0, detail: false, open: {}), size: CGSize(width: 250, height: 160))
        defer { panel.orderOut(nil); panel.contentView = nil }
        try await Task.sleep(for: .milliseconds(200))
        let text = try visibleLabels(in: host).map(\.0).joined(separator: " ")
        XCTAssertTrue(text.contains("5h") && text.contains("7d"), text)
        XCTAssertFalse(text.contains("Standard"), text)
    }

    func testAntigravitySwitchesGroupAndSelectsAnAvailablePeriod() async throws {
        let scope = "synthetic-agy"
        let key = "quota.window.googleAI." + scope
        let previous = DemoMode.defaults.object(forKey: key)
        defer { DemoMode.defaults.set(previous, forKey: key) }
        DemoMode.defaults.set("plan/gemini-weekly", forKey: key)
        let now = Date.now
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let db = folder.appending(path: "agy.sqlite")
        let ledger = try UsageLedger(url: db)
        let service = try TokenDogService(databaseURL: db)
        removeFixture(folder, after: service)
        let events = [("gemini-4-neon", 12, -60), ("gemini-3.8-flash", 90, -86_400), ("gemini-4-argon-trial", 37, -60)]
        try ledger.upsert(events.map { model, count, offset in
            UsageEvent(id: model, source: .antigravity, sessionID: "test", model: model, timestamp: now.addingTimeInterval(Double(offset)),
                       input: count, output: 0, cacheRead: 0)
        })
        let groups = [("Gemini Models", "gemini", ["weekly", "5h"]), ("Third-party models", "3p", ["5h", "weekly"]),
                      ("Gemini 4 Argon", "gemini-argon-wtu", ["weekly"])]
        let samples = groups.flatMap { name, id, periods in
            periods.map { period in
                SubscriptionWindowSample(plan: .googleAI, pool: .plan, scope: scope, windowKey: id + "-" + period,
                    label: name + " · " + period, cycle: period == "5h" ? .fiveHours : .weekly, observedAt: now,
                    resetsAt: now.addingTimeInterval(300), durationMinutes: period == "5h" ? 300 : 10080, percentUsed: 10)
            }
        }
        let (panel, host) = window(ScopedWindowUsage(plan: .googleAI, scope: scope, samples: samples, history: [], isAntigravity: true,
            service: service, cache: .init(), revision: 1, reload: 0, detail: false, open: {}), size: CGSize(width: 300, height: 220))
        defer { panel.orderOut(nil); panel.contentView = nil }
        func tap(_ name: String, expected: String) async throws {
            try await Task.sleep(for: .milliseconds(160))
            try click(XCTUnwrap(visibleLabelPoint(name, in: host)), in: panel)
            try await Task.sleep(for: .milliseconds(60))
            XCTAssertEqual(DemoMode.defaults.string(forKey: key), "plan/" + expected)
        }
        func expectSummary(_ fragment: String) async throws {
            try await Task.sleep(for: .milliseconds(180))
            let text = try visibleLabels(in: host).map(\.0).joined(separator: " ")
            XCTAssertTrue(text.contains(fragment), text)
        }
        try await expectSummary("102 token")
        try await tap("5h", expected: "gemini-5h")
        try await expectSummary("12 token")
        try await tap("Other", expected: "3p-5h")
        try await expectSummary("本地没有")
        try await tap("Argon", expected: "gemini-argon-wtu-weekly")
        try await expectSummary("37 token")
        let labels = try visibleLabels(in: host).map(\.0).joined(separator: " ")
        XCTAssertTrue(labels.contains("week") && !labels.contains("5h"), labels)
        try await tap("Gemini", expected: "gemini-weekly")
    }

    func testMoreLoadsRemainingHistoryOnTheSamePage() async throws {
        let center = QuotaCenter(demoState: .ready)
        let scope = "demo"
        let weekly = try XCTUnwrap(center.visibleWindowSamples(for: "go", scope: scope).first { $0.cycle == .weekly })
        let detail = ScopedWindowUsage(plan: .openCodeGo, scope: scope, samples: [weekly], history: center.windowHistory,
                                       service: nil, cache: .init(), revision: 1, reload: 0, detail: true, open: {})
        let (window, view) = window(detail, size: CGSize(width: 660, height: 640))
        defer { window.orderOut(nil); window.contentView = nil }
        func scrollView(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            return view.subviews.lazy.compactMap(scrollView).first
        }
        try await Task.sleep(for: .milliseconds(200))
        let scroll = try XCTUnwrap(scrollView(view))
        let document = try XCTUnwrap(scroll.documentView)
        func bottom() async throws {
            for _ in 0..<3 {
                let y = document.isFlipped ? max(0, document.bounds.height - scroll.contentView.bounds.height) : 0
                scroll.contentView.scroll(to: CGPoint(x: 0, y: y))
                scroll.reflectScrolledClipView(scroll.contentView)
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        try await bottom()
        let before = document.bounds.height
        let labels = try visibleLabels(in: view)
        let more = try XCTUnwrap(labels.first { $0.0 == "更多" }, String(describing: labels))
        try click(more.1, in: window)
        try await bottom()
        XCTAssertGreaterThan(document.bounds.height, before + 100)
        XCTAssertFalse(try visibleLabels(in: view).contains { $0.0 == "更多" })
    }

    func testSourceCardsAndSavedCurrencyAndWallMode() async throws {
        let store = try await workspaceFixture()
        let oldMode = store.moneyMode
        let oldWall = DemoMode.defaults.object(forKey: "wall.threeD")
        defer { store.moneyMode = oldMode; DemoMode.defaults.set(oldWall, forKey: "wall.threeD") }
        let (modelWindow, models) = window(ModelsView(store: store), size: CGSize(width: 1100, height: 700))
        defer { modelWindow.orderOut(nil); modelWindow.contentView = nil }
        try await Task.sleep(for: .milliseconds(280))
        let labels = try visibleLabels(in: models)
        let source = try XCTUnwrap(labels.first { $0.0 == "Codex" }, String(describing: labels))
        try click(source.1, in: modelWindow)
        try await Task.sleep(for: .milliseconds(220))
        XCTAssertEqual(store.filter.source, .codex)
        let revision = store.revision
        for mode in MoneyMode.allCases {
            store.moneyMode = mode
            XCTAssertEqual(DesktopStore().moneyMode, mode)
            XCTAssertEqual(store.revision, revision)
        }
        DemoMode.defaults.set(false, forKey: "wall.threeD")
        let (wallWindow, wall) = window(DashboardView(store: store), size: CGSize(width: 1100, height: 750))
        defer { wallWindow.orderOut(nil); wallWindow.contentView = nil }
        try await Task.sleep(for: .milliseconds(200))
        let wallLabels = try visibleLabels(in: wall)
        let segment = try XCTUnwrap(wallLabels.first { $0.0 == "3D" }, String(describing: wallLabels))
        try click(segment.1, in: wallWindow)
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(DemoMode.defaults.bool(forKey: "wall.threeD"))
    }
}
