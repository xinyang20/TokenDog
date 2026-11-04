import Foundation
import Testing

@testable import TokenDogCore

@Suite("本地日历时间序列")
struct LedgerCalendarSeriesTests {
  private func at(_ iso: String) throws -> Date { try Date.ISO8601FormatStyle().parse(iso) }

  private func fixture(_ body: (UsageLedger) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    try body(UsageLedger(url: folder.appending(path: "index.sqlite")))
  }

  private func row(_ id: String, _ time: Date?, _ count: Int, _ model: String = "a") -> UsageEvent {
    UsageEvent(
      id: id, source: .codex, sessionID: "session", model: model,
      timestamp: time, input: count, output: 0, cacheRead: 0)
  }

  @Test func quarterHourZoneSplitsUTCPreaggregatesAcrossDayAndMonth() throws {
    try fixture { db in
      let midnight = try at("2026-11-30T18:15:00Z")
      let lower = midnight.addingTimeInterval(-0.25)
      let upper = midnight.addingTimeInterval(3600)
      try db.upsert([
        row("outside", lower.addingTimeInterval(-0.01), 100), row("lo", lower, 1),
        row("new-day", midnight, 2), row("last", upper.addingTimeInterval(-0.01), 4),
        row("end", upper, 200), row("other-model", midnight, 16, "b"), row("undated", nil, 32),
      ])
      let tz = try #require(TimeZone(identifier: "Asia/Kathmandu"))
      let filter = LedgerFilter(interval: DateInterval(start: lower, end: upper), model: "a")
      for bucket in [LedgerBucket.hour, .day, .month] {
        let points = try db.series(filter, bucket: bucket, by: .model, timeZone: tz)
        #expect(points.map(\.key) == ["a", "a"] && points.map(\.totals.tokens) == [1, 6])
        #expect(points[1].date == midnight)
        let total = try db.totals(filter)
        #expect(points.reduce(0) { $0 + $1.totals.events } == total.events)
      }
      let short = LedgerFilter(
        interval: DateInterval(start: lower, end: midnight.addingTimeInterval(0.25)))
      let bands = try db.series(short, bucket: .day, by: .model, timeZone: tz)
      #expect(bands.map(\.totals.tokens) == [1, 2, 16])
      let all = try db.series(bucket: .day, timeZone: tz)
      #expect(all.map(\.totals.tokens) == [101, 222])
    }
  }

  @Test func DSTFoldKeepsBothHoursAndSpringDayHasTwentyThreeHours() throws {
    try fixture { db in
      let tz = try #require(TimeZone(identifier: "America/Los_Angeles"))
      let first = try at("2026-11-01T08:00:00Z")
      let second = try at("2026-11-01T09:00:00Z")
      let springStart = try at("2026-03-08T08:00:00Z")
      let springEnd = try at("2026-03-09T07:00:00Z")
      try db.upsert([
        row("fold-one", first.addingTimeInterval(420), 1),
        row("fold-two", second.addingTimeInterval(420), 2),
        row("spring-start", springStart, 4),
        row("spring-last", springEnd.addingTimeInterval(-1), 8),
        row("next-day", springEnd, 16),
      ])
      let folded = LedgerFilter(
        interval: DateInterval(start: first, end: second.addingTimeInterval(3600)))
      let hours = try db.series(folded, bucket: .hour, timeZone: tz)
      #expect(hours.map(\.date) == [first, second] && hours.map(\.totals.tokens) == [1, 2])
      let spring = LedgerFilter(
        interval: DateInterval(start: springStart, end: springEnd.addingTimeInterval(86400)))
      let days = try db.series(spring, bucket: .day, timeZone: tz)
      #expect(
        days.map(\.date) == [springStart, springEnd] && days.map(\.totals.tokens) == [12, 16])
      #expect(
        try db.series(
          LedgerFilter(interval: DateInterval(start: springEnd, duration: 0)), bucket: .day,
          timeZone: tz
        ).isEmpty)
    }
  }

  @Test func halfHourDSTTransitionDoesNotRepeatAnyEvent() throws {
    try fixture { db in
      let tz = try #require(TimeZone(identifier: "Australia/Lord_Howe"))
      let fold = try at("2026-04-04T15:00:00Z")
      let jump = try at("2026-10-03T15:30:00Z")
      try db.upsert([
        row("before-fold", fold.addingTimeInterval(-900), 1),
        row("after-fold", fold.addingTimeInterval(900), 2),
        row("before-jump", jump.addingTimeInterval(-900), 4),
        row("after-jump", jump.addingTimeInterval(900), 8),
      ])
      let points = try db.series(bucket: .hour, timeZone: tz)
      #expect(points.map(\.totals.tokens) == [1, 2, 4, 8])
      #expect(
        points.map(\.date) == [
          fold.addingTimeInterval(-3600), fold, jump.addingTimeInterval(-3600), jump,
        ])
    }
  }
}
