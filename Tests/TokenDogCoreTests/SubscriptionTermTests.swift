import Foundation
import Testing
@testable import TokenDogCore

struct SubscriptionTermTests {
    func day(_ text: String) -> CalendarDay { CalendarDay(text)! }
    func term(_ start: String, interval: BillingInterval = .month, count: Int = 1, basis: BillingBasis = .calendar, autoRenew: Bool = true,
              end: String? = nil, prices: [SubscriptionPrice] = []) -> SubscriptionTerm {
        SubscriptionTerm(binding: .init(card: "claude"), planName: "Max", interval: interval, intervalCount: count, basis: basis,
                         start: day(start), autoRenew: autoRenew, end: end.map(day), prices: prices)
    }

    @Test func monthEndAnchorDoesNotDrift() {
        let t = term("2026-01-31")
        #expect((0...4).map { t.boundary($0).description } == ["2026-01-31", "2026-02-28", "2026-03-31", "2026-04-30", "2026-05-31"])
        #expect(term("2024-02-29", interval: .year).boundary(1).description == "2025-02-28")
        #expect(term("2026-11-15", count: 3).boundary(1).description == "2027-02-15")
    }

    @Test func currentPeriodAndRenewal() {
        let t = term("2026-01-31")
        let period = t.period(containing: day("2026-03-05"))
        #expect(period?.start == day("2026-02-28") && period?.end == day("2026-03-31") && period?.index == 1)
        #expect(t.renewal(on: day("2026-03-05")) == .renews(day("2026-03-31"), days: 26))
        #expect(t.renewal(on: day("2026-03-31")) == .renews(day("2026-03-31"), days: 0))
        #expect(t.renewal(on: day("2026-01-20")) == .renews(day("2026-01-31"), days: 11))
        #expect(t.period(containing: day("2026-01-30")) == nil)
        #expect(t.periods(through: day("2026-03-31")).map(\.start.description) == ["2026-03-31", "2026-02-28", "2026-01-31"])
    }

    @Test func nonRenewingCoverageStops() {
        let once = term("2026-05-10", autoRenew: false)
        #expect(once.stop == day("2026-06-10"))
        #expect(once.renewal(on: day("2026-06-05")) == .expires(day("2026-06-10"), days: 5))
        #expect(once.renewal(on: day("2026-06-10")) == .expired(day("2026-06-10")))
        #expect(once.period(containing: day("2026-06-10")) == nil)
        #expect(once.periods(through: day("2026-09-01")).map(\.start.description) == ["2026-05-10"])
        let cancelled = term("2026-01-10", autoRenew: false, end: "2026-04-10")
        #expect(cancelled.periods(through: day("2026-12-01")).count == 3)
        #expect(term("2026-01-10", autoRenew: true, end: "2026-04-10").end == nil)
    }

    @Test func priceFollowsEffectiveDate() {
        let t = term("2026-01-05", prices: [
            .init(effective: day("2026-03-05"), amount: 25, currency: "USD"),
            .init(effective: day("2026-01-05"), amount: 20, currency: "USD"),
            .init(effective: day("2026-02-05"), amount: 1, currency: "EUR"),
        ])
        #expect(t.prices.map(\.amount) == [20, 25])
        #expect(t.price(for: t.period(containing: day("2026-02-20"))!)?.amount == 20)
        #expect(t.price(for: t.period(containing: day("2026-03-05"))!)?.amount == 25)
        let late = term("2026-01-05", prices: [.init(effective: day("2026-02-01"), amount: 10, currency: "CNY")])
        #expect(late.price(for: late.period(containing: day("2026-01-10"))!) == nil)
    }

    @Test func reminderLevels() {
        #expect([-1, 0, 3, 4, 7, 8].map(ExpiryReminder.init(days:)) == [.none, .urgent, .urgent, .soon, .soon, .none])
        let d: TimeInterval = 86_400
        #expect([0, 1, 3 * d, 3 * d + 1, 7 * d, 7 * d + 1].map(ExpiryReminder.init(remaining:)) == [.none, .urgent, .urgent, .soon, .soon, .none])
        #expect(SubscriptionRenewal.expired(day("2026-01-01")).reminder == .none)
    }

    @Test func valueIsConvertedToThePriceCurrency() {
        let rates = [MonthlyRate(month: "2026-03", rate: 7, days: 20, first: "2026-03-02", last: "2026-03-31",
                                 source: URL(string: "https://example.com")!, fetched: .now, backfilled: false)]
        let money = [
            MoneyBucket(month: "2026-03", source: .claude, channel: "claude_unconfirmed", tier: "", usd: 30, cny: nil),
            MoneyBucket(month: "2026-03", source: .zcode, channel: "glm_cn_coding", tier: "", usd: nil, cny: 70),
        ]
        let usd = SubscriptionValue(money: money, price: .init(effective: day("2026-03-01"), amount: 20, currency: "USD"), rates: rates)
        #expect(usd.value == 40 && usd.ratio == 2 && !usd.missingRate)
        let cny = SubscriptionValue(money: money, price: .init(effective: day("2026-03-01"), amount: 0, currency: "CNY"), rates: rates)
        #expect(cny.value == 280 && cny.ratio == nil)
        let missing = SubscriptionValue(money: money, price: .init(effective: day("2026-03-01"), amount: 20, currency: "USD"), rates: [])
        #expect(missing.value == 30 && missing.missingRate)
    }

    @Test func storedDatesAreCalendarStrings() throws {
        let data = try JSONEncoder().encode(term("2026-02-03", prices: [.init(effective: day("2026-02-03"), amount: Decimal(string: "19.99")!, currency: "USD")]))
        let text = String(decoding: data, as: UTF8.self)
        #expect(text.contains("\"start\":\"2026-02-03\"") && text.contains("\"amount\":\"19.99\""))
        #expect(try JSONDecoder().decode(SubscriptionTerm.self, from: data).prices.first?.amount == Decimal(string: "19.99"))
        #expect(CalendarDay("2026-02-30") == nil && CalendarDay("2026-2-3") == nil)
        #expect(SubscriptionBinding(card: "cursor").matches(card: "cursor", account: "a"))
        #expect(!SubscriptionBinding(card: "cursor", account: "b").matches(card: "cursor", account: "a"))
    }
}

extension SubscriptionTermTests {
    @Test func quartersAndFixedDayPeriods() throws {
        #expect(term("2026-11-30", interval: .quarter).boundary(1).description == "2027-02-28")
        #expect(term("2026-11-30", interval: .quarter, count: 2).boundary(1).description == "2027-05-30")
        let fixed = term("2026-01-31", basis: .fixedDays)
        #expect((0...2).map { fixed.boundary($0).description } == ["2026-01-31", "2026-03-02", "2026-04-01"])
        #expect(fixed.renewal(on: day("2026-03-01")) == .renews(day("2026-03-02"), days: 1))
        #expect(fixed.period(containing: day("2026-03-02"))?.index == 1)
        #expect(term("2026-01-01", interval: .quarter, basis: .fixedDays).boundary(1).description == "2026-04-01")
        #expect(term("2026-01-01", interval: .year, basis: .fixedDays).boundary(1).description == "2027-01-01")
        #expect(term("2026-01-01", count: 99).intervalCount == SubscriptionTerm.counts.upperBound)
        let stored = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","binding":{"card":"go"},"planName":"Go","interval":"month","intervalCount":1,"start":"2026-01-05","autoRenew":true,"prices":[],"updatedAt":0}"#
        #expect(try JSONDecoder().decode(SubscriptionTerm.self, from: Data(stored.utf8)).basis == .calendar)
    }
}
