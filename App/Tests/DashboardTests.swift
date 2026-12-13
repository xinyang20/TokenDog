import SwiftUI
import TokenDogCore
import XCTest

@testable import TokenDog

final class DashboardTests: XCTestCase {
    private func database(_ events: [UsageEvent], hosted: Bool = false) throws -> (URL, UsageLedger) {
        let root = FileManager.default.temporaryDirectory.appending(
            path: "TokenDogUITests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if !hosted { addTeardownBlock { try? FileManager.default.removeItem(at: root) } }
        let file = root.appending(path: "usage.sqlite")
        let ledger = try UsageLedger(url: file)
        try ledger.upsert(events)
        return (file, ledger)
    }
    @MainActor func testMissingAndZeroAreDistinct() throws {
        let now = Date()
        let events = [
            UsageEvent(id: "one", source: .codex, sessionID: "s", timestamp: now, reportedTotal: 0),
            UsageEvent(id: "two", source: .dsh, sessionID: "s", timestamp: now),
        ]
        let (_, ledger) = try database(events)
        let totals = try ledger.totals()
        XCTAssertEqual(totals.events, 2)
        XCTAssertEqual(totals.known, 1)
        XCTAssertEqual(totals.tokenText, "0")
        XCTAssertEqual(LedgerTotals().tokenText, "—")
    }
    func testSpeedUsesMatchingDurationsAndFilteredSources() throws {
        let now = Date()
        let events = [
            UsageEvent(
                id: "1", source: .codex, sessionID: "a", timestamp: now, input: 300, output: 200,
                durationMS: 1000),
            UsageEvent(
                id: "2", source: .codex, sessionID: "a", timestamp: now, input: 300, output: 200,
                durationMS: 9000),
            UsageEvent(id: "3", source: .codex, sessionID: "a", timestamp: now, reportedTotal: 500),
            UsageEvent(id: "4", source: .dsh, sessionID: "b", timestamp: now, reportedTotal: 15),
        ]
        let (_, ledger) = try database(events)
        let totals = try ledger.totals(LedgerFilter(source: .codex))
        XCTAssertEqual(totals.tokens, 1500)
        XCTAssertEqual(totals.tpm, 6000)
        XCTAssertEqual(totals.speed, 40)
        XCTAssertEqual(totals.speedSamples, 2)
    }
    func testToolModelAndBillingChannelFiltersAreIndependent() throws {
        let now = Date()
        let events = [
            UsageEvent(
                id: "go", source: .openCode, sessionID: "s", model: "glm-5", provider: "opencode-go",
                timestamp: now, reportedTotal: 10),
            UsageEvent(
                id: "plan", source: .openCode, sessionID: "s", model: "glm-5",
                provider: "zhipuai-coding-plan", timestamp: now, reportedTotal: 20),
            UsageEvent(
                id: "other-model", source: .openCode, sessionID: "s", model: "glm-4.7",
                provider: "zhipuai-coding-plan", timestamp: now, reportedTotal: 30),
            UsageEvent(
                id: "other-tool", source: .zcode, sessionID: "z", model: "glm-5",
                provider: "account:bigmodel-individual-coding-plan", timestamp: now, reportedTotal: 40),
        ]
        let (_, ledger) = try database(events)
        var filter = LedgerFilter(provider: "GLM 国内 Coding Plan")
        XCTAssertEqual(try ledger.totals(filter).tokens, 90)
        filter.source = .openCode
        XCTAssertEqual(try ledger.totals(filter).tokens, 50)
        filter.model = "glm-5"
        XCTAssertEqual(try ledger.totals(filter).tokens, 20)
        filter.provider = "OpenCode Go"
        XCTAssertEqual(try ledger.totals(filter).tokens, 10)
    }
    @MainActor func testDisplayFormatting() {
        XCTAssertEqual(TokenUnits.preferred(for: "zh-Hans"), .chinese)
        XCTAssertEqual(TokenUnits.preferred(for: "zh-Hant"), .chinese)
        XCTAssertEqual(TokenUnits.preferred(for: "en"), .international)
        XCTAssertEqual(ShortFormat.tokens(12_345_678, units: .chinese), "1,230万")
        XCTAssertEqual(ShortFormat.tokens(1_210_000_000, units: .chinese), "12.1亿")
        XCTAssertEqual(ShortFormat.tokens(3_240, units: .chinese), "3.24千")
        XCTAssertEqual(ShortFormat.tokens(23_999_554_417, units: .international), "24.0B")
        XCTAssertEqual(ShortFormat.tokens(12_345_678, units: .international), "12.3M")
        XCTAssertEqual(ShortFormat.money(0.001), "<$0.01")
        XCTAssertEqual(ShortFormat.tokens(nil), "—")
        XCTAssertEqual(ShortFormat.project("/synthetic/Example"), "Example")
    }
    @MainActor
    func testTenThousandRequestsUseBoundedPages() async throws {
        let now = Date()
        let events = (0..<10_000).map { i in
            UsageEvent(
                id: "row-\(i)", source: .codex, sessionID: "private-id",
                project: "/synthetic/Chart", timestamp: now.addingTimeInterval(Double(-i)),
                reportedTotal: 10)
        }
        let (url, ledger) = try database(events, hosted: true)
        let session = try XCTUnwrap(ledger.session(source: .codex, id: "private-id"))
        XCTAssertEqual(session.totals.events, 10_000)
        XCTAssertFalse(session.displayTitle.contains("private-id"))
        let start = ContinuousClock.now
        let first = try ledger.details(source: .codex, sessionID: "private-id", limit: 100, offset: 0)
        let last = try ledger.details(source: .codex, sessionID: "private-id", limit: 100, offset: 9900)
        XCTAssertEqual(first.count, 100)
        XCTAssertEqual(last.count, 100)
        XCTAssertTrue(Set(first.map(\.event.id)).isDisjoint(with: last.map(\.event.id)))
        print("TokenDog R2 10,000 requests: two 100-row queries \(start.duration(to:.now))")
        let store = DesktopStore()
        store.selectedSession = SessionSelection(source: .codex, id: "private-id")
        let service = try TokenDogService(databaseURL: url)
        removeFixture(url.deletingLastPathComponent(), after: service)
        try await store.useDemonstrationService(service)
        let frame = CGRect(x: 0, y: 0, width: 1080, height: 720)
        let host = NSHostingView(rootView: SessionsView(store: store).frame(width: frame.width, height: frame.height))
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        // The list holds one page of 100 requests, each 44 points and a separator tall, not all 10,000.
        let rowHeight = 44.7
        var list: NSScrollView?
        for _ in 0..<40 {
            host.layoutSubtreeIfNeeded()
            list = tallestList(in: host)
            if (list?.documentView?.frame.height ?? 0) > 99 * rowHeight { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let mounted = try XCTUnwrap(list)
        let document = try XCTUnwrap(mounted.documentView)
        XCTAssertEqual(document.frame.height / rowHeight, 100, accuracy: 2)
        let scrollStart = ContinuousClock.now
        for row in [30.0, 55, 80, 99, 5] {
            scroll(mounted, to: min(row * rowHeight, document.frame.height - mounted.contentView.bounds.height))
            host.layoutSubtreeIfNeeded()
        }
        let visible = Int(mounted.contentView.bounds.height / rowHeight)
        XCTAssertLessThan(visible, 100)
        print("TokenDog R2 request table: 5 scrolls \(scrollStart.duration(to: .now)); \(visible) visible rows")
    }
    @MainActor
    func testDemonstrationScreens() async throws {
        let (url, _) = try database([], hosted: true)
        try DemoMode.populate(at: url)
        let store = DesktopStore()
        let service = try TokenDogService(databaseURL: url)
        removeFixture(url.deletingLastPathComponent(), after: service)
        try await store.useDemonstrationService(service)
        XCTAssertEqual(store.query.phase, .ready)
        for dark in [false, true] {
            for page in [Page.dashboard, .sessions, .models] {
                store.page = page

                let view = screen(store, page).environment(\.colorScheme, dark ? .dark : .light)
                let host = NSHostingView(rootView: view.frame(width: 1090, height: 790))
                let frame = CGRect(x: 0, y: 0, width: 1090, height: 790)
                host.frame = frame
                let window = NSWindow(
                    contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                window.contentView = host
                // A visible hosting window starts SwiftUI's asynchronous table tasks.
                window.orderBack(nil)
                try await Task.sleep(for: .milliseconds(180))
                host.layoutSubtreeIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                let img = NSImage(size: host.bounds.size)
                img.addRepresentation(bitmap)
                let attachment = XCTAttachment(image: img)
                let name =
                    page == .dashboard
                    ? "dashboard" : page == .sessions ? "sessions" : "models"
                attachment.name = "R2-\(dark ? "dark" : "light")-\(name)"
                attachment.lifetime = .keepAlways
                add(attachment)
                window.orderOut(nil)
                window.contentView = nil
            }
        }
    }
    @MainActor @ViewBuilder private func screen(_ store: DesktopStore, _ page: Page) -> some View {
        switch page {
        case .dashboard: DashboardView(store: store)
        case .sessions: SessionsView(store: store)
        case .requests: RequestAnalyticsView(store: store)
        case .models: ModelsView(store: store)
        case .quota: EmptyView()
        }
    }
}
