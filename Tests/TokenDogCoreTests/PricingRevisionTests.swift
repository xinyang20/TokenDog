import Foundation
import Testing
import XCTest

@testable import TokenDogCore

@Suite("价目版本、人工覆盖与时段计价")
struct PricingRevisionTests {
  private func instant(_ text: String) throws -> Date {
    try Date.ISO8601FormatStyle().parse(text)
  }

  private func rate(_ id: String, at date: Date, price: Int, rule: String? = nil) -> PriceRow {
    PriceRow(
      models: [id], currency: "USD", source: URL(string: "https://example.org/public-prices")!,
      since: date, input: Decimal(price), output: Decimal(price), read: 0, write: nil, rule: rule)
  }

  private func event(_ id: String, at date: Date, provider: String = "test-provider") -> UsageEvent
  {
    UsageEvent(
      id: "request", source: .openCode, sessionID: "session", model: id, provider: provider,
      timestamp: date, input: 1_000_000, output: 0, cacheRead: 0)
  }

  @Test func aliasesResolveAndHistoricPricesRespectExactBoundaries() throws {
    let first = try instant("2026-04-01T00:00:00Z")
    let next = try instant("2026-06-01T00:00:00Z")
    let model = " OPENAI/Revision-Model-2026-10-15 "
    let rows = [
      rate("revision-model", at: next, price: 7), rate("revision-model", at: first, price: 3),
    ]
    #expect(PriceBook.canonicalModel(model) == "revision-model")
    #expect(PriceBook.canonicalModel("vendor/model-fast") == "vendor/model-fast")
    #expect(PriceBook.canonicalModel("glm-4.7") == "glm-4.7")

    for (when, expected, carried) in [
      (first.addingTimeInterval(-1), 3, true), (first, 3, false),
      (next.addingTimeInterval(-1), 3, false), (next, 7, false),
    ] {
      let result = try #require(PriceBook.estimate(event(model, at: when), using: rows))
      #expect(result.amount == Decimal(expected))
      #expect(result.effectiveFrom == (expected == 3 ? first : next))
      #expect(result.isCarriedForward == carried)
    }
    #expect(PriceBook.estimate(event("another-model", at: next), using: rows) == nil)
    #expect(PriceBook.estimate(event("openai/codex-auto-review-2026-10-15", at: next))?.tierCode == "free")
  }

