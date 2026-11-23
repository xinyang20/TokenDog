import XCTest
import TokenDogCore
@testable import TokenDog

@MainActor final class GoogleQuotaTests: XCTestCase {
    func testEndingLocalProAttributionKeepsEarlierPeriods() throws {
        let start = Date(timeIntervalSince1970: 1_795_430_000)
        let end = start.addingTimeInterval(200)
        let active = try AgyBilling.updated(Data(), active: true, at: start)
        XCTAssertEqual(try AgyBilling.updated(active, active: true, at: end), active)
        let stopped = try AgyBilling.updated(active, active: false, at: end)
        let resumed = try AgyBilling.updated(stopped, active: true, at: end.addingTimeInterval(100))
        XCTAssertEqual(try AgyBilling.periods(resumed), [DateInterval(start: start, end: end),
            DateInterval(start: end.addingTimeInterval(100), end: .distantFuture)])
    }

    func testPartialGeminiResponseAndFailureKeepDistinctTimestamps() throws {
        let center = QuotaCenter(demoState: .ready)
        center.applyReadingEnabled(true, for: .geminiWeb)
        let first = Date.now.addingTimeInterval(-600)
        func result(_ pools: String, at date: Date) throws -> QuotaSnapshot {
            try QuotaDecoder.decode(Data(("[{\"data\":{\"viewer\":{\"rpcs\":{\"getUsageInfo\":{\"pools\":[" + pools + "]}}}}}]").utf8),
                                    for: .geminiWeb, at: date)
        }
        let short = #"{"poolType":"GXU_FIVE_HOURLY","percentageUsed":0.24}"#
        let weekly = #"{"poolType":"GXU_WEEKLY","percentageUsed":0}"#
        try center.acceptProvider(result(short + "," + weekly, at: first), for: .geminiWeb)
        try center.acceptProvider(result(weekly, at: .now), for: .geminiWeb)
        XCTAssertEqual(center.snapshots["geminiWeb"]?.metrics.count, 1)
        XCTAssertEqual(center.snapshots["geminiWeb"]?.previouslyReportedWindows?.first?.observedAt, first)
        XCTAssertEqual(center.quotaNotices("geminiWeb", manual: false).count, 1)
        center.rejectProvider(.geminiWeb, error: QuotaFailure.credential)
        XCTAssertFalse(center.enabled.contains(.geminiWeb))
        XCTAssertEqual(center.displayedSnapshot("geminiWeb")?.metrics.first?.value, 0)
        XCTAssertNil(center.menuQuotaScope(for: "geminiWeb"))
    }

    func testGoogleQuotaSourcesAreOptIn() {
        XCTAssertTrue(QuotaCenter.optInDesktopKeys.isSuperset(of: ["googleCredits", "antigravity"]))
        XCTAssertEqual(SubscriptionPlan.googleAI.windowTitle, "Google One · Google AI")
    }

    func testOfflineGoogleProfileAndLatestReportsSurviveReopen() throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let center = QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs)
        XCTAssertNil(center.agyHistoryScope)
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        func credits(_ balance: Double, _ date: Date) -> (key: String, snapshot: QuotaSnapshot) {
            ("googleCredits", .init(observedAt: date, metrics: [.init("Google AI credits", balance, "credits")]))
        }
        try center.saveGoogleMembership(.init(tier: "Example plan", sharing: "family"))
        try center.importAgy(credits(19, first))
        try center.importAgy(credits(0, first.addingTimeInterval(300)), manual: true)
        try center.importAgy(credits(19, first))
        let reopened = QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs)
        XCTAssertEqual(reopened.googleMembership?.sharing, "family")
        XCTAssertEqual(reopened.displayedSnapshot("googleCredits")?.metrics.first?.value, 0)
        XCTAssertTrue(reopened.displayedSnapshot("googleCredits")?.manuallyEnteredBalance == true)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.hasSuffix(".jsonl") })
        prefs.set(["geminiWeb": UUID().uuidString], forKey: "quota.scopes")
        let otherAccount = QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs)
        XCTAssertNil(otherAccount.googleMembership)
        XCTAssertNil(otherAccount.agyHistoryScope)
    }
}
