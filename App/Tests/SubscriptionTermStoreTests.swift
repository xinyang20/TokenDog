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

    func testGoogleOnePriceAndRenewalMoveIntoTheSubscriptionRecordOnce() throws {
        let (prefs, folder, cleanup) = try store()
        defer { cleanup() }
        let renewal = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 10, to: .now))
        let old = GoogleMembership(tier: "AI Pro", sharing: "individual", price: Decimal(string: "19.99"), currency: "USD", renewal: renewal)
        prefs.set(try JSONEncoder().encode(["google-one-manual": old]), forKey: "quota.googleMemberships")
        let center = QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs)
        let term = try XCTUnwrap(center.subscriptionTerm(for: "googleCredits"))
        XCTAssertEqual(term.planName, "AI Pro")
        XCTAssertEqual(term.prices.first?.amount, Decimal(string: "19.99"))
        if CalendarDay(renewal).day <= 28 { XCTAssertEqual(term.renewal(on: CalendarDay(.now)), .renews(CalendarDay(renewal), days: 10)) }
        XCTAssertNil(center.googleMembership?.price)
        XCTAssertNil(center.googleMembership?.renewal)
        XCTAssertEqual(center.googleMembership?.sharing, "individual")
        let reopened = QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs)
        XCTAssertEqual(reopened.subscriptionTerms.count, 1)
    }
}
