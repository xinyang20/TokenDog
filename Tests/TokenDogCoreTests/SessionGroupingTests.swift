import Foundation
import Testing
@testable import TokenDogCore

struct SessionGroupingTests {
    @Test func dayAndProjectOrderingPrecedesPagination() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = try UsageLedger(url: root.appending(path: "sessions.sqlite"))
        let today = Calendar.current.startOfDay(for: .now).addingTimeInterval(60)
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: today)!
        let events: [(String, String, Date, Int)] = [
            ("A", "one", today, 300), ("B", "two", yesterday, 250), ("C", "one", today, 100)
        ]
        try ledger.upsert(events.map { id, project, time, count in
            UsageEvent(id: id, source: .dsh, sessionID: id, project: project, timestamp: time, input: count, output: 0)
        })
        #expect(try ledger.sessions(sort: .tokens, limit: 2, groupByDay: true).map(\.metadata.id) == ["A", "C"])
        #expect(try ledger.sessions(sort: .tokens, limit: 2, offset: 2, groupByDay: true).map(\.metadata.id) == ["B"])
        #expect(try ledger.sessions(sort: .tokens, limit: 2).map(\.metadata.id) == ["A", "B"])
        #expect(try ledger.sessionProjectOrder(.init(), search: "", sort: .tokens) == ["one", "two"])
        #expect(try ledger.sessionProjectOrder(.init(), search: "two", sort: .recent) == ["two"])
    }
}
