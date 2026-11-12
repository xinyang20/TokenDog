import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class MenuQuotaIsolationTests: XCTestCase {
    func testMenuCanPairMissingResetWithoutChangingQuotaPageOrIslandFavorites() throws {
        let center = QuotaCenter(demoState: .empty)
        center.applyReadingEnabled(true, for: .go)
        center.pinned = "go"
        let observed = Date.now
        let reset = observed.addingTimeInterval(600)
        let metric = QuotaMetric("周窗口", 25, "%")
        let weekly = SubscriptionWindowSample(plan: .openCodeGo, pool: .plan, scope: "", windowKey: "weekly",
            label: "周窗口", cycle: .weekly, observedAt: observed, resetsAt: reset, percentUsed: 25)
        let resetOnly = SubscriptionWindowSample(plan: .openCodeGo, pool: .plan, scope: "", windowKey: "daily",
            label: "日窗口", cycle: .daily, observedAt: observed, resetsAt: reset, percentUsed: nil)
        try center.keep(.init(observedAt: observed, metrics: [metric], windowSamples: [weekly, resetOnly]), key: "go")

        let mainID = "go/metric/%/周窗口/0"
        let page = center.visibleLines(for: "go", now: reset)
        XCTAssertEqual(page.map(\.id), [mainID])
        XCTAssertNil(page.first?.reset)
        XCTAssertEqual(page.first?.usedPercent, 25)
        XCTAssertEqual(center.favorites.map(\.id), [mainID])
        XCTAssertNil(center.favorites.first?.menuReadingSource)

        let menu = center.favoriteLines(at: observed, forMenu: true)
        XCTAssertEqual(menu.map(\.reset), [reset, reset])
        XCTAssertEqual(menu.map(\.usedPercent), [25, nil])
        XCTAssertTrue(menu.allSatisfy { $0.menuReadingSource == "OpenCode Go 官方接口" })
        XCTAssertTrue(center.favoriteLines(at: reset, forMenu: true).allSatisfy { $0.value == "已重置，等待新数据" })
    }
}
