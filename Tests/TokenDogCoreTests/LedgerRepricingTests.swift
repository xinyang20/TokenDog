import Foundation
import Testing
@testable import TokenDogCore

@Suite struct LedgerRepricingTests {
    @Test func scopedGoPriceChangesReachZCodeTemplatesOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = try UsageLedger(url: dir.appending(path: "test.sqlite"))
        let date = Date()
        let providers = ["opencode-go-messages-2", "other"]
        try ledger.upsert(providers.map { provider in
            UsageEvent(id: provider, source: .zcode, sessionID: "s", model: "fixture", provider: provider,
                       timestamp: date, input: 1_000_000, output: 0, cacheRead: 0)
        })
        let row = PriceRow(models: ["opencode-go/fixture"], currency: "USD", source: PriceFeed.modelsDev.url,
                           since: date, input: 3, output: 4, read: 1, write: nil, rule: nil)
        let catalog = PriceCatalog(official: PriceBook.updates.official, additional: ["opencode-go/fixture": [row]], version: "fixture")
        #expect(try ledger.applyCatalog(catalog) == 1)
        #expect(try ledger.applyCatalog(catalog) == 0)
        let total = try ledger.totals()
        #expect(total.events == 2 && total.pricedEvents == 1 && total.usd == 3)
        let window = DateInterval(start: date, duration: 1)
        let go = try ledger.subscriptionUsage(plan: .openCodeGo, interval: window)
        #expect(go.confirmed.records == 1 && go.confirmed.usd == 3)
    }

    @Test func independentDevinPromptOnlyEstablishesAnExhaustedCacheLane() {
        func result(_ read: Int?, _ write: Int?, context: Int?) -> (estimate: MoneyEstimate?, reason: String) {
            let event = UsageEvent(id: "usage", source: .devinCLI, sessionID: "s",
                model: "claude-opus-5-5-medium", provider: "devin", timestamp: Date(timeIntervalSince1970: 1_794_512_000),
                input: 12, output: 2, cacheRead: read, cacheWrite: write, contextTokens: context)
            return PriceBook.codedValuation(event, catalog: PriceBook.updates.snapshot())
        }
        #expect(result(8, nil, context: 20).estimate == result(8, 0, context: 20).estimate)
        #expect(result(8, nil, context: 20).estimate?.tierCode == "official")
        #expect(result(8, nil, context: 21).reason == "missing_cache_write")
        #expect(result(8, nil, context: nil).reason == "missing_cache_write")
        let created = result(nil, 8, context: 20).estimate
        #expect(created?.cacheWriteDefault == .fiveMinutes && created?.cacheWritePerMillion == 5)
        #expect(created?.amount == Decimal(string: "0.000128"))
        #expect(result(nil, 8, context: 21).reason == "missing_cache_read")
    }

    @Test func reopeningEarlierRulesRebuildsEveryFactOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "old.sqlite")
        let date = Date(timeIntervalSince1970: 1_794_512_000)
        do {
            let old = try UsageLedger(url: url)
            let events = [SourceKind.devinCLI, .devinDesktop].map { source in
                UsageEvent(id: source.rawValue, source: source, sessionID: source.rawValue,
                    model: "claude-opus-5-5-high", provider: source == .devinCLI ? "devin" : nil,
                    timestamp: date, input: 1, output: 2, cacheRead: 3, cacheWrite: 4)
            }
            try old.upsert(events + [UsageEvent(id: "other", source: .openCode, sessionID: "c",
                model: "unlisted", timestamp: date, input: 10, output: 2)])
            try old.db.execute("""
                UPDATE event_facts SET currency=NULL, amount=NULL, price_exact=NULL, price_ref=NULL,
                    price_tier='', price_reason='missing_write_rate', price_status='unpriced'
                    WHERE source IN ('devinCLI','devinDesktop');
                UPDATE event_facts SET price_version='2026.11.r4.3';
                """)
            try LedgerProjection.flush(old.db)
            try LedgerProjection.save(old.db, "catalog", "2026.11.r4.3/" + PriceBook.updates.version)
            #expect(try old.totals().pricedEvents == 0)
        }
        for _ in 0..<2 {
            let ledger = try UsageLedger(url: url)
            let totals = try ledger.totals()
            #expect(totals.pricedEvents == 2 && totals.pricedTokens == 20)
            #expect(CacheWriteDefault.notes(in: totals.money) == [CacheWriteDefault.fiveMinutes.label])
            for detail in try ledger.details() where detail.event.source != .openCode {
                #expect(detail.estimate?.amount == Decimal(string: "0.0000646"))
            }
            let versions = try ledger.db.prepare("SELECT DISTINCT price_version FROM event_facts")
            #expect(try versions.next() && versions.text(0) == PriceBook.rulesVersion)
            #expect(try !versions.next())
            #expect(try LedgerProjection.setting(ledger.db, "catalog", String.self) == PriceBook.catalogVersion)
        }
    }

    @Test func reopeningTheRulesBeforeDefaultLifetimesRepricesOnlyUnpricedRecords() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "old.sqlite")
        let date = Date(timeIntervalSince1970: 1_794_512_000)
        do {
            let old = try UsageLedger(url: url)
            try old.upsert([
                UsageEvent(id: "created", source: .devinCLI, sessionID: "a", model: "gpt-6-astra-medium", provider: "devin",
                    timestamp: date, input: 1, output: 2, cacheRead: 3, cacheWrite: 4),
                UsageEvent(id: "priced", source: .openCode, sessionID: "c", model: "gpt-5.5", provider: "openai",
                    timestamp: date, input: 10, output: 2, cacheRead: 0, cacheWrite: 0),
                UsageEvent(id: "unlisted", source: .openCode, sessionID: "c", model: "unlisted", provider: "openai",
                    timestamp: date, input: 10, output: 2, cacheRead: 0, cacheWrite: 0)])
            try old.db.execute("""
                UPDATE event_facts SET currency=NULL, amount=NULL, price_exact=NULL, price_ref=NULL,
                    price_tier='', price_reason='missing_write_rate', price_status='unpriced'
                    WHERE source='devinCLI';
                UPDATE event_facts SET price_version='2026.11.r5.1';
                """)
            try LedgerProjection.flush(old.db)
            try LedgerProjection.save(old.db, "catalog", "2026.11.r5.1/" + PriceBook.updates.version)
            #expect(try old.totals().pricedEvents == 1)
        }
        for _ in 0..<2 {
            let ledger = try UsageLedger(url: url)
            let totals = try ledger.totals()
            #expect(totals.pricedEvents == 2 && totals.pricedTokens == 22)
            #expect(CacheWriteDefault.notes(in: totals.money) == [CacheWriteDefault.thirtyMinutes.label])
            let details = try ledger.details()
            #expect(details.first { $0.event.id == "created" }?.estimate?.amount == Decimal(string: "0.000163"))
            #expect(details.first { $0.event.id == "created" }?.priceVersion == PriceBook.rulesVersion)
            // Records whose valuation is unaffected keep the version that priced them.
            #expect(details.filter { $0.event.source == .openCode }.allSatisfy { $0.priceVersion == "2026.11.r5.1" })
            #expect(try LedgerProjection.setting(ledger.db, "catalog", String.self) == PriceBook.catalogVersion)
        }
    }

    @Test func reopeningTheRulesBeforeRoutingVariantsRepricesAntigravityAndOwnerFreeRecords() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "old.sqlite")
        let date = Date(timeIntervalSince1970: 1_795_000_000)
        do {
            let old = try UsageLedger(url: url)
            try old.upsert([
                UsageEvent(id: "variant", source: .antigravity, sessionID: "a", model: "claude-opus-5-5-low", provider: "google-ai-pro",
                    timestamp: date, input: 1_000_000, output: 0, cacheRead: 0),
                UsageEvent(id: "local", source: .dsh, sessionID: "d", model: "qwen/qwen3.8-27b", provider: "local-lm-studio",
                    timestamp: date, input: 10, output: 2, cacheRead: 0, cacheWrite: 0),
                UsageEvent(id: "unnamed", source: .droid, sessionID: "f", model: nil, provider: "anthropic",
                    timestamp: date, input: 10, output: 2, cacheRead: 0, cacheWrite: 0)])
            try old.db.execute("""
                UPDATE event_facts SET currency=NULL, amount=NULL, price_exact=NULL, price_ref=NULL,
                    price_tier='', price_reason='missing_rate', price_status='unpriced', price_version='2026.11.r5.7';
                """)
            try LedgerProjection.flush(old.db)
            try LedgerProjection.save(old.db, "catalog", "2026.11.r5.7/" + PriceBook.updates.version)
            #expect(try old.totals().pricedEvents == 0)
        }
        let ledger = try UsageLedger(url: url)
        let totals = try ledger.totals()
        #expect(totals.pricedEvents == 3 && totals.usd == 4)
        let details = try ledger.details()
        let variant = try #require(details.first { $0.event.id == "variant" })
        #expect(variant.event.model == "claude-opus-5-5-low" && variant.estimate?.tierCode == "official_unrecorded_write")
        #expect(TariffDefault.notes(in: totals.money) == [UnrecordedWrite.label])
        #expect(details.filter { $0.event.id != "variant" }.allSatisfy { $0.estimate?.tierCode == "free" })
    }

    @Test func changedProviderAndIntervalMatchFullPriceEvaluation() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = try UsageLedger(url: dir.appending(path: "fixture.sqlite"))
        let url = URL(string: "tokendog://prices/manual")!
        func rate(_ price: Int, _ epoch: Int) -> PriceRow {
            PriceRow(models: ["route/sample"], currency: "USD", source: url,
                     since: Date(timeIntervalSince1970: Double(epoch)), input: Decimal(price),
                     output: 1, read: 0, write: 0, rule: nil)
        }
        var events: [UsageEvent] = []
        for provider in ["route", "other"] {
            for time in [5,10,20,29,30,45] {
                events.append(UsageEvent(id: provider + String(time), source: .dsh, sessionID: "fixture",
                    model: "sample", provider: provider, timestamp: Date(timeIntervalSince1970: Double(time)),
                    input: 1_000_000, output: 0, cacheRead: 0, cacheWrite: 0))
            }
        }
        events.append(UsageEvent(id: "scoped-name", source: .dsh, sessionID: "fixture",
            model: "route/sample", timestamp: Date(timeIntervalSince1970: 20),
            input: 1_000_000, output: 0, cacheRead: 0, cacheWrite: 0))
        try ledger.upsert(events)
        let old = [rate(1,10),rate(3,30)]
        let new = old + [rate(2,20)]
        let oldCatalog = PriceCatalog(official: [:], additional: ["route/sample": old], version: "old")
        let newCatalog = PriceCatalog(official: [:], additional: ["route/sample": new], version: "new")
        try ledger.db.transaction {
            let count = try ledger.applyCatalog(oldCatalog)
            #expect(count == 7)
        }
        try ledger.db.transaction {
            let count = try ledger.applyCatalog(newCatalog)
            #expect(count == 3)
        }
        let detail = try ledger.details()
        for row in detail {
            let fresh = PriceBook.codedValuation(row.event, catalog: newCatalog)
            #expect(row.estimate?.amount == fresh.estimate?.amount)
        }
        #expect(try ledger.totals().usd == 14)
        try ledger.db.transaction {
            let count = try ledger.applyCatalog(newCatalog)
            #expect(count == 0)
        }
    }

    @Test func aBundledRateRevisionAlsoUpdatesPreviouslyResolvedCustomSlots() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = try UsageLedger(url: dir.appending(path: "fixture.sqlite"))
        let date = Date(timeIntervalSince1970: 10)
        let url = URL(string: "https://example.test/official")!
        let row = PriceRow(models: ["test-model"], currency: "USD", source: url, since: date,
            input: 2, output: 1, read: 0, write: 0, rule: nil)
        try ledger.upsert(["test-model", "custom:test-model-2", "unrelated"].map { model in
            UsageEvent(id: model, source: .droid, sessionID: "s", model: model, timestamp: date,
                input: 1_000_000, output: 0, cacheRead: 0, cacheWrite: 0, reportedTotal: 1_000_000)
        })
        for official in [["test-model": [row]], [:]] {
            let updated = PriceCatalog(official: official, additional: [:], version: "bundled")
            try ledger.db.transaction {
                let count = try ledger.applyCatalog(updated)
                #expect(count == 2)
            }
            let facts = try ledger.details()
            for fact in facts {
                #expect(fact.estimate?.amount == PriceBook.codedValuation(fact.event, catalog: updated).estimate?.amount)
            }
        }
    }

    @Test func aBareTariffRevisionReachesDevinNamesThatCarryAnEffort() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = try UsageLedger(url: dir.appending(path: "fixture.sqlite"))
        let date = Date(timeIntervalSince1970: 10)
        let row = PriceRow(models: ["test-model"], currency: "USD", source: URL(string: "https://example.test/official")!,
            since: date, input: 2, output: 1, read: 0, write: 0, rule: nil)
        try ledger.upsert([(SourceKind.devinCLI, "devin"), (.openCode, "relay")].map { source, provider in
            UsageEvent(id: provider, source: source, sessionID: provider, model: "test-model-high", provider: provider,
                timestamp: date, input: 1_000_000, output: 0, cacheRead: 0, cacheWrite: 0)
        })
        for (official, expected) in [(["test-model": [row]], Decimal(2) as Decimal?), ([:], nil)] {
            let updated = PriceCatalog(official: official, additional: [:], version: "bundled")
            try ledger.db.transaction { _ = try ledger.applyCatalog(updated) }
            let facts = try ledger.details()
            #expect(facts.first { $0.event.source == .devinCLI }?.estimate?.amount == expected)
            #expect(facts.first { $0.event.source == .openCode }?.estimate == nil)
        }
    }

    @Test func aStandardTariffRevisionReachesFastVariantsWithoutTheirOwn() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = try UsageLedger(url: dir.appending(path: "fixture.sqlite"))
        let date = Date(timeIntervalSince1970: 10)
        let row = PriceRow(models: ["test-model"], currency: "USD", source: URL(string: "https://example.test/official")!,
            since: date, input: 2, output: 1, read: 0, write: 0, rule: nil)
        var droid = UsageEvent(id: "droid", source: .droid, sessionID: "droid", model: "custom:test-model-fast-0", timestamp: date,
            input: 1_000_000, output: 0, cacheRead: 0, cacheWrite: 0, reportedTotal: 1_000_000)
        droid.observationStart = date
        try ledger.upsert([droid, UsageEvent(id: "devin", source: .devinCLI, sessionID: "devin", model: "test-model-high-fast",
            provider: "devin", timestamp: date, input: 1_000_000, output: 0, cacheRead: 0, cacheWrite: 0)])
        for (official, expected) in [(["test-model": [row]], Decimal(4) as Decimal?), ([:], nil)] {
            let updated = PriceCatalog(official: official, additional: [:], version: "bundled")
            try ledger.db.transaction { _ = try ledger.applyCatalog(updated) }
            let facts = try ledger.details()
            #expect(facts.count == 2 && facts.allSatisfy { $0.estimate?.amount == expected })
        }
    }

    @Test func priceVersionMigrationRetriesAfterFailure() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "fixture.sqlite")
        do {
            let old = try UsageLedger(url: url)
            try old.upsert([UsageEvent(id: "sample", source: .codex, sessionID: "s", model: "missing", input: 1, output: 1)])
            try old.db.execute("""
                ALTER TABLE event_facts DROP COLUMN price_ref;
                ALTER TABLE event_facts DROP COLUMN price_exact;
                ALTER TABLE event_facts ADD COLUMN price_detail TEXT;
                UPDATE event_facts SET price_reason='旧版未收录的原因',price_detail='invalid',channel='渠道未知';
                PRAGMA user_version=11;
                """)
        }
        #expect(throws: (any Error).self) { try UsageLedger(url: url) }
        let storage = try SQLiteConnection(url, flags: 2)
        let version = try storage.prepare("PRAGMA user_version")
        #expect(try version.next() && version.integer(0) == 11)
        _ = try version.next()
        try storage.execute("UPDATE event_facts SET price_detail=NULL")
        for _ in 0..<2 {
            let reopened = try UsageLedger(url: url)
            #expect(try reopened.totals().tokens == 2)
            #expect(try reopened.details().first?.unpricedReason == "缺该模型与渠道的适用价目")
        }
    }
}
