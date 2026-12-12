import Foundation
import Testing
@testable import TokenDogCore

struct RevisionFourTests {
    @Test func fxTransportRejectsRedirectsAndOversizedResponses() throws {
        let config = ExchangeRates.networkConfiguration()
        #expect(!config.httpShouldSetCookies && config.httpCookieStorage == nil && config.urlCredentialStorage == nil)
        let url = URL(string: "https://api.frankfurter.dev/v2/providers/ecb/rates")!
        func response(_ code: Int, _ length: Int) -> HTTPURLResponse {
            HTTPURLResponse(url: url, statusCode: code, httpVersion: "HTTP/1.1", headerFields: ["Content-Length": String(length)])!
        }
        try ExchangeRates.validate(response(200, 12), url: url)
        #expect(throws: URLError.self) { try ExchangeRates.validate(response(302, 12), url: url) }
        #expect(throws: URLError.self) { try ExchangeRates.validate(response(200, ExchangeRates.byteLimit + 1), url: url) }
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        PriceNetworkPolicy().urlSession(session, task: session.dataTask(with: url), willPerformHTTPRedirection: response(302, 0),
                                        newRequest: URLRequest(url: url)) { request in
            #expect(request == nil)
        }
    }

    @Test func currenciesFollowChannelsAndFallbackRetainsMeasurementRequirements() throws {
        func event(_ source: SourceKind, _ provider: String?, read: Int? = 0, write: Int? = 1) -> UsageEvent {
            UsageEvent(id: "test", source: source, sessionID: "s", model: "fixture", provider: provider,
                       timestamp: .now, input: 1_000_000, output: 0, cacheRead: read, cacheWrite: write)
        }
        #expect(event(.dsh,"deepseek").displayCurrency == "CNY")
        #expect(event(.dsh,"opencode-go").displayCurrency == "USD")
        #expect(event(.dsh,nil).displayCurrency == nil)
        #expect(event(.zcode,nil).displayCurrency == "CNY")
        #expect(event(.cursor,nil).displayCurrency == "USD")
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        func price(_ url: URL, input: Decimal, write: Decimal?) -> PriceRow {
            PriceRow(models:["fixture"],currency:"USD",source:url,since:start,input:input,output:1,read:0,write:write,rule:nil)
        }
        let official = price(URL(string:"https://example.org/official")!,input:9,write:nil)
        let book = PriceUpdates(official:[official], url:dir.appending(path:"catalog"))
        let fixture = event(.codex,"openai")
        let noRate = PriceBook.valuation(fixture, catalog: book)
        #expect(noRate.reason == "缺适用的缓存写入单价或时长")
        try book.apply(book.preview([price(PriceFeed.liteLLM.url,input:2,write:0)]))
        let feed = PriceBook.valuation(fixture, catalog: book).estimate
        #expect(feed?.tier == "公开价目 · LiteLLM" && feed?.amount == 2)
        try book.saveManual(model:"fixture",input:3,output:4,read:1,write:0,currency:"USD",since:start)
        let manual = PriceBook.valuation(fixture, catalog: book).estimate
        #expect(manual?.tier == "自定义" && manual?.amount == 3)
        let noWrite = PriceBook.valuation(event(.codex,"openai",write:0), catalog: book).estimate
        #expect(noWrite?.tier == "官方价目" && noWrite?.amount == 9)
        #expect(PriceBook.valuation(event(.codex,"openai",read:nil),catalog:book).reason == "缺缓存读取计数")
        try book.apply(book.preview([price(PriceFeed.modelsDev.url,input:1,write:0)]))
        #expect(PriceBook.valuation(fixture, catalog: book).estimate?.tier == "自定义")
    }

    @Test func monthlyRatesAreImmutableAndConversionUsesEachEventMonth() async throws {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT:0)!
        func date(_ text: String) -> Date { ISO8601DateFormatter().date(from:text + "T00:00:00Z")! }
        let url = URL(string:"https://api.frankfurter.dev/v2/providers/ecb/rates")!
        let quotes = [("2026-09-01",1.0),("2026-09-03",5),("2026-09-30",6),("2026-10-02",7),("2026-10-30",9),("2026-11-01",100)].map {
            ExchangeRates.Quote(date:$0.0,base:"USD",quote:"CNY",rate:$0.1)
        }
        let months = [date("2026-10-01"),date("2026-11-01")]
        let rates = try ExchangeRates.averages(quotes,months:months,calendar:calendar,url:url,now:date("2026-11-13"))
        #expect(rates.map(\.days) == [3,2] && rates.map(\.rate) == [4,8])
        #expect(rates.map(\.backfilled) == [true,false])
        let native = months.map { MoneyBucket(month:ExchangeRates.month($0,calendar:calendar),source:.dsh,channel:"DeepSeek API",tier:"官方价目",usd:nil,cny:8) }
        #expect(DisplayMoney(native, mode:.automatic,rates:rates).cny == 16)
        #expect(DisplayMoney(native, mode:.automatic,rates:rates,total:true).usd == 3)
        #expect(DisplayMoney(native, mode:.cny,rates:rates).cny == 16)
        #expect(DisplayMoney(native, mode:.usd,rates:[rates[0]]).usd == 4)
        #expect(DisplayMoney(native, mode:.usd,rates:[]).cny == 16)
        let folder = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let path = folder.appending(path:"ledger")
        let ledger = try UsageLedger(url:path)
        try ledger.saveRates(rates)
        try ledger.saveRates([MonthlyRate(month:"2026-10",rate:100,days:1,first:"",last:"",source:url,fetched:.now,backfilled:true)])
        let stored = try await TokenDogService(databaseURL:path).monthlyRates()
        #expect(stored.map(\.rate) == [8,4])
    }

    @Test func batchedWindowsSplitAtResetAndMatchSourceModelTotals() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path:UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:folder) }
        let ledger = try UsageLedger(url:folder.appending(path:"test"))
        let first = Date(timeIntervalSince1970:1_780_000_000)
        let intervals = [DateInterval(start:first,duration:3600),DateInterval(start:first.addingTimeInterval(3600),duration:3600)]
        try ledger.upsert([0,1].map { i in UsageEvent(id:"s|response|" + String(i), source:.codex,sessionID:"s",model:"gpt-5.3-codex",provider:"openai",
            timestamp:intervals[i].start.addingTimeInterval(i == 0 ? 1 : 0),input:i+2,output:5,cacheRead:2,cacheWrite:0,reasoning:1) })
        let batch = try ledger.subscriptionUsage(plan:.chatGPT,pool:.plan,intervals:intervals)
        #expect(batch.map { $0.primary.tokens } == [9,10])
        #expect(batch.map { $0.primary.requests } == [1,1])
        #expect(batch.map(\.incompleteHistory) == [true,false])
        #expect(batch.allSatisfy { $0.primary.reasoning == 1 && $0.primary.cacheRead == 2 && $0.primary.output == 5 && $0.models.count == 1 })
        let matrix = try ledger.sourceModels(.init())
        let totals = try ledger.totals()
        #expect(matrix.count == 1 && matrix.first?.totals == totals)
        #expect(matrix.first?.totals.money.map(\.pricedTokens).reduce(0,+) == 19)
    }
}
