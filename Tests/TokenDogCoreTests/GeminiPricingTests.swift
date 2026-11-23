import Foundation
import Testing
@testable import TokenDogCore

@Suite struct GeminiPricingTests {
    private func date(_ day: String) throws -> Date {
        try Date.ISO8601FormatStyle().parse(day + "T00:00:00Z")
    }

    @Test func argonTrialSharesBothOfficialTariffs() throws {
        let change = try date("2026-12-01")
        for time in [change.addingTimeInterval(-1), change] {
            let before = time < change
            let argon = try #require(PriceBook.rates(model: "gemini-4-argon", asOf: time))
            #expect(argon.inputPerMillion == (before ? 2 : 4))
            #expect(argon.cacheReadPerMillion == (before ? 0.1 : 0.2))
            #expect(argon.outputPerMillion == (before ? 10 : 20))
            #expect(argon.tierCode == "official")
            #expect(argon.sourceURL.fragment == "gemini-4-argon")
            for name in ["gemini-4-argon-trial", "models/gemini-4-argon-trial", "google/gemini-4-argon"] {
                #expect(PriceBook.rates(model: name, asOf: time) == argon)
            }
        }
        for unknown in ["gemini-4-neon-trial", "google/gemini-4-argon-2026-01-01"] {
            #expect(PriceBook.rates(model: unknown, asOf: change) == nil)
        }
    }

    @Test func proContextIncludesCachedInputAndChangesWithTheRoute() throws {
        let change = try date("2026-12-01")
        func request(_ model: String, _ cached: Int, _ time: Date) throws -> MoneyEstimate {
            try #require(PriceBook.estimate(UsageEvent(id: "request", source: .antigravity, sessionID: "session",
                model: model, timestamp: time, input: 199_000, output: 200, cacheRead: cached)))
        }
        let before = change.addingTimeInterval(-1)
        let base = try request("gemini-2.5-pro", 1_000, before)
        #expect(base.inputPerMillion == 1.25 && base.cacheReadPerMillion == 0.125 && base.outputPerMillion == 10)
        let long = try request("gemini-2.5-pro", 1_001, before)
        #expect(long.inputPerMillion == 2.5 && long.cacheReadPerMillion == 0.25 && long.outputPerMillion == 15)
        let routed = try request("gemini-2.5-pro", 1_001, change)
        #expect(routed.inputPerMillion == 0.75 && routed.cacheReadPerMillion == 0.075 && routed.outputPerMillion == 3.75)
        let pro = try request("gemini-3.1-pro-preview-customtools", 1_001, before)
        #expect(pro.inputPerMillion == 4 && pro.cacheReadPerMillion == 0.4 && pro.outputPerMillion == 18)
    }

    @Test func currentHistoricAndScheduledFlashRates() throws {
        let reroute = try date("2026-10-08")
        let standard = try date("2027-01-01")
        let discount = try date("2026-08-13")
        #expect(PriceBook.rates(model: "gemini-3.6-flash", asOf: discount.addingTimeInterval(-1))?.outputPerMillion == 7.5)
        #expect(PriceBook.rates(model: "gemini-3.6-flash", asOf: discount)?.outputPerMillion == 3.75)
        #expect(PriceBook.rates(model: "gemini-3.5-flash", asOf: reroute.addingTimeInterval(-1))?.outputPerMillion == 9)
        for id in ["gemini-3.5-flash", "gemini-3.6-flash", "gemini-3.7-flash", "gemini-3.8-flash"] {
            #expect(PriceBook.rates(model: id, asOf: reroute)?.outputPerMillion == 3.75)
            #expect(PriceBook.rates(model: id, asOf: standard)?.outputPerMillion == 7.5)
        }
        #expect(PriceBook.rates(model: "gemini-3.8-flash-tts", asOf: standard)?.outputPerMillion == 18)
        #expect(PriceBook.rates(model: "gemini-4-neon", asOf: standard)?.cacheReadPerMillion == 0.15)
        #expect(PriceBook.rates(model: "gemini-2.5-flash", asOf: standard, provider: "cursor")?.sourceURL.host == "cursor.com")
    }

    @Test func ledgerUpgradeRepricesExistingRawModelIDsOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "ledger.sqlite")
        let time = try date("2026-11-23")
        let names = ["gemini-4-argon-trial", "models/gemini-4-argon", "google/gemini-3.8-flash"]
        do {
            let ledger = try UsageLedger(url: url)
            try ledger.upsert(names.map {
                UsageEvent(id: $0, source: .antigravity, sessionID: "session", model: $0, timestamp: time,
                           input: 1_000_000, output: 0, cacheRead: 0)
            })
            let current = PriceBook.updates.snapshot()
            let previous = PriceCatalog(official: current.official.filter { !$0.key.hasPrefix("gemini-") },
                                        additional: [:], version: "old")
            #expect(try ledger.applyCatalog(previous) == 3)
            #expect(try ledger.totals().pricedEvents == 0)
            try LedgerProjection.save(ledger.db, "catalog", "2026.11.r5.6/old")
        }
        let reopened = try UsageLedger(url: url)
        let total = try reopened.totals()
        #expect(total.events == 3 && total.pricedEvents == 3 && total.usd == 4.75)
        #expect(Set(try reopened.groups(.model).map(\.key)) == Set(names))
        #expect(try reopened.applyCatalog(PriceBook.updates.snapshot()) == 0)
    }
}
