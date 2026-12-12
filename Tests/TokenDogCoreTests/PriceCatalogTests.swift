import Foundation
import Testing

@testable import TokenDogCore

@Suite("内置价目文件")
struct PriceCatalogTests {
  private static let expected: [String: Set<String>] = [
    "alibaba": ["qwen3-coder-flash", "qwen3.5-flash", "qwen3.5-plus", "qwen3.6-flash", "qwen3.6-plus", "qwen3.7-flash", "qwen3.7-max", "qwen3.7-max-preview", "qwen3.7-plus", "qwen3.8-flash", "qwen3.8-max", "qwen3.8-max-0902", "qwen4-max"],
    "anthropic": ["claude-fable-5", "claude-fable-5-1", "claude-fable-5-2", "claude-haiku-4-5", "claude-haiku-4-5-20251001", "claude-haiku-5-5", "claude-mythos-5", "claude-mythos-5-1", "claude-mythos-5-2", "claude-opus-4", "claude-opus-4-1", "claude-opus-4-1-20250805", "claude-opus-4-20250514", "claude-opus-4-5", "claude-opus-4-5-20251101", "claude-opus-4-6", "claude-opus-4-7", "claude-opus-4-8", "claude-opus-5", "claude-opus-5-5", "claude-sonnet-4", "claude-sonnet-4-20250514", "claude-sonnet-4-5", "claude-sonnet-4-5-20250929", "claude-sonnet-4-6", "claude-sonnet-5", "claude-sonnet-5-5"],
    "channels": ["cursor/claude-4.6-opus-high-thinking", "cursor/claude-fable-5", "cursor/claude-fable-5-thinking-high", "cursor/claude-opus-4-6", "cursor/claude-opus-4-7", "cursor/claude-opus-4-7-max", "cursor/claude-opus-4-7-thinking-high", "cursor/claude-opus-4-7-thinking-xhigh", "cursor/claude-opus-5", "cursor/claude-opus-5-5", "cursor/claude-opus-5-5-medium", "cursor/claude-opus-5-low", "cursor/claude-opus-5-thinking-high", "cursor/claude-sonnet-5-5", "cursor/claude-sonnet-5-5-high", "cursor/composer-2-fast", "cursor/composer-2.5", "cursor/composer-2.5-fast", "cursor/cursor-grok-4.5-high", "cursor/cursor-grok-4.6-high", "cursor/cursor-grok-4.6-high-fast", "cursor/cursor-grok-4.6-medium", "cursor/gemini-2.5-flash", "cursor/gpt-5.4-medium", "cursor/grok-4.5", "cursor/grok-4.6", "cursor/grok-4.6-fast", "cursor/grok-4.7", "cursor/grok-4.7-fast", "cursor/grok-4.7-high", "cursor/grok-4.7-high-fast", "opencode-go/deepseek-v4.1-flash", "opencode-go/glm-5.3-flash", "opencode-go/minimax-m3.1-flash-free"],
    "deepseek": ["deepseek-flash", "deepseek-v4-flash", "deepseek-v4-flash-vision-exp", "deepseek-v4-pro", "deepseek-v4.1-flash", "deepseek-v4.1-flash-1017", "deepseek-v4.1-flash-expires-on-0910"],
    "free": ["agent_review", "codex-auto-review", "compactor", "cursor auto", "grok-bot-automation", "grok-bot-cua", "grok-bot-default", "mimo-v2.6-pro-ultraspeed", "qwen/qwen3.8-27b", "summarizer", "swe-1-6-slow", "swe-2-high", "swe-2-max"],
    "google": ["gemini-2.5-flash", "gemini-2.5-flash-lite", "gemini-2.5-flash-preview-tts", "gemini-2.5-pro", "gemini-2.5-pro-preview-tts", "gemini-3-flash-preview", "gemini-3.1-flash-lite", "gemini-3.1-flash-tts-preview", "gemini-3.1-pro-preview", "gemini-3.1-pro-preview-customtools", "gemini-3.5-flash", "gemini-3.5-flash-lite", "gemini-3.5-transcribe", "gemini-3.5-transcribe-live", "gemini-3.6-flash", "gemini-3.7-flash", "gemini-3.8-flash", "gemini-3.8-flash-lite-tts", "gemini-3.8-flash-tts", "gemini-4-argon", "gemini-4-argon-trial", "gemini-4-carbon", "gemini-4-hydrogen", "gemini-4-neon", "gemini-robotics-er-2-preview", "gemini-robotics-er-2-streaming-preview"],
    "minimax": ["minimax-m3", "minimax-m3.1-flash", "minimax-m4"],
    "moonshot": ["kimi-k2.6", "kimi-k2.7-code", "kimi-k2.7-code-highspeed", "kimi-k3", "kimi-k3.1-pro", "kimi-k3.1-pro-highspeed"],
    "openai": ["codex-mini-latest", "gpt-4.1", "gpt-4.1-mini", "gpt-4.1-nano", "gpt-4o", "gpt-4o-mini", "gpt-5", "gpt-5-codex", "gpt-5-mini", "gpt-5-nano", "gpt-5-pro", "gpt-5.1", "gpt-5.1-codex", "gpt-5.1-codex-max", "gpt-5.1-codex-mini", "gpt-5.2", "gpt-5.2-codex", "gpt-5.2-pro", "gpt-5.3-codex", "gpt-5.4", "gpt-5.4-mini", "gpt-5.4-nano", "gpt-5.4-pro", "gpt-5.5", "gpt-5.5-pro", "gpt-5.6-luna", "gpt-5.6-sol", "gpt-5.6-terra", "gpt-6-astra", "gpt-6-luna", "gpt-6-sol", "gpt-6.1-sol", "gpt-6.1-terra", "gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.3-astra", "gpt-daybreak-blue-latest", "o3", "o3-pro", "o4-mini"],
    "tencent": ["hy3", "hy4", "hy4-flash", "hy4-preview"],
    "xai": ["grok-4.20-0309-non-reasoning", "grok-4.20-0309-reasoning", "grok-4.20-multi-agent-0309", "grok-4.3", "grok-4.5", "grok-4.6", "grok-4.7"],
    "xiaomi": ["mimo-v2.5", "mimo-v2.5-pro", "mimo-v2.6-flash", "mimo-v2.6-pro"],
    "zhipu": ["glm-4.6", "glm-4.7", "glm-4.7-flash", "glm-4.7-flashx", "glm-5", "glm-5-turbo", "glm-5.1", "glm-5.2", "glm-5.3", "glm-5.3-flash", "glm-5.3-flashx", "glm-5.4", "glm-5v-turbo"],
  ]
  private static let rules: Set<String> = [
    "claude-cache", "long272k", "deepseek", "deepseek-go", "glm51-context", "glm5-context", "glm47-context", "grok47-aggregate",
  ]

