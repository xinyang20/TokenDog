import Foundation
import Testing
@testable import TokenDogCore

@Suite("公开价目预览与确认")
struct PriceUpdateTests {
    @Test func parseThreeCatalogsWithNativeUnits() throws {
        let since = Date(timeIntervalSince1970: 1234567)
        let rows: [(PriceFeed, String)] = [
            (.liteLLM, #"{"provider/model":{"mode":"chat","input_cost_per_token":0.000001,"output_cost_per_token":0.000002,"cache_read_input_token_cost":0.0000001}}"#),
            (.modelsDev, #"{"provider":{"models":{"model":{"cost":{"input":1,"output":2,"cache_read":0.1}}}}}"#),
            (.openRouter, #"{"data":[{"id":"provider/model","pricing":{"prompt":"0.000001","completion":"0.000002","input_cache_read":"0.0000001"}}]}"#)
        ]
        for (source, json) in rows {
            let result = try PublicPrices.parse(Data(json.utf8), source: source, effectiveFrom: since)
            #expect(result.count == 1)
            #expect(result[0].models == ["provider/model"])
            #expect(result[0].input == 1 && result[0].output == 2 && result[0].read == Decimal(string:"0.1"))
            #expect(result[0].since == since && result[0].source == source.url)
        }
    }

    @Test func publicContextTiersPersistAndRepriceAtThePublishedThreshold() throws {
        let samples: [(PriceFeed, String)] = [
            (.modelsDev, """
                {"openai":{"models":{"sample":{"cost":{"input":8,"output":40,"cache_read":0.4,"cache_write":10,
                "tiers":[{"tier":{"type":"context","size":272000},"input":16,"output":60,"cache_read":0.8,"cache_write":20}],
                "context_over_200k":{"input":16,"output":60}}}}}}
                """),
            (.openRouter, """
                {"data":[{"id":"openai/sample","pricing":{"prompt":"0.000008","completion":"0.000040","input_cache_read":"0.0000004","input_cache_write":"0.000010",
                "overrides":[{"min_prompt_tokens":272000,"prompt":"0.000016","completion":"0.000060","input_cache_read":"0.0000008","input_cache_write":"0.000020"}]}}]}
                """)
        ]
        let date = Date()
        for (feed, json) in samples {
            let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: dir) }
            let url = dir.appending(path: "prices.json")
            let store = PriceUpdates(official: [], url: url)
            let rows = try PublicPrices.parse(Data(json.utf8), source: feed, effectiveFrom: date)
            let preview = try store.preview(rows)
            #expect(preview.changes.count == 1)
            try store.apply(preview)
            let reopened = PriceUpdates(official: [], url: url)
            #expect(try reopened.preview(rows).changes.isEmpty)
            let catalog = reopened.snapshot()
            func quote(_ prompt: Int, source: SourceKind = .codex) -> (estimate: MoneyEstimate?, reason: String) {
                let event = UsageEvent(id: "q", source: source, sessionID: "s", model: "sample", provider: "openai",
                                       timestamp: date, input: prompt - 3, output: 10, cacheRead: 2, cacheWrite: 1)
                return PriceBook.codedValuation(event, catalog: catalog)
            }
            for prompt in [200_001, 271_999, 272_000, 272_001] {
                let estimate = try #require(quote(prompt).estimate)
                let long = prompt > 272_000
                #expect(estimate.inputPerMillion == (long ? 16 : 8))
                #expect(estimate.outputPerMillion == (long ? 60 : 40))
                #expect(estimate.cacheReadPerMillion == (long ? 0.8 : 0.4))
                #expect(estimate.cacheWritePerMillion == (long ? 20 : 10))
                #expect(estimate.sourceURL == feed.url)
            }
            #expect(quote(272_000, source: .cursor).estimate != nil)
            #expect(quote(272_001, source: .cursor).reason == "missing_context_tier")
            let updated = json.replacingOccurrences(of: "272000", with: "300000")
            let revision = try PublicPrices.parse(Data(updated.utf8), source: feed, effectiveFrom: date.addingTimeInterval(1))
            let change = try #require(reopened.preview(revision).changes.first)
            #expect(change.summary.contains(300_000.formatted()))
        }
    }

    @Test func openRouterOverridesInheritByFieldInFeedOrder() throws {
        let json = """
            {"data":[{"id":"test/model","pricing":{"prompt":"0.000001","completion":"0.000002","input_cache_read":"0.000001",
            "overrides":[{"min_prompt_tokens":200,"completion":"0.000005","prompt":"0.000004"},
                         {"min_prompt_tokens":100,"prompt":"0.000003","input_cache_read":"0"}]}}]}
            """
        let row = try #require(PublicPrices.parse(Data(json.utf8), source: .openRouter, effectiveFrom: .now).first)
        let middle = row.rates(forPrompt: 200), high = row.rates(forPrompt: 201)
        #expect(middle.input == 3 && middle.output == 2 && middle.read == 0)
        #expect(high.input == 3 && high.output == 5 && high.read == 0)
    }

    @Test func unsupportedConditionsAndMalformedTiersNeverBecomeFlatPrices() throws {
        for entry in [
            #"{"min_prompt_tokens":100,"utc_start":400,"prompt":"1"}"#,
            #"{"min_prompt_tokens":true,"prompt":"1"}"#,
            #"{"min_prompt_tokens":100.5,"prompt":"1"}"#,
            #"{"min_prompt_tokens":100,"prompt":"bad"}"#
        ] {
            let json = #"{"data":[{"id":"invalid","pricing":{"prompt":"1","completion":"2","overrides":[\#(entry)]}}]}"#
            #expect(throws: (any Error).self) { try PublicPrices.parse(Data(json.utf8), source: .openRouter, effectiveFrom: .now) }
        }
        let legacy = #"{"p":{"models":{"m":{"cost":{"input":1,"output":2,"context_over_200k":{"input":3,"output":4}}}}}}"#
        let row = try #require(PublicPrices.parse(Data(legacy.utf8), source: .modelsDev, effectiveFrom: .now).first)
        #expect(row.rates(forPrompt: 200_000).input == 1)
        #expect(row.rates(forPrompt: 200_001).input == 3)
        let invalid = legacy.replacingOccurrences(of: #""context_over_200k""#, with: #""tiers":[{"tier":{"type":"time","size":1}}],"context_over_200k""#)
        #expect(throws: (any Error).self) { try PublicPrices.parse(Data(invalid.utf8), source: .modelsDev, effectiveFrom: .now) }
    }

    @Test func nonMutatingPreviewProtectedAliasesAndAtomicHistory() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "prices.json")
        let stamp = Date(timeIntervalSince1970: 2_000)
        let origin = URL(string: "https://example.org/prices")!
        let official = PriceRow(models:["known"], currency:"USD", source:origin, since:stamp, input:1, output:1, read:nil, write:nil, rule:nil)
        let updates = PriceUpdates(official:[official], url:url)
        let json = #"{"data":[{"id":"p/known","pricing":{"prompt":"0.5","completion":"0.5"}},{"id":"p/model","pricing":{"prompt":"0.000001","completion":"0.000002"}}]}"#
        let rows = try PublicPrices.parse(Data(json.utf8), source:.openRouter, effectiveFrom:stamp)
        let preview = try updates.preview(rows)
        #expect(preview.changes.map(\.id) == ["p/known", "p/model"] && preview.protectedCount == 1)
        #expect(updates.candidates(model:"model", provider:"p").isEmpty)
        #expect(!FileManager.default.fileExists(atPath:url.path))
        try updates.apply(preview)
        let reopened = PriceUpdates(official:[official], url:url)
        let candidates = reopened.candidates(model:"model", provider:"p")
        let event = UsageEvent(id:"a", source:.codex, sessionID:"s", model:"model", provider:"p", timestamp:stamp,
                               input:1_000_000, output:0, cacheRead:0)
        #expect(PriceBook.estimate(event, using:candidates)?.amount == 1)
        let earlier = UsageEvent(id:"b", source:.codex, sessionID:"s", model:"model", provider:"p",
                                 timestamp:stamp.addingTimeInterval(-1), input:1, output:1, cacheRead:0)
        #expect(PriceBook.estimate(earlier, using:candidates)?.isCarriedForward == true)
        #expect(try reopened.preview(rows).changes.isEmpty)
    }

