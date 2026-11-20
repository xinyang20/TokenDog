import Combine
import Foundation
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class MenuStatusTotalsTests: XCTestCase {
    private let midnight = Date(timeIntervalSince1970: 1_794_528_000) // 2026-11-13 00:00 UTC

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func fixture(_ events: [UsageEvent]) throws -> TokenDogService {
        let folder = FileManager.default.temporaryDirectory.appending(path: "TokenDog-menu-totals-" + UUID().uuidString)
        let url = folder.appending(path: "usage.sqlite")
        let ledger = try UsageLedger(url: url)
        try ledger.upsert(events)
        let service = try TokenDogService(databaseURL: url)
        removeFixture(folder, after: service)
        return service
    }

    private func key(_ period: MenuPeriod, _ source: SourceKind?, _ now: Date) throws -> MenuStatusTotals.Key {
        try XCTUnwrap(MenuStatusTotals.Key(period, source: source, now: now, calendar: calendar))
    }

    private func waitForKeys(_ keys: Set<MenuStatusTotals.Key>, in totals: MenuStatusTotals,
                             file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<300 where Set(totals.values.keys) != keys {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(Set(totals.values.keys), keys, file: file, line: line)
    }

    // gpt-6-sol's bundled USD rate is $2 per million input tokens at these dates.
    private func priced(_ id: String, input: Int, seconds: Int) -> UsageEvent {
        UsageEvent(id: id, source: .codex, sessionID: id, model: "gpt-6-sol",
                   timestamp: midnight.addingTimeInterval(Double(seconds)),
                   input: input, output: 0, cacheRead: 0, cacheWrite: 0)
    }

    private func unpriced(_ id: String, _ source: SourceKind, _ tokens: Int?, seconds: Int) -> UsageEvent {
        UsageEvent(id: id, source: source, sessionID: id, timestamp: midnight.addingTimeInterval(Double(seconds)), reportedTotal: tokens)
    }

    func testTwoSourcesAndPeriodsMoveAcrossMidnightWithoutChangingConfiguration() async throws {
        XCTAssertEqual(calendar.startOfDay(for: midnight), midnight)
        let before = midnight.addingTimeInterval(-1)
        let service = try fixture([
            priced("outside", input: 9000, seconds: -7 * 86400 - 1),
            priced("oldest-day", input: 1000, seconds: -7 * 86400),
            priced("previous-day", input: 2000, seconds: -60),
            priced("next-day", input: 5000, seconds: 0),
            unpriced("previous-tool", .dsh, 20, seconds: -1),
            unpriced("next-tool", .dsh, 30, seconds: 0)
        ])
        let model = MenuStatusTotals()
        let metrics: [MenuMetricChoice] = [.tokens(.today, .dsh), .dollars(.week, .codex)]
        let oldDay = try key(.today, .dsh, before), oldWeek = try key(.week, .codex, before)
        model.reload(service: service, metrics: metrics, revision: 1, now: before, calendar: calendar)
        try await waitForKeys([oldDay, oldWeek], in: model)
        XCTAssertEqual(model.values[oldDay]?.tokens, 20)
        XCTAssertEqual(model.values[oldDay]?.usdEvents, 0)
        let prior = try XCTUnwrap(model.values[oldWeek])
        XCTAssertEqual(prior.usdEvents, 2)
        XCTAssertEqual(prior.usd, 0.006, accuracy: 0.0000001)

        let newDay = try key(.today, .dsh, midnight), newWeek = try key(.week, .codex, midnight)
        model.reload(service: service, metrics: metrics, revision: 1, now: midnight, calendar: calendar)
        try await waitForKeys([newDay, newWeek], in: model)
        XCTAssertEqual(model.values[newDay]?.tokens, 30)
        let current = try XCTUnwrap(model.values[newWeek])
        XCTAssertEqual(current.tokens, 7000)
        XCTAssertEqual(current.usd, 0.014, accuracy: 0.0000001)
    }

    func testDevinMenuAndWindowFiltersIncludeBothSources() async throws {
        let service = try fixture([unpriced("cli", .devinCLI, 10, seconds: 1),
                                   unpriced("desktop", .devinDesktop, 20, seconds: 2),
                                   unpriced("other", .codex, 40, seconds: 3)])
        let totals = MenuStatusTotals()
        totals.reload(service: service, metrics: [.tokens(.today, .devinCLI), .dollars(.today, .devinDesktop)],
                      revision: 1, now: midnight, calendar: calendar)
        let devin = try key(.today, .devinCLI, midnight)
        try await waitForKeys([devin], in: totals)
        XCTAssertEqual(totals.values[devin]?.tokens, 30)
        var selection = UsageFilter()
        selection.source = .devinCLI
        let result = try await service.totals(selection.ledger(interval: devin.interval))
        XCTAssertEqual(result.tokens, 30)
    }

    func testSharedKeyAndAbsentUnknownAndZeroReadings() async throws {
        let service = try fixture([
            priced("known-zero", input: 0, seconds: 0),
            unpriced("token-without-price", .dsh, 15, seconds: 0),
            unpriced("unmeasured", .zcode, nil, seconds: 0)
        ])
        let model = MenuStatusTotals()
        let codex = try key(.today, .codex, midnight)
        model.reload(service: service, metrics: [.tokens(.today, .codex), .dollars(.today, .codex)],
                     revision: 1, now: midnight, calendar: calendar)
        try await waitForKeys([codex], in: model)
        let zero = try XCTUnwrap(model.values[codex])
        XCTAssertEqual(zero.known, 1)
        XCTAssertEqual(zero.tokenText, "0")
        XCTAssertEqual(zero.usdEvents, 1)
        XCTAssertEqual(zero.usd, 0)

        let dsh = try key(.today, .dsh, midnight), absent = try key(.today, .openCode, midnight)
        model.reload(service: service, metrics: [.dollars(.today, .dsh), .tokens(.today, .openCode)],
                     revision: 1, now: midnight, calendar: calendar)
        try await waitForKeys([dsh, absent], in: model)
        XCTAssertEqual(model.values[dsh]?.tokens, 15)
        XCTAssertEqual(model.values[dsh]?.usdEvents, 0)
        XCTAssertEqual(model.values[absent]?.events, 0)
        XCTAssertEqual(model.values[absent]?.tokenText, "—")

        let unknown = try key(.today, .zcode, midnight), all = try key(.today, nil, midnight)
        model.reload(service: service, metrics: [.tokens(.today, .zcode), .tokens(.today, nil)],
                     revision: 1, now: midnight, calendar: calendar)
        try await waitForKeys([unknown, all], in: model)
        XCTAssertEqual(model.values[unknown]?.events, 1)
        XCTAssertEqual(model.values[unknown]?.tokenText, "—")
        XCTAssertEqual(model.values[all]?.tokens, 15)
        model.reload(service: nil, metrics: [.tokens(.today, nil)], revision: 2, now: midnight, calendar: calendar)
        XCTAssertTrue(model.values.isEmpty, "账本断开后应移除前一个账本的读数")
    }

    func testRapidChangesOnlyPublishLatestSelection() async throws {
        let service = try fixture([unpriced("chosen", .zcode, 42, seconds: 0)])
        let model = MenuStatusTotals()
        var publications: [Set<MenuStatusTotals.Key>] = []
        let subscription = model.$values.sink { publications.append(Set($0.keys)) }
        defer { subscription.cancel() }
        for revision in 0..<12 {
            let previous: [MenuMetricChoice] = revision.isMultiple(of: 2)
                ? [.tokens(.today, .dsh), .dollars(.week, nil)] : [.tokens(.week, .codex)]
            model.reload(service: service, metrics: previous, revision: revision, now: midnight, calendar: calendar)
            await Task.yield()
        }
        let final = try key(.today, .zcode, midnight)
        model.reload(service: service, metrics: [.tokens(.today, .zcode)], revision: 12, now: midnight, calendar: calendar)
        let publicationsBeforeFinalRead = publications.count
        try await waitForKeys([final], in: model)
        _ = try await service.totals()
        await Task.yield()
        XCTAssertEqual(model.values[final]?.tokens, 42)
        XCTAssertTrue(publications.dropFirst(publicationsBeforeFinalRead).allSatisfy { $0 == [final] })
    }
}
