import Foundation
import Testing
@testable import TokenDogCore

struct SessionGroupingTests {
    @Test func hidesOnlyCodexReviewActivityBeforeGroupingAndPagination() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let ledger = try UsageLedger(url: root.appending(path: "ledger.sqlite"))
        let at = Date(timeIntervalSince1970: 1_798_300_001)
        func row(_ session: String, _ model: String, _ source: SourceKind = .codex) -> UsageEvent {
            .init(id: session + model, source: source, sessionID: session, project: session,
                  model: model, timestamp: at, input: 10, output: 0)
        }
        try ledger.upsert([row("auto", "openai/codex-auto-review-2026-10-15"), row("role", "gpt-6-sol"),
                           row("metadata", "gpt-6-sol"), row("mixed", "gpt-6-sol"), row("mixed", "codex-auto-review"),
                           row("other", "codex-auto-review", .openCode)])
        try ledger.syncSessions([.init(source: .codex, id: "role", role: "guardian_review"),
                                 .init(source: .codex, id: "metadata", model: "codex-auto-review")], source: .codex)
        var visible = LedgerFilter()
        visible.hidesCodexAutoReview = true
        for interval in [nil, DateInterval(start: at, duration: 60)] {
            visible.interval = interval
            let sessions = try ledger.sessions(visible, limit: 1) + ledger.sessions(visible, limit: 1, offset: 1)
            #expect(Set(sessions.map(\.metadata.id)) == ["mixed", "other"])
            #expect(try ledger.session(source: .codex, id: "role", filter: visible) == nil)
            #expect(try ledger.sessionProjectOrder(visible, search: "", sort: .tokens).count == 2)
            #expect(try ledger.details(source: .codex, sessionID: "mixed", filter: visible).count == 1)
            #expect(try ledger.dashboard(visible).totals.tokens == 20)
        }
        #expect(try ledger.dashboard().totals.tokens == 60)
        #expect(try ledger.sessions().count == 5)
    }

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