  @Test func manualPriceSupersedesTheProviderFeedFromItsEffectiveDate() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "test-prices.json")
    let early = try instant("2025-08-01T00:00:00Z")
    let manualDate = try instant("2025-09-01T00:00:00Z")
    let laterFeed = try instant("2025-10-01T00:00:00Z")
    let known = rate("protected", at: early, price: 1)
    let book = PriceUpdates(official: [known], url: url)
    let alias = "openai/new-model-2025-10-01"
    let model = PriceBook.canonicalModel(alias)
    let upstream = "openai/new-model-2025-10-01"
    func estimate(_ store: PriceUpdates, _ when: Date) -> MoneyEstimate? {
      PriceBook.estimate(
        event(alias, at: when, provider: "openai"),
        using: store.candidates(model: model, provider: "openai"))
    }

    #expect(estimate(book, early) == nil)
    try book.apply(book.preview([rate(upstream, at: early, price: 2)]))
    try book.saveManual(
      model: alias, input: 9, output: 10, read: 0, write: nil, currency: "USD", since: manualDate)
    // Refreshing the public source at the very same date and again later
    // must not overwrite the separate manual history.
    try book.apply(
      book.preview([
        rate(upstream, at: manualDate, price: 4), rate(model, at: manualDate, price: 6),
        rate(upstream, at: laterFeed, price: 5),
      ]))
    #expect(estimate(book, early.addingTimeInterval(-1))?.isCarriedForward == true)
    #expect(estimate(book, manualDate.addingTimeInterval(-1))?.amount == 2)
    #expect(estimate(book, manualDate)?.amount == 9)
    #expect(estimate(book, laterFeed)?.sourceURL.scheme == "tokendog")

    let beforeChange = book.version
    try book.saveManual(
      model: model, input: 9, output: 10, read: 0, write: nil, currency: "CNY", since: manualDate)
    #expect(book.version != beforeChange)
    let reopened = PriceUpdates(official: [known], url: url)
    let result = try #require(estimate(reopened, laterFeed))
    #expect(result.currency == "CNY" && result.amount == 9 && !result.isCarriedForward)
    #expect(estimate(reopened, early)?.currency == "USD")
    try reopened.saveManual(model: "openai/protected-2025-10-01", input: 5, output: 8, read: 0, write: nil, currency: "USD", since: early)
    #expect(!reopened.candidates(model: "protected", provider: nil).isEmpty)
    #expect(throws: (any Error).self) {
      try reopened.saveManual(
        model: "openai/codex-auto-review", input: 5, output: 8, read: 0, write: nil,
        currency: "USD", since: early)
    }
  }

  @Test func deepSeekPeakAndOffPeakFollowTheRateAcrossCalendarYears() throws {
    let row = rate(
      "deepseek-fixture", at: try instant("2024-01-01T00:00:00Z"), price: 2, rule: "deepseek")
    // UTC weekday windows are half-open. The final two dates exercise a
    // weekend and a public holiday in the existing calendar, respectively.
    let checks = [
      ("2025-11-04T02:00:00Z", 4), ("2027-11-04T01:00:00Z", 4),
      ("2027-11-04T04:00:00Z", 2), ("2027-11-04T06:00:00Z", 4),
      ("2027-11-04T10:00:00Z", 2), ("2027-11-06T02:00:00Z", 2),
      ("2025-10-01T02:00:00Z", 2),
    ]
    for (text, expected) in checks {
      let value = try #require(
        PriceBook.estimate(event("deepseek-fixture", at: try instant(text)), using: [row]))
      #expect(value.inputPerMillion == Decimal(expected))
      #expect(value.amount == Decimal(expected))
      #expect(!value.isCarriedForward)
    }
  }

  @Test func factoryQuotesRecognizeKnownCustomSlotsWithoutChangingMeteringOrIdentity() throws {
    let date = try instant("2026-11-13T00:00:00Z")
    let custom = "custom:gpt-6-astra-0"
    for (source, model, input, output) in [(SourceKind.droid, custom, 10, 50), (.droid, "claude-opus-5-5", 4, 20),
                                          (.cursor, "claude-opus-4-7-max", 5, 25)] {
      let quote = try #require(PriceBook.rates(model: model, asOf: date, provider: source == .cursor ? "cursor" : nil, source: source))
      #expect(quote.inputPerMillion == Decimal(input) && quote.outputPerMillion == Decimal(output))
    }
    #expect(PriceBook.rates(model: custom, source: .cursor) == nil)
    #expect(PriceBook.rates(model: "custom:my-chat-0", source: .droid) == nil)
    #expect(PriceBook.canonicalModel(custom) == custom)
    func observed(_ total: Int?) -> UsageEvent {
      UsageEvent(id: "", source: .droid, sessionID: "", model: custom, timestamp: date, input: 100, output: 10,
                 cacheRead: 0, cacheWrite: 0, reportedTotal: total)
    }
    #expect(PriceBook.estimate(observed(nil)) == nil)
    #expect(PriceBook.estimate(observed(110))?.amount == Decimal(1500) / 1_000_000)
  }

  @Test func packageTestsNeverUseTheUserPriceHistory() {
    let temporary = FileManager.default.temporaryDirectory.standardizedFileURL
      .resolvingSymlinksInPath()
    let history = PriceBook.historyURL.standardizedFileURL.resolvingSymlinksInPath()
    #expect(history.path.hasPrefix(temporary.path + "/"))
    #expect(history.deletingLastPathComponent().lastPathComponent.hasPrefix("TokenDogTestPrices-"))
  }

  @Test func claudeEstimatesRequireTheRecordedRouteAndEnoughCacheInformation() throws {
    let time = try instant("2026-11-05T12:00:00Z")
    func quote(_ source: SourceKind, _ provider: String, _ model: String,
               _ write: Int?, total: Int? = nil) -> MoneyEstimate? {
      PriceBook.estimate(UsageEvent(
        id: "synthetic", source: source, sessionID: "s", model: model, provider: provider,
        timestamp: time, input: 1_000_000, output: 0, cacheRead: 0, cacheWrite: write,
        reportedTotal: total))
    }
    let model = "claude-opus-5-5-medium"
    let cursor = try #require(quote(.cursor, "cursor", model, 1_000_000))
    #expect(cursor.amount == 9 && cursor.sourceURL.host == "cursor.com")
    #expect(PriceBook.rates(model: "cursor/" + model, asOf: time) == PriceBook.rates(model: model, asOf: time, provider: "cursor"))
    #expect(quote(.devinCLI, "cursor", "cursor/" + model, 1_000_000) == nil)
    #expect(quote(.cursor, "other", model, 1_000_000) == nil)
    let devin = try #require(quote(.devinCLI, "devin", model, 1_000_000))
    #expect(devin.amount == 9 && devin.cacheWriteDefault == .fiveMinutes)
    #expect(quote(.devinCLI, "devin", model, nil) == nil)
    #expect(quote(.devinCLI, "devin", model, nil, total: 1_000_001) == nil)
    #expect(quote(.devinCLI, "devin", model, nil, total: 1_000_000)?.amount == 4)
    #expect(quote(.devinCLI, "devin", model, 0)?.sourceURL.host == "platform.claude.com")
    #expect(PriceBook.rates(model: "claude-sonnet-5-5-high", asOf: try instant("2026-10-06T12:00:00Z"), provider: "devin")?.cacheReadPerMillion == Decimal(string: "0.2"))
    #expect(PriceBook.rates(model: "claude-sonnet-5-5-high", asOf: try instant("2026-10-07T12:00:00Z"), provider: "devin")?.cacheReadPerMillion == Decimal(string: "0.1"))
  }

  @Test func deepSeekGoUsesItsOwnTariffEvenInsideDSH() throws {
    let holiday = try instant("2026-10-01T02:00:00Z")
    func quote(_ model: String, _ provider: String) -> MoneyEstimate? {
      PriceBook.estimate(UsageEvent(
        id: "synthetic", source: .dsh, sessionID: "s", model: model, provider: provider,
        timestamp: holiday, input: 1_000_000, output: 0, cacheRead: 0))
    }
    let go = try #require(quote("deepseek-v4.1-flash", "OpenCode-Go"))
    #expect(go.amount == Decimal(string: "0.3") && go.sourceURL.host == "opencode.ai")
    let api = try #require(quote("DeepSeek-V4.1-Flash-1017", "deepseek"))
    #expect(api.currency == "CNY" && api.amount == 1 && api.sourceURL.host == "api-docs.deepseek.com")
    #expect(go.isCarriedForward && api.isCarriedForward)
    #expect(quote("deepseek-v4.1-flash-expires-on-0910", "deepseek")?.amount == api.amount)
    #expect(PriceBook.rates(model: "gpt-5.3-codex-spark", asOf: holiday) == nil)
  }

  @Test func cursorGrokGroupedObservationsAboveTheThresholdUseTheMarkedBaseTier() throws {
    let time = try instant("2026-11-05T12:00:00Z")
    func quote(_ model: String, input: Int, read: Int, output: Int) -> MoneyEstimate? {
      PriceBook.estimate(UsageEvent(id: "synthetic", source: .cursor, sessionID: "s",
        model: model, provider: "cursor", timestamp: time, input: input, output: output,
        cacheRead: read))
    }
    let fast = try #require(quote("grok-4.7-high-fast", input: 200_000, read: 56_000, output: 2_000))
    #expect(fast.amount == Decimal(string: "0.88") && !fast.usesBaseContext && fast.tierCode == "official")
    let grouped = try #require(quote("grok-4.7-high", input: 200_000, read: 56_001, output: 0))
    #expect(grouped.amount == Decimal(string: "0.4280005") && grouped.inputPerMillion == 2)
    #expect(grouped.usesBaseContext && grouped.tierCode == "official_base_context")
    #expect(StoredPriceTerms(grouped).baseContext == true && StoredPriceTerms(fast).baseContext == nil)
    #expect(quote("cursor-grok-4.6-high-fast", input: 1_000_000, read: 0, output: 0)?.amount == 4)
    #expect(quote("cursor-grok-4.6-medium", input: 1_000_000, read: 0, output: 0)?.amount == 2)
    let free = try #require(quote("grok-bot-default", input: 1_000, read: 0, output: 0))
    #expect(free.amount == 0 && free.tierCode == "free" && !free.isCarriedForward)
  }

  @Test func namedHarnessRatesRemainVisibleWhenTheRequestIsUnpriceable() throws {
    let date = try instant("2026-11-05T12:00:00Z")
    func event(_ model: String, _ source: SourceKind, _ provider: String, read: Int?, write: Int? = nil, total: Int? = nil) -> UsageEvent {
      UsageEvent(id: "e", source: source, sessionID: "s", model: model, provider: provider,
        timestamp: date, input: 800, output: 200, cacheRead: read, cacheWrite: write, reportedTotal: total)
    }
    let gemini = "gemini-2.5-flash"
    #expect(PriceBook.rates(model: gemini, asOf: date, provider: "cursor")?.inputPerMillion == Decimal(string: "0.30"))
    #expect(PriceBook.valuation(event(gemini, .cursor, "cursor", read: nil)).reason == "缺缓存读取计数")
    #expect(PriceBook.estimate(event(gemini, .cursor, "cursor", read: nil, total: 1000)) != nil)
    #expect(PriceBook.estimate(event(gemini, .cursor, "cursor", read: nil, total: 1100)) == nil)
    #expect(PriceBook.rates(model: "composer-2.5", asOf: date, provider: "cursor")?.outputPerMillion == Decimal(string: "2.5"))
    #expect(PriceBook.rates(model: "composer-2.5-fast", asOf: date, provider: "cursor")?.outputPerMillion == 15)
    #expect(PriceBook.rates(model: "gpt-5.4-medium", asOf: date, provider: "cursor")?.inputPerMillion == Decimal(string: "2.5"))
    #expect(PriceBook.rates(model: "gpt-6-astra-medium", asOf: date, provider: "devin")?.outputPerMillion == 50)
    #expect(PriceBook.rates(model: "gpt-6-sol-medium", asOf: date, provider: "devin")?.outputPerMillion == 10)
    let created = try #require(PriceBook.estimate(event("gpt-6-astra-medium", .devinCLI, "devin", read: 20, write: 100)))
    #expect(created.cacheWriteDefault == .thirtyMinutes && created.cacheWritePerMillion == Decimal(string: "12.5"))
    #expect(created.amount == Decimal(string: "0.01927"))
    #expect(PriceBook.valuation(event("gpt-6-sol-medium", .devinCLI, "devin", read: 20)).reason == "缺缓存写入计数")
    #expect(PriceBook.estimate(event("gpt-6-sol-medium", .devinCLI, "devin", read: 20, total: 1020)) != nil)
    #expect(PriceBook.rates(model: "gpt-6-astra-medium", asOf: date, provider: "unrelated") == nil)
    #expect(PriceBook.estimate(event("minimax-m3.1-flash-free", .openCode, "opencode-go", read: 80))?.amount == 0)
    #expect(PriceBook.estimate(event("minimax-m3.1-flash-free", .openCode, "other", read: 80)) == nil)
  }

  @Test func anUnknownCacheLifetimeUsesTheTariffDefaultForEverySource() throws {
    let date = try instant("2026-11-14T12:00:00Z")
    func event(_ source: SourceKind, _ provider: String, _ model: String, split: Int? = nil) -> UsageEvent {
      var event = UsageEvent(id: "e", source: source, sessionID: "s", model: model, provider: provider,
        timestamp: date, input: 0, output: 0, cacheRead: 0, cacheWrite: 100_000)
      event.cacheWrite1h = split
      return event
    }
    let harness = try #require(PriceBook.estimate(event(.dsh, "openai", "gpt-6.1-sol")))
    #expect(harness.amount == Decimal(string: "0.25") && harness.cacheWriteDefault == .thirtyMinutes)
    let relay = try #require(PriceBook.estimate(event(.openCode, "anthropic", "claude-fable-5-2")))
    #expect(relay.amount == 1 && relay.cacheWriteDefault == .fiveMinutes)
    let devin = try #require(PriceBook.estimate(event(.devinCLI, "devin", "claude-fable-5-2-xhigh")))
    #expect(devin.amount == 1 && devin.tierCode == "official_cache_5m")
    #expect(PriceBook.rates(model: "claude-fable-5-2-high", asOf: date, provider: "devin")?.outputPerMillion == 40)
    // A split recorded by Claude Code is the tariff itself. An hour-long write costs twice the input rate.
    let recorded = try #require(PriceBook.estimate(event(.claude, "anthropic", "claude-fable-5-2", split: 0)))
    #expect(recorded.amount == 1 && recorded.cacheWriteDefault == nil && recorded.tierCode == "official")
    #expect(PriceBook.estimate(event(.claude, "anthropic", "claude-fable-5-2", split: 100_000))?.amount == Decimal(string: "1.6"))
    // A tariff that lists neither a write rate nor a default lifetime has nothing to fall back on.
    #expect(PriceBook.valuation(event(.dsh, "deepseek", "deepseek-v4-pro")).reason == "缺适用的缓存写入单价或时长")
  }

  @Test func kimiCacheWritesUseTheFiveMinuteRateTheTariffPublishes() throws {
    let date = try instant("2026-12-04T13:21:10Z")
    func reading(_ model: String) -> UsageEvent {
      UsageEvent(id: "k", source: .droid, sessionID: "s", model: model, provider: "factory", timestamp: date,
        input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000, cacheWrite: 1_000_000, reportedTotal: 4_000_000)
    }
    let k3 = try #require(PriceBook.estimate(reading("kimi-k3")))
    #expect(k3.amount == Decimal(string: "21.3") && k3.cacheWritePerMillion == 3 && k3.tierCode == "official_cache_5m")
    let pro = try #require(PriceBook.estimate(reading("kimi-k3.1-pro")))
    #expect(pro.amount == Decimal(string: "14.2") && pro.cacheWritePerMillion == 2 && pro.tierCode == "official_cache_5m")
    let cursor = try #require(PriceBook.estimate(UsageEvent(id: "c", source: .cursor, sessionID: "s", model: "claude-opus-5-5",
      provider: "cursor", timestamp: date, input: 0, output: 0, cacheRead: 0, cacheWrite: 1_000_000)))
    #expect(cursor.amount == 5 && cursor.cacheWriteDefault == nil && cursor.tierCode == "official")
  }

  @Test func claudeStatsCacheRecordsAndUndatedWindowsArePriced() throws {
    let day = try instant("2026-03-20T12:00:00Z")
    let daily = try #require(PriceBook.estimate(UsageEvent(id: "stats:2026-03-20:claude-opus-4-6", source: .claude,
      sessionID: ClaudeStatsCache.sessionID, model: "claude-opus-4-6", provider: "anthropic", timestamp: day,
      input: 1_000_000, output: 0)))
    #expect(daily.amount == 5 && daily.isCarriedForward)
    let cache = try #require(PriceBook.estimate(UsageEvent(id: "stats:cache:claude-opus-4-6", source: .claude,
      sessionID: ClaudeStatsCache.sessionID, model: "claude-opus-4-6", provider: "anthropic",
      input: 0, output: 0, cacheRead: 1_000_000, cacheWrite: 1_000_000)))
    #expect(cache.amount == Decimal(string: "6.75") && cache.isCarriedForward && cache.cacheWriteDefault == .fiveMinutes)
    var window = UsageEvent(id: "w/snapshot/1", source: .droid, sessionID: "w", model: "claude-opus-5-5", provider: "anthropic",
      input: 1_000_000, output: 0, cacheRead: 0, cacheWrite: 0, reportedTotal: 1_000_000)
    window.observationEnd = try instant("2026-11-20T12:00:00Z")
    let droid = try #require(PriceBook.estimate(window))
    #expect(droid.amount == 4 && !droid.isCarriedForward)
  }

  @Test func devinNamesThatCarryAReasoningEffortUseTheBareModelTariff() throws {
    let date = try instant("2026-11-14T12:00:00Z")
    #expect(PriceBook.withoutEffort("claude-fable-5-2-xhigh") == "claude-fable-5-2")
    #expect(PriceBook.withoutEffort("swe-1-6-slow") == nil && PriceBook.withoutEffort("-high") == nil)
    #expect(PriceBook.withoutEffort("gemini-4-hydrogen-tiered-high") == "gemini-4-hydrogen")
    for effort in ["minimal", "low", "medium", "high", "xhigh", "max"] {
      let quote = try #require(PriceBook.rates(model: "claude-opus-5-5-" + effort, asOf: date, provider: "devin"))
      #expect(quote.inputPerMillion == 4 && quote.outputPerMillion == 20)
    }
    // The suffix is Devin's naming. Other routes match the name they recorded.
    #expect(PriceBook.rates(model: "claude-opus-5-5-low", asOf: date, provider: "anthropic") == nil)
    #expect(PriceBook.rates(model: "claude-opus-5-5-low", asOf: date, provider: "cursor") == nil)
    // Antigravity names routing variants and efforts after the vendor model.
    for (model, input, output) in [("claude-opus-5-5-low", 4, 20), ("claude-sonnet-5-5-medium", 2, 10), ("gemini-4-hydrogen-tiered-high", 1.5, 7.5)] as [(String, Decimal, Decimal)] {
      let quote = try #require(PriceBook.rates(model: model, asOf: date, provider: "google-ai-pro", source: .antigravity))
      #expect(quote.inputPerMillion == input && quote.outputPerMillion == output && quote.tierCode == "official")
    }
    // Antigravity records no cache creation, so a Claude tariff prices none and says so.
    let claude = try #require(PriceBook.estimate(UsageEvent(id: "e", source: .antigravity, sessionID: "s", model: "claude-opus-5-5-low",
      provider: "google-ai-pro", timestamp: date, input: 1_000_000, output: 100_000, cacheRead: 1_000_000)))
    #expect(claude.amount == Decimal(string: "6.2") && claude.tierCode == "official_unrecorded_write")
    let gemini = try #require(PriceBook.estimate(UsageEvent(id: "e", source: .antigravity, sessionID: "s", model: "gemini-4-hydrogen-tiered-high",
      provider: "google-ai-pro", timestamp: date, input: 1_000_000, output: 0, cacheRead: 0)))
    #expect(gemini.amount == Decimal(string: "1.5") && gemini.tierCode == "official")
    #expect(PriceBook.valuation(UsageEvent(id: "e", source: .claude, sessionID: "s", model: "claude-opus-5-5", provider: "anthropic",
      timestamp: date, input: 1, output: 1, cacheRead: 0)).reason == "缺缓存写入计数")
    // The project owner prices these models, and Factory records without a model, as free.
    for (source, model, provider) in [(SourceKind.dsh, "qwen/qwen3.8-27b", "local-lm-studio"), (.dsh, "mimo-v2.6-pro-ultraspeed", "xiaomi"), (.droid, nil, "anthropic")] {
      let free = try #require(PriceBook.estimate(UsageEvent(id: "e", source: source, sessionID: "s", model: model, provider: provider,
        timestamp: date, input: 1_000, output: 10)))
      #expect(free.amount == 0 && free.tierCode == "free" && !free.isCarriedForward)
    }
    #expect(PriceBook.valuation(UsageEvent(id: "e", source: .codex, sessionID: "s", model: nil, timestamp: date, input: 1, output: 1)).reason == "缺模型")
    func event(_ model: String) -> UsageEvent {
      UsageEvent(id: "e", source: .devinCLI, sessionID: "s", model: model, provider: "devin",
        timestamp: date, input: 1_000_000, output: 0, cacheRead: 0, cacheWrite: 0)
    }
    // A bare name without a tariff leaves the record as it was.
    #expect(PriceBook.valuation(event("swe-9-max")).reason == "缺该模型与渠道的适用价目")
    func price(_ model: String, _ input: Int) -> PriceRow {
      PriceRow(models: [model], currency: "USD", source: URL(string: "tokendog://prices/manual")!,
        since: date, input: Decimal(input), output: 0, read: 0, write: 0, rule: nil)
    }
    func amount(_ rows: [String: [PriceRow]]) -> Decimal? {
      let catalog = PriceCatalog(official: [:], additional: rows, version: "fixture")
      return PriceBook.codedValuation(event("lab-model-high"), catalog: catalog).estimate?.amount
    }
    #expect(amount(["lab-model": [price("lab-model", 3)]]) == 3)
    // A price entered for the full name is more specific than the bare model's.
    #expect(amount(["lab-model": [price("lab-model", 3)], "lab-model-high": [price("lab-model-high", 7)]]) == 7)
  }

  @Test func modelRatesUseEachObservedProviderWithinTheSelectedRange() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let date = try instant("2026-11-05T12:00:00Z")
    let ledger = try UsageLedger(url: dir.appending(path: "scope.sqlite"))
    let model = "claude-sonnet-5-5-high"
    let csv = dir.appending(path: "usage.csv")
    try "Date,Model,Input (w/o Cache Write),Output Tokens,Cache Read,Input (w/ Cache Write),Total Tokens\n2026-11-05T12:00:00Z,\(model),100,100,0,20,220\n"
      .write(to: csv, atomically: true, encoding: .utf8)
    try ledger.upsert(CursorReader.read(csv), fileKey: "cursor:" + csv.path, stamp: "1")
    try ledger.upsert([
      UsageEvent(id: "b", source: .devinCLI, sessionID: "s", model: model, provider: "devin", timestamp: date,
        input: 100, output: 100, cacheRead: 0, cacheWrite: 20),
      UsageEvent(id: "c", source: .openCode, sessionID: "s", model: model, provider: "archived", timestamp: date.addingTimeInterval(-5000))
    ])
    var filter = LedgerFilter()
    filter.interval = DateInterval(start: date.addingTimeInterval(-60), end: date.addingTimeInterval(60))
    let lanes = try #require(ledger.modelRateRoutes(filter)[model])
    #expect(lanes.map(\.provider) == ["cursor", "devin"])
    let quotes = lanes.compactMap { PriceBook.rates(model: model, asOf: $0.lastActive!, provider: $0.provider, source: $0.source) }
    #expect(quotes.count == 2 && quotes.allSatisfy { $0.inputPerMillion == 2 })
    #expect(quotes.allSatisfy { $0.cacheWritePerMillion == Decimal(string: "2.5") })
    #expect(try ledger.totals(filter).pricedEvents == 2)
    let totals = try #require(ledger.groups(.model, filter: filter).first?.totals)
    #expect(CacheWriteDefault.notes(in: totals.money) == [CacheWriteDefault.fiveMinutes.label])
  }
}

final class PackagePriceStoreIsolation: XCTestCase {
  func testXCTestUsesOnlyTheTemporaryPriceHistory() {
    let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().standardizedFileURL
    let history = PriceBook.historyURL.resolvingSymlinksInPath().standardizedFileURL
    XCTAssertTrue(history.path.hasPrefix(root.path + "/"))
    XCTAssertTrue(history.deletingLastPathComponent().lastPathComponent.hasPrefix("TokenDogTestPrices-"))
  }
}
