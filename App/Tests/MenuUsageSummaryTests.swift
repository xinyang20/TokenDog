import Foundation
import TokenDogCore
import XCTest
@testable import TokenDog

final class MenuUsageSummaryTests: XCTestCase {
    func testLocalDaysMatchDSTAndWeekIncludesToday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        for (month, day, expectedHours) in [(3, 8, 23), (11, 1, 25)] {
            let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: 12)))
            let today = try XCTUnwrap(MenuUsageWindow(.today, now: now, calendar: calendar))
            let week = try XCTUnwrap(MenuUsageWindow(.week, now: now, calendar: calendar))
            XCTAssertEqual(today.bins.count, expectedHours)
            XCTAssertEqual(Set(today.bins.map(\.start)).count, expectedHours)
            XCTAssertEqual(week.bins.count, 7)
            XCTAssertEqual(week.bins.last, today.interval)
            XCTAssertEqual(today.bins.first?.start, today.interval.start)
            XCTAssertEqual(today.bins.last?.end, today.interval.end)
        }
    }

    func testRankingAndTrendShareEveryToolsUsageAcrossCalendarBoundary() throws {
        let calendar = Calendar.current
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 15)))
        let today = try XCTUnwrap(MenuUsageWindow(.today, now: now, calendar: calendar))
        let week = try XCTUnwrap(MenuUsageWindow(.week, now: now, calendar: calendar))
        let start = today.interval.start
        func event(_ id: String, _ source: SourceKind, _ at: Date?, _ tokens: Int?) -> UsageEvent {
            let recordID = source == .cursor ? "cache:bWVudQ==:\(Data(id.utf8).base64EncodedString()):" : id
            return UsageEvent(id: recordID, source: source, sessionID: id, timestamp: at, reportedTotal: tokens)
        }
        try withLedger { ledger in
            try ledger.upsert([
                event("before-week", .codex, week.interval.start.addingTimeInterval(-0.5), 1000),
                event("week-start", .cursor, week.interval.start, 50),
                event("yesterday", .dsh, start.addingTimeInterval(-0.5), 150),
                event("codex-a", .codex, start, 20),
                event("codex-b", .codex, start.addingTimeInterval(3600), 20),
                event("dsh", .dsh, now, 30), event("cursor", .cursor, now, 20),
                event("openCode", .openCode, now, 10), event("zero", .zcode, now, 0),
                event("missing", .devinCLI, now, nil),
                event("next-day", .codex, today.interval.end, 1000),
                event("undated", .codex, nil, 2000)
            ])
            let day = try summary(today, ledger: ledger)
            XCTAssertEqual(day.events, 7)
            XCTAssertEqual(day.tokens, 100)
            XCTAssertNil(day.usd)
            XCTAssertEqual(day.tools.map(\.id), ["codex", "dsh", "cursor"])
            XCTAssertEqual(day.tools.compactMap(\.share), [0.4, 0.3, 0.2])
            XCTAssertEqual(day.trend.compactMap(\.tokens), [20, 20, 60])
            XCTAssertEqual(day.observedSegments.map(\.count), [2, 1])
            let seven = try summary(week, ledger: ledger)
            XCTAssertEqual(seven.tokens, 300)
            XCTAssertEqual(seven.tools.map(\.tokens), [180, 70, 40])
            XCTAssertEqual(seven.trend.map(\.tokens), [50, nil, nil, nil, nil, 150, 100])
            XCTAssertEqual(seven.observedSegments.map(\.count), [1, 2])
        }
    }

    func testDroidObservationsCountWithinWholePeriodEvenWhenTheySpanTrendBins() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kathmandu"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 15)))
        let today = try XCTUnwrap(MenuUsageWindow(.today, now: now, calendar: calendar))
        let week = try XCTUnwrap(MenuUsageWindow(.week, now: now, calendar: calendar))
        let start = today.interval.start
        func observation(_ id: String, from: TimeInterval, to: TimeInterval, tokens: Int) -> UsageEvent {
            let end = start.addingTimeInterval(to)
            return UsageEvent(id: id, source: .droid, sessionID: id, model: "gpt-6-sol", timestamp: end,
                              input: tokens, output: 0, reportedTotal: tokens,
                              observationStart: start.addingTimeInterval(from), observationEnd: end)
        }
        try withLedger { ledger in
            try ledger.upsert([observation("across-hour", from: 3500, to: 3700, tokens: 1_000),
                               observation("across-midnight", from: -600, to: 300, tokens: 2_000)])
            let day = try summary(today, ledger: ledger)
            XCTAssertEqual(day.events, 1)
            XCTAssertEqual(day.tokens, 1_000)
            XCTAssertEqual(try XCTUnwrap(day.usd), 0.002, accuracy: 0.0000001)
            XCTAssertEqual(day.tools.map(\.id), [SourceKind.droid.rawValue])
            XCTAssertEqual(day.tools.first?.share, 1)
            XCTAssertTrue(day.observedSegments.isEmpty)

            let previousDay = start.addingTimeInterval(-7200)
            try ledger.upsert([UsageEvent(id: "codex", source: .codex, sessionID: "s", timestamp: previousDay, reportedTotal: 1_000)])
            let seven = try summary(week, ledger: ledger)
            XCTAssertEqual(seven.events, 3)
            XCTAssertEqual(seven.tokens, 4_000)
            XCTAssertEqual(try XCTUnwrap(seven.usd), 0.006, accuracy: 0.0000001)
            XCTAssertEqual(seven.tools.map(\.tokens), [3_000, 1_000])
            XCTAssertEqual(seven.tools.compactMap(\.share), [0.75, 0.25])
            XCTAssertEqual(seven.trend.map(\.tokens), [nil, nil, nil, nil, nil, 1_000, 1_000])
        }
    }

    func testNoObservationsUnknownTokensAndMeasuredZeroRemainDistinct() throws {
        let today = try XCTUnwrap(MenuUsageWindow(.today, now: .now, calendar: .current))
        try withLedger { ledger in
            func read() throws -> MenuUsageSummary { try summary(today, ledger: ledger) }
            let empty = try read()
            XCTAssertEqual(empty.events, 0)
            XCTAssertNil(empty.tokens)
            XCTAssertTrue(empty.tools.isEmpty)
            try ledger.upsert([UsageEvent(id: "unknown", source: .codex, sessionID: "first", timestamp: today.interval.start)])
            let unknown = try read()
            XCTAssertEqual(unknown.events, 1)
            XCTAssertNil(unknown.tokens)
            XCTAssertTrue(unknown.observedSegments.isEmpty)
            XCTAssertTrue(unknown.trend.allSatisfy { $0.tokens == nil })
            try ledger.upsert([UsageEvent(id: "zero", source: .zcode, sessionID: "second", timestamp: today.interval.start, reportedTotal: 0)])
            let zero = try read()
            XCTAssertEqual(zero.tokens, 0)
            XCTAssertEqual(zero.trend.compactMap(\.tokens), [0])
            XCTAssertEqual(zero.observedSegments.map(\.count), [1])
            XCTAssertEqual(zero.tools.map(\.id), ["zcode"])
            XCTAssertNil(zero.tools.first?.share)
            XCTAssertNil(zero.usd)
        }
    }

    private func summary(_ window: MenuUsageWindow, ledger: UsageLedger) throws -> MenuUsageSummary {
        let usage = try ledger.periodUsage(.init(interval: window.interval), bucket: window.bucket.ledger,
                                           timeZone: window.calendar.timeZone)
        return MenuUsageSummary(window: window, usage: usage)
    }

    private func withLedger(_ body: (UsageLedger) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "TokenDog-menu-usage-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try body(UsageLedger(url: directory.appending(path: "usage.sqlite")))
    }
}
