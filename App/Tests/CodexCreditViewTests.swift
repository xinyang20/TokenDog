import XCTest
@testable import TokenDogCore
@testable import TokenDog

@MainActor final class CodexCreditViewTests: XCTestCase {
    func testCreditsAreSelectableOutsideWindowsAndRecalculateBilling() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let center = QuotaCenter(demoState: .empty, historyDirectory: dir)
        let root = dir.appending(path: "profile")
        center.activateCodexRoot(root)
        let now = Date.now
        func accept(_ amount: String, at: Date) throws {
            let data = Data("""
            {"result":{"accountId":"example","rateLimits":{"primary":{"usedPercent":100,"windowDurationMins":300,"resetsAt":\(Int(now.timeIntervalSince1970)+600)},"credits":{"balance":"\(amount)"}}}}
            """.utf8)
            center.acceptCodex(try CodexLiveQuota.decode(data, observedAt: at))
        }
        try accept("50", at: now.addingTimeInterval(-120))
        await center.waitForCreditHistory()
        let scope = try XCTUnwrap(center.menuQuotaScope(for: "codex"))
        let service = try TokenDogService(databaseURL: dir.appending(path: "ledger.sqlite"))
        let rows = [-180, -60].map { offset in
            UsageEvent(id: String(offset), source: .codex, sessionID: "s", model: "gpt-4o", provider: "openai",
                       timestamp: now.addingTimeInterval(Double(offset)), input: 10, output: 1, cacheRead: 0)
        }
        try UsageLedger(url: dir.appending(path: "ledger.sqlite")).upsert(rows)
        let interval = DateInterval(start: now.addingTimeInterval(-3600), end: now)
        let cache = WindowUsageCache(center: center)
        func bill() async throws -> SubscriptionAmounts? {
            try await PeriodUsage.load([interval], plan: .chatGPT, pools: [.plan], cache: cache, service: service,
                                       revision: 1, reload: center.creditRevision)[interval]?.amounts
        }
        let before = try await bill()
        XCTAssertEqual(before?.tokens, 22)
        try accept("49.25", at: now)
        await center.waitForCreditHistory()
        XCTAssertFalse(center.creditHistoryFailed)
        XCTAssertEqual(center.creditHistory.points.last?.change, Decimal(string: "-0.75"))
        XCTAssertEqual(center.visibleWindowSamples(for: "codex", scope: scope).count, 1)
        let option = try XCTUnwrap(center.menuQuotaOptions(at: now).first { $0.id.kind == .balance })
        XCTAssertNil(option.percentText)
        XCTAssertNil(option.resetsAt)
        center.setTrackedMenuQuotas([option.id])
        XCTAssertEqual(center.menuPanelLines(at: now).first?.value, CreditText.amount(49.25))
        center.setVisible(false, provider: "codex", line: "codexCredits")
        XCTAssertTrue(center.menuPanelLines(at: now).isEmpty)
        let after = try await bill()
        XCTAssertEqual(after?.tokens, 11)
        XCTAssertEqual(after?.usd, before?.usd.map { $0 / 2 })
        let window = try await cache.load([.init(plan: .chatGPT, pool: .plan, interval: interval)],
                                          service: service, revision: 1, reload: center.creditRevision)
        XCTAssertEqual(window[interval]?.primary.tokens, 11)
        center.activateCodexRoot(dir.appending(path: "other"))
        XCTAssertTrue(center.creditHistory.points.isEmpty)
        await center.waitForCreditHistory()
        XCTAssertTrue(center.creditHistory.exclusions.isEmpty)
    }
}
