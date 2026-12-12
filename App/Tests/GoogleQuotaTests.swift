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

    func testGoogleQuotaSourcesAreOptIn() {
        XCTAssertTrue(QuotaCenter.optInDesktopKeys.isSuperset(of: ["googleCredits", "antigravity"]))
        XCTAssertEqual(SubscriptionPlan.googleAI.windowTitle, "Antigravity")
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
        try center.importAgy(credits(19, first))
        try center.importAgy(credits(0, first.addingTimeInterval(300)), manual: true)
        try center.importAgy(credits(19, first))
        let reopened = QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs)
        XCTAssertEqual(reopened.displayedSnapshot("googleCredits")?.metrics.first?.value, 0)
        XCTAssertTrue(reopened.displayedSnapshot("googleCredits")?.manuallyEnteredBalance == true)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: folder.path).contains { $0.hasSuffix(".jsonl") })
        reopened.linkAgyProfile(true)
        XCTAssertEqual(reopened.agyHistoryScope, "agy-google-one-manual")
        prefs.set("earlier-profile", forKey: "quota.linkedAgyProfile")
        let linkedEarlier = QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs)
        XCTAssertEqual(linkedEarlier.agyHistoryScope, "agy-earlier-profile")
    }
}
