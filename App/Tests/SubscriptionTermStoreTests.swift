import Foundation
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class SubscriptionTermStoreTests: XCTestCase {
    private func store() throws -> (UserDefaults, URL, () -> Void) {
        let suite = "TokenDog.test.terms." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        return (prefs, folder, { prefs.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) })
    }

    func testTermsPersistAndMatchTheirCardAndAccount() throws {
        let (prefs, folder, cleanup) = try store()
        defer { cleanup() }
        let center = QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs)
        let start = try XCTUnwrap(CalendarDay("2026-01-31"))
        let term = SubscriptionTerm(binding: .init(card: "claude"), planName: "Max", start: start,
                                    prices: [.init(effective: start, amount: 100, currency: "USD")])
        try center.saveSubscriptionTerm(term)
        try center.saveSubscriptionTerm(SubscriptionTerm(binding: .init(card: "cursor", account: "another-account"), planName: "Pro", start: start))
        let reopened = QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs)
        XCTAssertEqual(reopened.subscriptionTerm(for: "claude"), term)
        XCTAssertNil(reopened.subscriptionTerm(for: "cursor"))
        XCTAssertNil(reopened.subscriptionTerm(for: "codex"))
        try reopened.removeSubscriptionTerm(term.id)
        XCTAssertNil(QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs).subscriptionTerm(for: "claude"))
    }

    func testGoogleSubscriptionMovesFromTheCreditsCardToAntigravity() throws {
        let (prefs, folder, cleanup) = try store()
        defer { cleanup() }
        let start = try XCTUnwrap(CalendarDay("2026-11-05"))
        let earlier = SubscriptionTerm(binding: .init(card: "googleCredits"), planName: "AI Pro", start: start)
        prefs.set(try JSONEncoder().encode(SubscriptionTermDocument(terms: [earlier])), forKey: QuotaCenter.subscriptionTermsKey)
        let center = QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs)
        XCTAssertNil(center.subscriptionTerm(for: "googleCredits"))
        XCTAssertEqual(center.subscriptionTerm(for: "antigravity")?.id, earlier.id)
        XCTAssertEqual(center.windowPlan(for: "antigravity"), .googleAI)
        XCTAssertEqual(center.subscriptionPools(for: "antigravity"), [.agyGemini, .agyOther, .agyArgon])
    }
}

extension SubscriptionTermStoreTests {
    func testExpiryFollowsTheSelectedCycle() {
        let today = CalendarDay(.now)
        let started = today.addingDays(-10)
        XCTAssertEqual(SubscriptionTermSheet.suggestedStop(interval: .year, count: 1, basis: .calendar, start: started),
                       started.addingMonths(12, anchorDay: started.day))
        XCTAssertEqual(SubscriptionTermSheet.suggestedStop(interval: .month, count: 1, basis: .fixedDays, start: started), started.addingDays(30))
        let later = today.addingDays(5)
        XCTAssertEqual(SubscriptionTermSheet.suggestedStop(interval: .quarter, count: 2, basis: .calendar, start: later),
                       later.addingMonths(6, anchorDay: later.day))
        let old = today.addingDays(-45)
        let next = SubscriptionTermSheet.suggestedStop(interval: .month, count: 1, basis: .fixedDays, start: old)
        XCTAssertEqual(next, old.addingDays(60))
    }
}

@MainActor final class RetiredGeminiTests: XCTestCase {
    func testGeminiAppsSnapshotsAndSettingsAreRemovedOnLaunch() throws {
        let suite = "TokenDog.test.gemini." + UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        defer { prefs.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let snapshot = try JSONEncoder().encode(QuotaSnapshot(observedAt: .now, metrics: [QuotaMetric("5 小时", 10, "%")]))
        for name in ["web-scope", "manual-scope", "go-scope"] { try snapshot.write(to: folder.appending(path: name + ".json")) }
        prefs.set(["geminiWeb": "web-scope", "geminiWeb.manual": "manual-scope", "go": "go-scope"], forKey: "quota.scopes")
        prefs.set(true, forKey: "quota.enabled.geminiWeb")
        prefs.set(["geminiWeb": Date.now, "go": Date(timeIntervalSince1970: 1_800_000_000)], forKey: "quota.lastAttempts")
        let center = QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs)
        XCTAssertEqual(prefs.dictionary(forKey: "quota.scopes") as? [String: String], ["go": "go-scope"])
        XCTAssertNil(prefs.object(forKey: "quota.enabled.geminiWeb"))
        XCTAssertEqual((prefs.dictionary(forKey: "quota.lastAttempts") as? [String: Date])?.keys.sorted(), ["go"])
        XCTAssertEqual(center.lastRefreshAttempt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "web-scope.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appending(path: "manual-scope.json").path))
        XCTAssertNotNil(center.snapshots["go"])
    }
}