  private func vendors() throws -> [PriceVendor] {
    try PriceBook.vendorFiles.map { try PriceVendor.decode(Data(contentsOf: $0)) }
  }

  @Test func everyFileDecodesAndListsTheExpectedModels() throws {
    let vendors = try vendors()
    #expect(vendors.count == PriceBook.vendors.count)
    #expect(Dictionary(uniqueKeysWithValues: vendors.map { ($0.id, Set($0.prices.flatMap(\.models))) }) == Self.expected)
    for (file, vendor) in zip(PriceBook.vendorFiles, vendors) {
      #expect(file.lastPathComponent == "prices-\(vendor.id).json")
    }
    let owners = vendors.flatMap { vendor in Set(vendor.prices.flatMap(\.models)).map { ($0, vendor.id) } }
    #expect(Dictionary(grouping: owners, by: \.0).filter { $0.value.count > 1 }.isEmpty)
  }

  @Test func rowsComeFromTheVendorAndStayConsistent() throws {
    let day = Date.ISO8601FormatStyle().year().month().day()
    for vendor in try vendors() {
      switch vendor.kind {
      case .vendor:
        #expect(try day.parse(vendor.checked ?? "") <= .now, "\(vendor.id)")
        #expect(!vendor.pages.isEmpty && vendor.pages.allSatisfy { vendor.domains.contains($0.host() ?? "") }, "\(vendor.id)")
      case .channel: #expect(vendor.aliases.isEmpty)
      case .free: #expect(vendor.aliases.isEmpty && vendor.domains.isEmpty)
      }
      #expect(vendor.aliases.allSatisfy { $0.hasSuffix("/") && !["cursor/", "devin/", "opencode-go/"].contains($0) })
      var seen = Set<String>()
      for row in vendor.prices {
        let label = "\(vendor.id) \(row.models)"
        if vendor.kind == .free {
          #expect(row.source.absoluteString == "tokendog://prices/free", "\(label)")
        } else {
          #expect(row.source.scheme == "https" && vendor.domains.contains(row.source.host() ?? ""), "\(label)")
        }
        #expect(["USD", "CNY"].contains(row.currency), "\(label)")
        #expect(row.rule.map(Self.rules.contains) ?? true, "\(label)")
        let tiers = row.contextTiers ?? []
        #expect(tiers.map(\.above) == tiers.map(\.above).sorted() && Set(tiers.map(\.above)).count == tiers.count, "\(label)")
        for prompt in [0] + tiers.map({ $0.above + 1 }) {
          let rates = row.rates(forPrompt: Decimal(prompt))
          #expect([rates.input, rates.output, rates.read ?? 0, rates.write ?? 0].allSatisfy { $0 >= 0 }, "\(label)")
          #expect((rates.read ?? 0) <= rates.input, "\(label)")
        }
        #expect([row.fast, row.ultrafast].compactMap { $0 }.allSatisfy { $0 > 1 }, "\(label)")
        #expect(row.fastRates.map { $0.input > row.input && $0.output > row.output && ($0.read ?? 0) >= (row.read ?? 0) } ?? true, "\(label)")
        for model in row.models {
          #expect(PriceBook.canonicalModel(model) == model, "\(label)")
          #expect(seen.insert("\(model) \(row.currency) \(row.since.timeIntervalSince1970)").inserted, "\(label)")
        }
      }
    }
  }

