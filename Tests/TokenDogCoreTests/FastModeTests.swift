import Foundation
import Testing
@testable import TokenDogCore

@Suite("快速模式的识别与计价")
struct FastModeTests {
  private let catalog = PriceBook.updates.snapshot()

  private func instant(_ text: String) throws -> Date { try Date.ISO8601FormatStyle().parse(text) }

  private func codex(_ rows: [String]) throws -> [UsageEvent] {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appending(path: "rollout.jsonl")
    try Data(rows.joined(separator: "\n").utf8).write(to: url)
    return try LogReaders.read(url, source: .codex).sorted { ($0.timestamp ?? .distantPast) < ($1.timestamp ?? .distantPast) }
  }

  private func settings(_ tier: String?) -> String {
    let field = tier.map { #","service_tier":"\#($0)""# } ?? ""
    return #"{"type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"model":"gpt-6-astra","permission_profile":{"type":"managed"}\#(field)}}}"#
  }

  private func count(_ minute: Int, total: Int) -> String {
    let stamp = String(format: "2026-11-17T05:%02d:00.000Z", minute)
    return #"{"type":"event_msg","timestamp":"\#(stamp)","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(total),"output_tokens":0,"total_tokens":\#(total)},"last_token_usage":{"input_tokens":10,"output_tokens":0,"total_tokens":10}}}}"#
  }

  @Test func codexFollowsTheLatestThreadSettingsIncludingInheritedHistory() throws {
    let header = #"{"type":"session_meta","payload":{"id":"session","model_provider":"openai","cwd":"/synthetic"}}"#
    let turn = #"{"type":"turn_context","payload":{"turn_id":"turn","model":"gpt-6-astra"}}"#
    let rows = try codex([
      header, count(0, total: 10), settings("priority"), turn, count(1, total: 20),
      // A snapshot that does not name the tier leaves the earlier one in force.
      settings(nil), count(2, total: 30), settings("ultrafast"), count(3, total: 40),
      settings("default"), count(4, total: 50), settings("Fast"), count(5, total: 60)
    ])
    #expect(rows.map(\.serviceMode) == [nil, "fast", "fast", "ultrafast", nil, "fast"])

    // A fork replays its parent's settings before its own first turn.
    let child = #"{"type":"session_meta","payload":{"id":"child","forked_from_id":"parent","model_provider":"openai"}}"#
    let started = #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"new-turn"}}"#
    let forked = try codex([child, settings("priority"), count(0, total: 100), started, turn, count(1, total: 110)])
    #expect(forked.count == 1 && forked.first?.serviceMode == "fast")
  }

  @Test func codexUsesPublishedRatesAndTwiceStandardForUnpublishedFast() throws {
    let date = try instant("2026-11-17T05:00:00Z")
    func quote(_ model: String, _ mode: String?, input: Int = 100_000, read: Int = 0, at time: Date? = nil)
      -> (estimate: MoneyEstimate?, reason: String)
    {
      let event = UsageEvent(id: "c", source: .codex, sessionID: "s", model: model, provider: "openai", timestamp: time ?? date,
                             input: input, output: 100_000, cacheRead: read, cacheWrite: 0, serviceMode: mode)
      return PriceBook.codedValuation(event, catalog: catalog)
    }
    #expect(quote("gpt-6-astra", nil).estimate?.amount == 6)
    let fast = try #require(quote("gpt-6-astra", "fast").estimate)
    #expect(fast.amount == 12 && fast.inputPerMillion == 20 && fast.outputPerMillion == 100 && fast.tierCode == "official")
    #expect(quote("gpt-6-astra", "ultrafast").estimate?.amount == 36)
    #expect(quote("gpt-6.1-sol", "ultrafast", read: 100_000).estimate?.amount == Decimal(string: "7.26")!)
    // Fast stacks with the long-context premium of the same request.
    #expect(quote("gpt-6-astra", "fast", input: 300_000).estimate?.amount == Decimal(string: "27")!)
    #expect(quote("gpt-5.5", "fast").estimate?.amount == Decimal(string: "8.75")!)
    // Without a published Fast rate, Fast is estimated at twice the standard rate; Ultrafast is not.
    let longFast = try #require(quote("gpt-5.5", "fast", input: 300_000).estimate)
    #expect(longFast.amount == 15 && longFast.speedDefault && longFast.tierCode == "official_fast_2x")
    let nano = try #require(quote("gpt-5.4-nano", "fast").estimate)
    #expect(nano.amount == Decimal(string: "0.29")! && nano.speedDefault)
    #expect(quote("gpt-6.1-terra", "ultrafast").reason == "unpriced_fast_mode")
    let released = try instant("2026-12-12T05:00:00Z")
    #expect(quote("gpt-6.3-astra", nil, at: released).estimate?.amount == Decimal(string: "4.8")!)
    let astra = try #require(quote("gpt-6.3-astra", "fast", at: released).estimate)
    #expect(astra.amount == Decimal(string: "9.6")! && !astra.speedDefault && astra.tierCode == "official")
    #expect(quote("gpt-6.3-astra", "fast", input: 300_000, at: released).estimate?.amount == Decimal(string: "21.6")!)
    #expect(quote("gpt-6.3-astra", "ultrafast", at: released).reason == "unpriced_fast_mode")
    #expect(quote("gpt-6-astra", "flex").reason == "unknown_service_tier")
  }

  @Test func gpt62OfficialContextAndPacificUltrafastBoundaries() throws {
    let before = try instant("2027-02-28T23:59:59-08:00")
    let cutover = try instant("2027-03-01T00:00:00-08:00")
    let models: [(String, Decimal, Decimal, Decimal, Decimal)] = [
      ("gpt-6.2-astra", 8, 0.4, 10, 40), ("gpt-6.2-sol", 2, 0.1, 2.5, 10)
    ]
    for (model, input, read, write, output) in models {
      for time in [before, cutover, cutover.addingTimeInterval(1)] {
        let modes: [(String?, Decimal)] = [(nil, 1), ("fast", 2), ("ultrafast", time < cutover ? 3 : 6)]
        for (mode, speed) in modes {
          for prompt in [271_999, 272_000, 272_001] {
            let event = UsageEvent(id: "q", source: .codex, sessionID: "s", model: model, provider: "openai",
                                   timestamp: time, input: prompt - 3, output: 10, cacheRead: 2, cacheWrite: 1, serviceMode: mode)
            let estimate = try #require(PriceBook.codedValuation(event, catalog: catalog).estimate)
            let inputFactor = speed * (prompt > 272_000 ? 2 : 1)
            let outputFactor = speed * (prompt > 272_000 ? Decimal(1.5) : 1)
            #expect(estimate.inputPerMillion == input * inputFactor)
            #expect(estimate.cacheReadPerMillion == read * inputFactor)
            #expect(estimate.cacheWritePerMillion == write * inputFactor)
            #expect(estimate.outputPerMillion == output * outputFactor)
            let promptCost = (Decimal(prompt - 3) * input + 2 * read + write) * inputFactor
            #expect(estimate.amount == (promptCost + 10 * output * outputFactor) / 1_000_000)
          }
        }
      }
    }
  }

  @Test func factoryAndDevinFastVariantsFallBackToTheStandardTariff() throws {
    let date = try instant("2026-11-14T12:00:00Z")
    func devin(_ model: String, input: Int = 1_000_000) -> MoneyEstimate? {
      PriceBook.codedValuation(UsageEvent(id: "d", source: .devinCLI, sessionID: "s", model: model, provider: "devin",
        timestamp: date, input: input, output: 0, cacheRead: 0, cacheWrite: 0), catalog: catalog).estimate
    }
    let inferred = try #require(devin("claude-sonnet-5-5-medium-fast"))
    #expect(inferred.amount == 4 && inferred.speedDefault && inferred.tierCode == "official_fast_2x")
    #expect(devin("claude-opus-5-5-fast")?.amount == 8 && devin("claude-opus-5-5-medium-fast")?.tierCode == "official")
    // A published Fast rate takes precedence over the default.
    let published = try #require(devin("gpt-5.5-high-fast", input: 100_000))
    #expect(published.amount == Decimal(string: "1.25")! && !published.speedDefault)
    #expect(devin("swe-2-fast") == nil)

    func droid(_ model: String, write: Int = 0) -> MoneyEstimate? {
      var event = UsageEvent(id: "f", source: .droid, sessionID: "s", model: model, timestamp: date, input: 1_000_000,
                             output: 0, cacheRead: 0, cacheWrite: write, reportedTotal: 1_000_000 + write)
      event.observationStart = date.addingTimeInterval(-60)
      return PriceBook.codedValuation(event, catalog: catalog).estimate
    }
    #expect(droid("claude-opus-5-5-fast")?.amount == 8)
    #expect(droid("custom:claude-opus-5-5-fast-0")?.amount == 8)
    let cached = try #require(droid("claude-opus-5-5-fast", write: 1_000_000))
    #expect(cached.amount == 18 && cached.tierCode == "official_cache_5m")
    #expect(PriceBook.rates(model: "claude-opus-5-5-fast", asOf: date, source: .droid)?.inputPerMillion == 8)
    // Cursor publishes its own Fast tariffs. A variant without one stays unpriced.
    #expect(PriceBook.rates(model: "claude-opus-5-5-fast", asOf: date, provider: "cursor") == nil)
  }

  @Test func claudeFastModeUsesTwiceTheStandardRate() throws {
    let date = try instant("2026-11-14T08:00:00Z")
    var event = UsageEvent(id: "m", source: .claude, sessionID: "s", model: "claude-opus-4-8", provider: "anthropic",
                           timestamp: date, input: 1_000, output: 500, cacheRead: 2_000, cacheWrite: 3_000)
    event.cacheWrite1h = 0
    event.serviceMode = "fast"
    let fast = try #require(PriceBook.codedValuation(event, catalog: catalog).estimate)
    #expect(fast.amount == Decimal(string: "0.0745")! && fast.tierCode == "official_fast_2x")
    event.serviceMode = "fast+us"
    #expect(PriceBook.codedValuation(event, catalog: catalog).estimate?.amount == Decimal(string: "0.08195")!)
    let label = LedgerVocabulary.tierLabel("official_fast_2x")
    let bucket = MoneyBucket(month: "2026-11", source: .claude, channel: "", tier: label, usd: 1, cny: nil)
    #expect(TariffDefault.notes(in: [bucket]) == [SpeedDefault.label] && TariffDefault.applies(to: label))
  }
}
