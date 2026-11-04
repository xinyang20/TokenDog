import XCTest
import SwiftUI
import TokenDogCore
@testable import TokenDog

final class DashboardTests: XCTestCase {
    func testMissingAndZeroAreDistinct() {
        let now = Date()
        let row = UsageEvent(id: "one", source: .codex, sessionID: "mock", timestamp: now, reportedTotal: 0)
        let missing = UsageEvent(id: "two", source: .dsh, sessionID: "mock", timestamp: now)
        let report = Report([Entry(row), Entry(missing)], filter: UsageFilter(), now: now)
        XCTAssertEqual(report.totals.events, 2)
        XCTAssertEqual(report.totals.known, 1)
        XCTAssertEqual(report.totals.tokenText, "0")
        XCTAssertEqual(report.projects["未归属"]?.events, 2)
        XCTAssertEqual(Totals().tokenText, "—")
    }

    func testSpeedUsesMatchingDurationsAndFilteredSources() {
        let now = Date()
        let events = [
            UsageEvent(id: "1", source: .codex, sessionID: "a", project: "/a", timestamp: now,
                       input: 300, output: 200, durationMS: 1000),
            UsageEvent(id: "2", source: .codex, sessionID: "a", project: "/a", timestamp: now,
                       input: 300, output: 200, durationMS: 9000),
            UsageEvent(id: "3", source: .codex, sessionID: "a", project: "/a", timestamp: now, reportedTotal: 500),
            UsageEvent(id: "4", source: .dsh, sessionID: "b", project: "/b", timestamp: now, reportedTotal: 15)
        ]
        var filter = UsageFilter()
        filter.source = .codex
        let report = Report(events.map { Entry($0) }, filter: filter, now: now)
        XCTAssertEqual(report.totals.tokens, 1500)
        XCTAssertEqual(report.totals.tpm, 6000)
        XCTAssertEqual(report.totals.speed, 40)
        XCTAssertEqual(report.totals.speedSamples, 2)
        XCTAssertEqual(report.wall.values.first?.tokens, 1500)
        XCTAssertEqual(report.projects.keys.sorted(), ["/a"])
    }

    func testScreenGeometry() {
        let external = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let plain = IslandLayout(screen: external, topInset: 0, left: nil, right: nil, expanded: false)
        XCTAssertEqual(plain.frame.midX, external.midX)
        XCTAssertEqual(plain.frame.maxY, external.maxY)
        let frame = CGRect(x: 0, y: 100, width: 1440, height: 900)
        let left = CGRect(x: 0, y: 968, width: 620, height: 32)
        let right = CGRect(x: 820, y: 968, width: 620, height: 32)
        let notch = IslandLayout(screen: frame, topInset: 32, left: left, right: right, expanded: true)
        XCTAssertEqual(notch.frame.midX, 720)
        XCTAssertGreaterThanOrEqual(notch.gap, 200)
        XCTAssertEqual(notch.frame.maxY, 1000)
    }

    func testToolModelAndBillingChannelFiltersAreIndependent() {
        let now = Date()
        let events = [
            UsageEvent(id: "go", source: .openCode, sessionID: "s", model: "glm-5", provider: "opencode-go", timestamp: now, reportedTotal: 10),
            UsageEvent(id: "plan", source: .openCode, sessionID: "s", model: "glm-5", provider: "zhipuai-coding-plan", timestamp: now, reportedTotal: 20),
            UsageEvent(id: "other-model", source: .openCode, sessionID: "s", model: "glm-4.7", provider: "zhipuai-coding-plan", timestamp: now, reportedTotal: 30),
            UsageEvent(id: "other-tool", source: .zcode, sessionID: "z", model: "glm-5", provider: "account:bigmodel-individual-coding-plan", timestamp: now, reportedTotal: 40)
        ]
        let overview = Overview(events: events, now: now)
        XCTAssertEqual(Set(overview.billingChannels), ["GLM 国内 Coding Plan", "OpenCode Go"])
        var selection = UsageFilter()
        selection.billingChannel = "GLM 国内 Coding Plan"
        XCTAssertEqual(Report(overview.entries, filter: selection, now: now).totals.tokens, 90)
        selection.source = .openCode
        XCTAssertEqual(Report(overview.entries, filter: selection, now: now).totals.tokens, 50)
        selection.model = "glm-5"
        let match = Report(overview.entries, filter: selection, now: now)
        XCTAssertEqual(match.totals.tokens, 20)
        XCTAssertEqual(match.matched.first?.event.provider, "zhipuai-coding-plan")
        selection.billingChannel = "OpenCode Go"
        XCTAssertEqual(Report(overview.entries, filter: selection, now: now).totals.tokens, 10)
    }