  @Test func vendorPrefixesOnlyWidenThePriceLookup() throws {
    let date = try Date.ISO8601FormatStyle().parse("2026-12-04T12:00:00Z")
    func event(_ model: String, _ source: SourceKind = .openCode) -> UsageEvent {
      UsageEvent(id: "e", source: source, sessionID: "s", model: model, provider: "relay", timestamp: date,
        input: 1_000_000, output: 1_000_000, cacheRead: 0, cacheWrite: 0)
    }
    #expect(PriceBook.estimate(event("moonshotai/kimi-k3"))?.amount == 18)
    #expect(PriceBook.estimate(event("x-ai/grok-4.7"))?.amount == 16)
    #expect(PriceBook.estimate(event("qwen/qwen3.8-27b"))?.amount == 0)
    #expect(PriceBook.estimate(event("moonshotai/kimi-unknown")) == nil)
    #expect(PriceBook.canonicalModel("moonshotai/kimi-k3") == "moonshotai/kimi-k3")
    #expect(PriceBook.officialVendors.count == 11 && PriceBook.officialVendors.allSatisfy { $0.models > 0 && $0.page != nil })
  }

  @Test func publishedTiersDiscountsAndFastRatesApply() throws {
    func at(_ text: String) throws -> Date { try Date.ISO8601FormatStyle().parse(text) }
    func cost(_ model: String, _ time: String, input: Int = 1_000_000, read: Int = 0, write: Int = 0,
              source: SourceKind = .openCode, provider: String = "relay", mode: String? = nil) throws -> MoneyEstimate? {
      var event = UsageEvent(id: "e", source: source, sessionID: "s", model: model, provider: provider, timestamp: try at(time),
        input: input, output: 1_000_000, cacheRead: read, cacheWrite: write)
      event.serviceMode = mode
      return PriceBook.estimate(event)
    }
    #expect(try cost("hy4", "2026-12-31T15:59:59Z")?.amount == Decimal(string: "1.6675"))
    #expect(try cost("hy4", "2026-12-31T16:00:00Z")?.amount == Decimal(string: "3.335"))
    #expect(try cost("qwen3.7-flash", "2026-12-04T00:00:00Z", input: 32_000)?.amount == Decimal(string: "0.13096"))
    #expect(try cost("qwen3.7-flash", "2026-12-04T00:00:00Z", input: 32_001)?.amount == Decimal(string: "0.4032001"))
    #expect(try cost("grok-4.7", "2026-12-04T00:00:00Z", input: 200_000)?.amount == Decimal(string: "12.8"))
    let haiku = try #require(try cost("claude-haiku-5-5", "2026-12-04T00:00:00Z", input: 0, read: 100_000, write: 1,
                                      source: .claude, provider: "anthropic"))
    #expect(haiku.inputPerMillion == Decimal(string: "0.5") && haiku.cacheWriteDefault == .fiveMinutes)
    let fast = try #require(try cost("claude-opus-5-5", "2026-12-04T00:00:00Z", source: .claude, provider: "anthropic", mode: "fast"))
    #expect(fast.amount == 48 && fast.tierCode == "official")
    #expect(try cost("o3", "2025-05-01T00:00:00Z", source: .codex, provider: "openai")?.amount == 50)
    #expect(try cost("o3", "2025-07-01T00:00:00Z", source: .codex, provider: "openai", mode: "fast")?.amount == Decimal(string: "17.5"))
    let mini = try #require(try cost("gpt-4o-mini", "2025-07-01T00:00:00Z", read: 1_000_000, source: .codex, provider: "openai", mode: "fast"))
    #expect(mini.amount == Decimal(string: "1.375") && !mini.speedDefault)
    #expect(try cost("mimo-v2.6-pro", "2026-12-04T00:00:00Z", input: 0, write: 1_000_000)?.amount == Decimal(string: "0.87"))
  }

  @Test(.enabled(if: ProcessInfo.processInfo.environment["TOKENDOG_PRICE_DISCOVERY"] != nil))
  func publicFeedListsModelsTheCatalogLacks() async throws {
    let (data, _) = try await URLSession.shared.data(from: PriceFeed.modelsDev.url)
    let feed = try PublicPrices.parse(data, source: .modelsDev, effectiveFrom: .now)
    let vendors = try vendors()
    let listed = Set(vendors.flatMap { $0.prices.flatMap(\.models) })
    var report: [String] = []
    for vendor in vendors where vendor.kind == .vendor {
      for provider in vendor.feeds ?? [] {
        for row in feed where row.models[0].hasPrefix(provider + "/") {
          let model = PriceBook.canonicalModel(String(row.models[0].dropFirst(provider.count + 1)))
          guard let current = vendor.prices.filter({ $0.models.contains(model) && $0.currency == "USD" && $0.since <= .now })
            .max(by: { $0.since < $1.since }) else {
            if !listed.contains(model), !model.contains("/") { report.append("\(vendor.id)\t缺少\t\(model)\t\(row.input)/\(row.output)") }
            continue
          }
          let tolerance = Decimal(string: "0.000001")!
          if abs(current.input - row.input) > tolerance || abs(current.output - row.output) > tolerance {
            report.append("\(vendor.id)\t不同\t\(model)\t内置 \(current.input)/\(current.output)，公开源 \(row.input)/\(row.output)")
          }
        }
      }
    }
    print(report.sorted().joined(separator: "\n"))
    #expect(!feed.isEmpty)
  }
}
