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
        #expect(try updates.preview(rows, uncoveredOnly: true).changes.map(\.id) == ["p/model"])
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
}