    @MainActor
    func testAvailableScreenPlacement() throws {
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("运行环境未提供可见屏幕") }
        for screen in NSScreen.screens {
            let layout = IslandLayout(screen: screen.frame, topInset: screen.safeAreaInsets.top,
                                      left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea, expanded: true)
            XCTAssertTrue(screen.frame.contains(layout.frame))
            print("TokenDog M0: screen \(Int(screen.frame.width))×\(Int(screen.frame.height)), top inset \(screen.safeAreaInsets.top), panel \(layout.frame)")
        }
    }

    @MainActor
    func testDashboardAndIslandPresentation() throws {
        let store = DesktopStore()
        let now = Date()
        let events = (0..<315).compactMap { i -> UsageEvent? in
            if i > 0 && (i % 9 == 0 || i % 9 == 8) { return nil }
            let output = 180 + (i * 97) % 2200
            return UsageEvent(id: "sample-\(i)", source: .codex, sessionID: "synthetic-\(i % 10)",
                              project: i % 3 == 0 ? "/示例/数据检查" : "/示例/本地应用",
                              model: "gpt-6.1-sol", timestamp: now.addingTimeInterval(-Double(i) * 86_400),
                              input: 700 + (i * i * 47) % 4900, output: output, cacheRead: 80, cacheWrite: 0,
                              durationMS: Double(7000 + (i * 11) % 1500))
        }
        store.overview = Overview(events: events, now: now)
        store.report = Report(store.overview.entries, filter: store.filter, now: now)
        let dashboard = NSHostingView(rootView: DashboardView(store: store).frame(width: 890, height: 680))
        dashboard.frame = CGRect(x: 0, y: 0, width: 890, height: 680)
        let window = NSWindow(contentRect: dashboard.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = dashboard
        dashboard.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(dashboard.bitmapImageRepForCachingDisplay(in: dashboard.bounds))
        dashboard.cacheDisplay(in: dashboard.bounds, to: image)
        let screenImage = NSImage(size: dashboard.bounds.size)
        screenImage.addRepresentation(image)
        let attachment = XCTAttachment(image: screenImage)
        attachment.name = "TokenDog 主窗口用量视图"
        attachment.lifetime = .keepAlways
        add(attachment)
        store.island.configure(enabled: true, store: store, onOpen: {})
        defer { store.island.configure(enabled: false, store: store, onOpen: {}) }
        let panel = try XCTUnwrap(NSApp.windows.first { $0.identifier?.rawValue == "TokenDog.Island" } as? NSPanel)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        store.island.hover(true)
        XCTAssertTrue(store.island.expanded)
        XCTAssertFalse(panel.isKeyWindow)
        if let content = panel.contentView, content.bounds.width > 0, content.bounds.height > 0 {
            content.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
            let panelImage = NSImage(size: content.bounds.size)
            panelImage.addRepresentation(bitmap)
            let islandAttachment = XCTAttachment(image: panelImage)
            islandAttachment.name = "TokenDog 灵动岛展开"
            islandAttachment.lifetime = .keepAlways
            add(islandAttachment)
        }
    }

    @MainActor
    func testYearOnOneHundredThousandEvents() throws {
        let now = Date()
        let count = 100_000
        let calendar = Calendar.current
        let events = (0..<count).map { i in
            UsageEvent(id: "fake-\(i)", source: .codex, sessionID: "fake-\(i % 53)",
                       project: "/test/project-\(i % 7)", timestamp: now.addingTimeInterval(-Double(i % 365) * 86400),
                       reportedTotal: 10)
        }
        var memory = rusage()
        _ = getrusage(RUSAGE_SELF, &memory)
        let baseline = memory.ru_maxrss
        var filter = UsageFilter()
        filter.preset = .all
        let start = ContinuousClock.now
        let overview = Overview(events: events, now: now, calendar: calendar)
        let report = Report(overview.entries, filter: filter, now: now, calendar: calendar)
        let built = ContinuousClock.now
        XCTAssertEqual(report.totals.tokens, 1_000_000)
        XCTAssertEqual(report.bins.values.reduce(0) { $0 + $1.tokens }, report.totals.tokens)
        XCTAssertEqual(report.projects.values.reduce(0) { $0 + $1.tokens }, report.totals.tokens)
        let view = VStack {
            YearWall(data: report.wall, metric: .tokens, select: { _ in })
            TrendChart(bins: report.bins, bucket: .day, metric: .tokens, select: { _ in })
        }.frame(width: 780, height: 360)
        let renderer = ImageRenderer(content: view)
        let bitmap = try XCTUnwrap(renderer.cgImage)
        let rendered = ContinuousClock.now
        XCTAssertEqual(bitmap.width, 780)
        _ = getrusage(RUSAGE_SELF, &memory)
        print("TokenDog M0: 100000 events, \(report.wall.count) daily wall cells, aggregation \(start.duration(to: built)), chart render \(built.duration(to: rendered)), peak RSS \(memory.ru_maxrss / 1_048_576) MiB (baseline \(baseline / 1_048_576) MiB)")
    }
}