    @Test func onlyRecordedModelsAreMatchedAndStoredUnderTheirLookupNames() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stamp = Date(timeIntervalSince1970: 2_000_000)
        let json = """
            {"data":[{"id":"acme/acme-coder-2.1","pricing":{"prompt":"0.000001","completion":"0.000002"}},
            {"id":"acme/acme-coder-2.1:free","pricing":{"prompt":"0","completion":"0"}},
            {"id":"acme/unused-model","pricing":{"prompt":"0.000005","completion":"0.000005"}},
            {"id":"other/dup-model","pricing":{"prompt":"0.000001","completion":"0.000001"}},
            {"id":"third/dup-model","pricing":{"prompt":"0.000002","completion":"0.000002"}},
            {"id":"anthropic/claude-test-9.1","pricing":{"prompt":"0.000003","completion":"0.000015"}},
            {"id":"reseller/claude-test-9.1","pricing":{"prompt":"0.000009","completion":"0.000009"}}]}
            """
        let rows = try PublicPrices.parse(Data(json.utf8), source: .openRouter, effectiveFrom: stamp)
        let updates = PriceUpdates(official: [], url: folder.appending(path: "prices.json"))
        let models: Set<String> = ["acme-coder-2-1-20260101", "devin/acme-coder-2.1-high", "acme-coder-2.1-fast",
                                   "custom:acme-coder-2.1-3", "claude-test-9-1", "dup-model", "missing-model"]
        let preview = try updates.preview(rows, models: models)
        #expect(preview.changes.map(\.id) == ["acme-coder-2-1-20260101", "acme-coder-2.1", "claude-test-9-1", "custom:acme-coder-2.1-3"])
        #expect(preview.unmatched == ["dup-model", "missing-model"])
        #expect(preview.changes.first { $0.id == "claude-test-9-1" }?.row.input == 3)
        #expect(preview.changes.allSatisfy { $0.row.source == PriceFeed.openRouter.url && $0.row.input != 0 })
        try updates.apply(preview)
        let event = UsageEvent(id: "a", source: .codex, sessionID: "s", model: "acme-coder-2-1-20260101", timestamp: stamp,
                               input: 1_000_000, output: 1_000_000, cacheRead: 0)
        let estimate = try #require(PriceBook.codedValuation(event, catalog: updates.snapshot()).estimate)
        #expect(estimate.amount == 3 && estimate.tierCode == "public_openrouter")
        #expect(try updates.preview(rows, models: models).changes.isEmpty)
    }

    @Test func publicPriceTargetsListOnlyRecordedModelsAPublicRateCanValue() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stamp = Date(timeIntervalSince1970: 1_800_000_000)
        let ledger = try UsageLedger(url: folder.appending(path: "ledger.sqlite"))
        try ledger.upsert(["gpt-5.4", "fixture-unpriced", "fixture-feed", "fixture-manual"].map {
            UsageEvent(id: $0, source: .codex, sessionID: "s", model: $0, timestamp: stamp, input: 10, output: 10, cacheRead: 0)
        })
        func row(_ model: String, _ source: URL) -> PriceRow {
            PriceRow(models: [model], currency: "USD", source: source, since: stamp, input: 1, output: 1, read: 0, write: nil, rule: nil)
        }
        let current = PriceBook.updates.snapshot()
        try ledger.applyCatalog(PriceCatalog(official: current.official, additional: [
            "fixture-feed": [row("fixture-feed", PriceFeed.openRouter.url)],
            "fixture-manual": [row("fixture-manual", URL(string: "tokendog://prices/manual")!)]
        ], version: "fixture"))
        let targets = try ledger.publicPriceTargets()
        #expect(targets.unpriced == ["fixture-unpriced"] && targets.publicPriced == ["fixture-feed"])
    }
}
