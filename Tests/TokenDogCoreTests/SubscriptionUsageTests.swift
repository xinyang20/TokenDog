import Foundation
import Testing

@testable import TokenDogCore

@Suite("按订阅实际窗口读取本地用量")
struct SubscriptionUsageTests {
  private let start = Date(timeIntervalSince1970: 1_793_836_800.25)
  private var window: DateInterval { DateInterval(start: start, duration: 2400) }

  private func fixture(_ test: (UsageLedger, URL) throws -> Void) throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    try test(UsageLedger(url: dir.appending(path: "test.sqlite")), dir)
  }

  private func row(
    _ source: SourceKind, _ provider: String?, _ id: String, _ tokens: Int?,
    offset: Double? = 0, model: String? = "gpt-6.1-sol", session: String = "s"
  ) -> UsageEvent {
    UsageEvent(
      id: id, source: source, sessionID: session, model: model, provider: provider,
      timestamp: offset.map { start.addingTimeInterval($0) },
      input: tokens, output: tokens.map { _ in 0 }, cacheRead: 0)
  }

  @Test func windowUsesProviderAndExclusiveEndAndSeparatesUnmeteredRows() throws {
    try fixture { ledger, _ in
      try ledger.upsert([
        row(.openCode, "opencode-go", "before", 100, offset: -0.01),
        row(.openCode, "OPENCODE-GO", "begins", 80),
        row(.openCode, "opencode-go", "ends-soon", 20, offset: 2399.99, model: "no-public-price"),
        row(.openCode, "opencode-go", "end", 999, offset: 2400),
        row(.openCode, "opencode-go", "missing-token", nil),
        row(.openCode, "opencode-go", "missing-time", 400, offset: nil),
        row(.openCode, nil, "missing-route", 5),
        row(.openCode, "deepseek", "ds-open", 11),
        row(.dsh, "deepseek", "s|step|0|0|0", 9),
        row(.dsh, "other", "ds-other", 600),
        row(.dsh, "opencode-go", "s|step|1|0|0", 300),
      ])
      let go = try ledger.subscriptionUsage(plan: .openCodeGo, interval: window)
      #expect(go.status == .partial && go.untimedRecords == 1)
      #expect(go.confirmed.records == 4 && go.confirmed.knownTokenRecords == 3)
      #expect(go.confirmed.tokens == 400 && go.unattributed.tokens == 5)
      #expect(go.confirmed.pricedRecords == 2)
      #expect(go.confirmed.pricedTokens == 380 && go.confirmed.priceCoverage == 0.95)
      #expect(go.confirmed.usd != nil && go.confirmed.cny == nil)
      #expect(go.confirmed.requests == nil && go.confirmed.unknownRequestRecords == 3)
      #expect(go.confirmed.knownRequests == 1)
      let api = try ledger.subscriptionUsage(plan: .deepSeekAPI, interval: window)
      #expect(api.confirmed.tokens == 20 && api.confirmed.records == 2)
      #expect(api.confirmed.knownRequests == 1 && api.confirmed.unknownRequestRecords == 1)
      #expect(api.confirmed.requests == nil && api.unattributed.tokens == 5)
    }
  }

  @Test func goTemplatesOnlyAttributeExplicitZCodeRoutes() throws {
    let go = ["opencode-go", "opencode-go-messages", "opencode-go-chat", "OPENCODE-GO-RESPONSES", "opencode-go-chat-2", "opencode-go-messages-10"]
    let other = ["opencode", "opencode-go-chat-1", "opencode-go-chat-02", "opencode-go-chat-proxy", "go", "other"]
    try fixture { ledger, _ in
      for id in go + other {
        let event = row(.zcode, id, id, 100, model: "opencode-go/minimax-m3.1-flash-free")
        let isGo = go.contains(id)
        #expect(event.billingChannelCode == (isGo ? "opencode_go" : "other"))
        #expect(event.displayCurrency == (isGo ? "USD" : "CNY"))
        #expect(PriceBook.estimate(event)?.amount == (isGo ? Decimal.zero : nil))
        try ledger.upsert([event])
      }
      try ledger.upsert([row(.zcode, nil, "missing", 10), row(.zcode, "account:bigmodel-start-plan", "start", 20),
                         row(.dsh, "opencode-go", "s|step|0|0|0", 30), row(.openCode, "opencode-go", "open", 40)])
      let usage = try ledger.subscriptionUsage(plan: .openCodeGo, interval: window)
      #expect(usage.confirmed.records == go.count + 2 && usage.confirmed.tokens == go.count * 100 + 70)
      #expect(usage.unattributed.tokens == 10)
      #expect(try ledger.subscriptionUsage(plan: .glmStart, interval: window).confirmed.tokens == 20)
    }
  }

  @Test func separateGLMPlansAndDoNotConvertMissingOrOtherCurrencyToZero() throws {
    try fixture { ledger, _ in
      try ledger.upsert([
        row(.zcode, "account:bigmodel-start-plan", "start", 0),
        row(.zcode, "account:bigmodel-individual-coding-plan", "domestic", 23),
        row(.openCode, "zhipuai-coding-plan", "local", 7),
        row(.openCode, "zai-coding-plan", "intl", 13),
      ])
      // A persisted CNY-valued fact reproduces a user's private CNY rate without changing
      // the price catalog shared with other tests.
      try ledger.db.execute("UPDATE event_facts SET currency='CNY',amount=2.25 WHERE id='local'")
      let domestic = try ledger.subscriptionUsage(plan: .glmDomestic, interval: window)
      #expect(domestic.confirmed.tokens == 30 && domestic.confirmed.cny == 2.25)
      #expect((domestic.confirmed.usd ?? 0) > 0 && domestic.confirmed.priceCoverage == 1)
      #expect(domestic.confirmed.requests == nil && domestic.confirmed.knownRequests == 1)
      let intl = try ledger.subscriptionUsage(plan: .glmInternational, interval: window)
      #expect(intl.confirmed.tokens == 13 && intl.confirmed.cny == nil)
      let startPlan = try ledger.subscriptionUsage(plan: .glmStart, interval: window)
      #expect(startPlan.status == .observed && startPlan.confirmed.tokens == 0)
      #expect(startPlan.confirmed.requests == 1 && startPlan.confirmed.usd == 0)
      #expect(startPlan.confirmed.cny == nil && startPlan.confirmed.priceCoverage == nil)
      let none = try ledger.subscriptionUsage(plan: .openCodeGo, interval: window)
      #expect(none.status == .noObservations && none.confirmed.tokens == nil)
      #expect(none.confirmed.requests == nil && none.confirmed.usd == nil)
    }
  }

  @Test func noPaymentAssumptionFromOpenAIOrDevinAndDeduplicatesDesktop() throws {
    try fixture { ledger, _ in
      try ledger.upsert([
        row(.codex, "openai", "s|response|abc", 8),
        row(.codex, nil, "s|count|x", 2),
        row(.codex, "other-vendor", "s|response|not-openai", 99),
        row(.devinCLI, "devin", "1:s:request:id", 12),
        row(.devinDesktop, nil, "s/usage", 12),
        row(.devinDesktop, nil, "desktop/usage", 7, offset: nil, session: "desktop"),
      ])
      let chat = try ledger.subscriptionUsage(plan: .chatGPT, interval: window)
      #expect(chat.status == .unattributable && chat.confirmed.tokens == nil)
      #expect(chat.unattributed.tokens == 10 && chat.unattributed.knownRequests == 1)
      #expect(chat.unattributed.unknownRequestRecords == 1 && chat.unattributed.requests == nil)
      let devin = try ledger.subscriptionUsage(plan: .devin, interval: window)
      #expect(devin.confirmed.tokens == nil && devin.unattributed.tokens == 12)
      #expect(devin.unattributed.requests == 1 && devin.untimedRecords == 1)
      let future = DateInterval(start: window.end, duration: 3600)
      let undated = try ledger.subscriptionUsage(plan: .devin, interval: future)
      #expect(undated.status == .noObservations && undated.untimedRecords == 1)
      #expect(undated.unattributed.tokens == nil)
    }
  }

  @Test func factoryWindowsExcludeCustomAPIModelsFromUsageAndOmittedCounts() throws {
    try fixture { ledger, _ in
      for (id, model, tokens) in [("api", "custom:test", 90), ("hosted", "hosted-custom:test", 7),
                                 ("unknown", nil, 3)] as [(String, String?, Int)] {
        for (suffix, lower, upper) in [("inside", 0, 5), ("crossing", -5, 5),
                                       ("undated", nil, nil)] as [(String, Int?, Int?)] {
          let end = upper.map { start.addingTimeInterval(Double($0)) }
          var event = UsageEvent(id: id + "-" + suffix, source: .droid, sessionID: id,
                                 model: model, timestamp: end, reportedTotal: tokens)
          event.observationStart = lower.map { start.addingTimeInterval(Double($0)) }
          event.observationEnd = end
          event.factoryCredits = Double(tokens)
          try ledger.upsert([event])
        }
      }
      for pool: SubscriptionPool in [.plan, .factoryStandard, .factoryCore, .factoryPremium] {
        let usage = try ledger.subscriptionUsage(plan: .factory, pool: pool, interval: window)
        #expect(usage.confirmed.records == 0 && usage.unattributed.records == 1)
        #expect(usage.unattributed.tokens == 7 && usage.unattributed.factoryCredits == 7)
        #expect(usage.untimedRecords == 1 && usage.crossingRecords == 1)
      }
      #expect(try ledger.totals().tokens == 300)
    }
  }

  @Test func cursorPoolsKeepAmbiguousModelSeparateAndNeverInferQuotaDebits() throws {
    try fixture { ledger, dir in
      let file = dir.appending(path: "cursor.csv")
      let contents = """
        Date,Model,Total Tokens,Request ID,Conversation ID
        2026-11-01T10:01:00Z,composer-2.5,10,a,c
        2026-11-01T10:01:01Z,gpt-6.1-sol,20,b,c
        2026-11-01T10:01:02Z,Auto,30,c,c
        2026-11-01T10:01:03Z,claude-opus,40,d,sand-subagent-known
        """
      try Data(contents.utf8).write(to: file)
      let csv = try CursorReader.read(file)
      try ledger.upsert(csv, fileKey: "cursor:" + file.path, stamp: "1")
      let t = try Date.ISO8601FormatStyle().parse("2026-11-01T10:00:00Z")
      let span = DateInterval(start: t, duration: 3600)
      let pools: [(SubscriptionPlan, SubscriptionPool, Int)] = [
        (.cursorLegacy, .cursorModels, 40), (.cursorLegacy, .otherModels, 50),
        (.cursorLegacy, .grokBot, 40), (.xSubscription, .shared, 80),
        (.xSubscription, .prepaid, 100), (.cursorLegacy, .plan, 100),
      ]
      for (plan, pool, expected) in pools {
        let usage = try ledger.subscriptionUsage(plan: plan, pool: pool, interval: span)
        #expect(usage.status == .unattributable && usage.confirmed.tokens == nil)
        #expect(
          usage.unattributed.tokens == expected && usage.unattributed.unknownRequestRecords == 0)
      }
      #expect(throws: ImportError.self) {
        try ledger.subscriptionUsage(plan: .openCodeGo, pool: .shared, interval: span)
      }
    }
  }
}
