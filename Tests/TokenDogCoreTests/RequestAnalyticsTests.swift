import Foundation
import Testing
@testable import TokenDogCore

@Suite struct RequestAnalyticsTests {
    @Test(arguments: [5, 6]) func upgradeAndReplayCodexKeepsOneRowPerResponseAndSeparatesTurnTiming(from version: Int) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let sessions = root.appending(path: "sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = sessions.appending(path: "rollout-synthetic.jsonl")
        let lines = [
            #"{"type":"session_meta","payload":{"id":"chat"}}"#,
            #"{"type":"turn_context","payload":{"turn_id":"t1","model":"gpt-5.4"}}"#,
            #"{"type":"token_usage_record","payload":{"response_id":"one","thread_id":"chat","turn_id":"t1","turn_token_usage":{"output_tokens":600},"usage":{"input_tokens":800,"cached_input_tokens":600,"output_tokens":200,"reasoning_output_tokens":100,"total_tokens":1000}}}"#,
            #"{"type":"event_msg","payload":{"type":"token_count","info":{"model_context_window":4000,"last_token_usage":{"input_tokens":800,"cached_input_tokens":600,"output_tokens":200,"reasoning_output_tokens":100,"total_tokens":1000},"total_token_usage":{"input_tokens":10000,"output_tokens":2000,"total_tokens":12000}}}}"#,
            #"{"type":"event_msg","payload":{"type":"task_complete","turn_id":"t1","duration_ms":12000,"time_to_first_token_ms":3000}}"#,
            #"{"type":"turn_context","payload":{"turn_id":"t2"}}"#,
            #"{"type":"token_usage_record","payload":{"response_id":"two","thread_id":"chat","turn_id":"t2","usage":{"input_tokens":10,"output_tokens":5,"total_tokens":15}}}"#
        ]
        try Data(lines.joined(separator: "\n").utf8).write(to: file)
        let url = root.appending(path: "ledger.sqlite")
        do {
            let old = try UsageLedger(url: url)
            let key = "codex:" + file.resolvingSymlinksInPath().path
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            let stamp = try #require((attrs[.modificationDate] as? Date)?.timeIntervalSince1970)
            try old.upsert([UsageEvent(id: "chat|response|one", source: .codex, sessionID: "chat", input: 200,
                                      output: 200, cacheRead: 600, reportedTotal: 1000)],
                           fileKey: key, stamp: "quota-v\(version == 6 ? 3 : 2):\(attrs[.systemFileNumber] ?? "")/\(attrs[.size] ?? "")/\(stamp)|\(root.path)")
            for table in ["event_facts", "events"] {
                let missing = version == 6 ? ["turn_output_tokens"] : ["context_tokens", "context_window", "turn_duration_ms", "turn_first_token_ms", "outcome", "turn_output_tokens"]
                for column in missing {
                    try old.db.execute("ALTER TABLE \(table) DROP COLUMN \(column)")
                }
            }
            try old.db.execute("PRAGMA user_version=\(version)")
        }
        let service = try TokenDogService(databaseURL: url)
        let source = LocalSource(kind: .codex, url: root)
        #expect(try await service.refresh(source).imported == 2)
        #expect(try await service.refresh(source).filesSkipped == 1)
        let rows = try await service.details()
        #expect(rows.count == 2)
        let one = try #require(rows.first { $0.event.id == "chat|response|one" }?.event)
        #expect(one.id == "chat|response|one")
        #expect(one.contextTokens == 1000 && one.contextWindow == 4000)
        #expect(one.promptTokens == 800 && one.cacheHitRatio == 0.75)
        #expect(one.output == 200 && one.reasoning == 100 && one.total == 1000)
        #expect(one.turnDurationMS == 12000 && one.turnFirstTokenMS == 3000)
        #expect(one.turnOutputTokens == 600 && one.turnOutputRate == 50)
        #expect(one.durationMS == nil && one.firstTokenMS == nil && one.outputRate == nil)
        let two = try #require(rows.first { $0.event.id == "chat|response|two" }?.event)
        #expect(two.contextWindow == nil && two.turnDurationMS == nil)
        let summary = try await service.requestStatistics(.init(source: .codex))
        #expect(summary.records == 2 && summary.contextSamples == 1 && summary.averageContext == 1000)
        #expect(summary.windowSamples == 1 && summary.peakWindowRatio == 0.25)
        let totals = try await service.totals()
        #expect(totals.tokens == 1015 && totals.speedSamples == 0)
    }

    @Test func globalPagesRespectFiltersAndHaveStableCompositeOrdering() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try UsageLedger(url: dir.appending(path: "ledger.sqlite"))
        let stamp = Date.now
        func make(_ source: SourceKind, _ n: Int) -> UsageEvent {
            .init(id: String(n), source: source, sessionID: "chat", project: "demo", model: "example",
                  timestamp: stamp, input: 50, output: 15, cacheRead: 30, cacheWrite: 20,
                  reasoning: 5, durationMS: 3000, firstTokenMS: 500)
        }
        try db.upsert((0..<53).map { make(.codex, $0) } + [make(.dsh, 0)])
        let filter = LedgerFilter(interval: DateInterval(start: stamp.addingTimeInterval(-5), end: stamp.addingTimeInterval(5)),
                                  project: "demo", model: "example")
        let first = try db.details(filter: filter, limit: 50)
        let rest = try db.details(filter: filter, limit: 50, offset: 50)
        #expect(try db.requestStatistics(filter).records == 54)
        #expect(first.count == 50 && rest.count == 4 && rest.last?.event.source == .dsh)
        #expect(Set((first + rest).map { $0.event.source.rawValue + $0.event.id }).count == 54)
        let event = try #require(first.first?.event)
        #expect(event.cacheHitRatio == 0.3 && event.outputRate == 5 && event.generationRate == 6)
        #expect(try db.details(source: .dsh, sessionID: "chat", filter: filter).count == 1)
        #expect(try db.detailCount(filter: filter) == 54 && db.detailCount(source: .codex, sessionID: "chat", filter: filter) == 53)
        #expect(try db.requestStatistics(.init(model: "absent")).records == 0)
        let unknown = UsageEvent(id: "missing", source: .dsh, sessionID: "chat", input: 1)
        #expect(unknown.cacheHitRatio == nil && unknown.promptTokens == nil)
    }

    @Test func dshCapacityFollowsReportedRoute() throws {
        var log = DSHLog()
        log.consume(["type":"session", "id":"s"])
        log.consume(["type":"request/context","data":["model":"A","contextWindow":4000]])
        func response(_ model: String, _ seq: Int) -> LogFields {
            ["type":"assistant/message","seq":seq,"data":["message":["source":["model":model]],"usage":["inputTokens":60,"outputTokens":40,"totalTokens":100]]]
        }
        log.consume(response("A", 1))
        log.consume(response("B", 2))
        log.consume(["type":"request/context","data":["model":"B"]])
        log.consume(response("B", 3))
        let rows = try log.finish()
        #expect(rows.first { $0.id == "s|seq|1" }?.contextWindow == 4000)
        #expect(rows.filter { $0.model == "B" }.allSatisfy { $0.contextWindow == nil && $0.contextTokens == 100 })
    }
}
