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
