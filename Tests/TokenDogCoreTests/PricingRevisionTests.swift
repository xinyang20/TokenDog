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
    #expect(PriceBook.estimate(event("openai/codex-auto-review-2026-10-15", at: next)) == nil)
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
    #expect(throws: (any Error).self) {
      try reopened.saveManual(
        model: "openai/protected-2025-10-01", input: 5, output: 8, read: 0, write: nil,
        currency: "USD", since: early)
    }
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

  @Test func packageTestsNeverUseTheUserPriceHistory() {
    let temporary = FileManager.default.temporaryDirectory.standardizedFileURL
      .resolvingSymlinksInPath()
    let history = PriceBook.historyURL.standardizedFileURL.resolvingSymlinksInPath()
    #expect(history.path.hasPrefix(temporary.path + "/"))
    #expect(history.deletingLastPathComponent().lastPathComponent.hasPrefix("TokenDogTestPrices-"))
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
