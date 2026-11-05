import Foundation
import Testing
@testable import TokenDogCore

struct SessionPerformanceTests {
    @Test func sessionStartAndRequestCompletionSetTheObservationClock() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let request = UsageEvent(id: "completed", source: .openCode, sessionID: "s",
            timestamp: now.addingTimeInterval(-70), output: 680, durationMS: 68000)
        let last = HarnessActivity.recentRequests([request], now: now).first
        #expect(last?.observedAt == now.addingTimeInterval(-2) && last?.speed == 10)
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let db = try UsageLedger(url: dir.appending(path: "clock.sqlite"))
        try db.upsert([request])
        try db.syncSessions([.init(source: .openCode, id: "s", startedAt: now.addingTimeInterval(-87))], source: .openCode)
        #expect(try db.sessionPerformance(source: .openCode, id: "s").observedOutputPerSecond == 8)
        try db.upsert([UsageEvent(id: "unknown", source: .openCode, sessionID: "s", timestamp: now.addingTimeInterval(-20))])
        #expect(try db.sessionPerformance(source: .openCode, id: "s").observedOutputPerSecond == nil)
    }

    @Test func dshLifecycleSkipsInheritedTurnsAndMarksCancellation() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let header = #"{"type":"session","id":"child","seedLength":2}"#
        let inherited = #"{"type":"turn/start","seq":1,"time":1000}"#
        let start = #"{"type":"turn/start","seq":2,"time":2000}"#
        let cancel = #"{"type":"session/cancel","seq":3,"time":3000}"#
        func stage(_ rows: [String]) throws -> HarnessActivity? {
            try Data(rows.joined(separator: "\n").utf8).write(to: file)
            return try LogReaders.readDSH(file).activity
        }
        #expect(try stage([header, inherited]) == nil)
        #expect(try stage([header, inherited, start])?.phase == .running)
        #expect(try stage([header, inherited, start, cancel])?.phase == .ended)
    }

    @Test func recentThroughputDoesNotCountTheBaselineOrOtherSessions() throws {
        let now = Date.now
        func row(_ id: String, _ session: String, _ seconds: Double, _ output: Int?) -> UsageEvent {
            UsageEvent(id: id, source: .codex, sessionID: session, timestamp: now.addingTimeInterval(seconds), input: 0, output: output)
        }
        let events = [row("old","s",-100,9000), row("a","s",-10,1000), row("b","s",0,200),
                      row("c","t",-1,100), row("future","s",20,500)]
        let samples = HarnessActivity.recentRequests(events, now: now)
        #expect(samples.first { $0.sessionID == "s" }?.recentThroughput == 20)
        #expect(samples.first { $0.sessionID == "t" }?.recentThroughput == nil)
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = try UsageLedger(url: root.appending(path: "demo.sqlite"))
        try db.upsert([events[1], events[2], events[3]])
        let whole = try db.sessionPerformance(source: .codex, id: "s")
        #expect(whole.observedOutputPerSecond == 20 && whole.observedSeconds == 10 && whole.outputPerSecond == nil)
    }
    @Test func sessionSpeedsUseOnlyMatchedDurationsAndRemainSeparateFromNativeSpeeds() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appending(path: "test.sqlite")
        let ledger = try UsageLedger(url: url)
        try ledger.upsert([
            UsageEvent(id:"a", source:.dsh, sessionID:"s", input:300, output:200, durationMS:1000, firstTokenMS:100, reportedSpeed:51),
            UsageEvent(id:"b", source:.dsh, sessionID:"s", input:300, output:200, durationMS:9000, firstTokenMS:300),
            UsageEvent(id:"c", source:.dsh, sessionID:"s", input:1000, output:800),
            UsageEvent(id:"d", source:.dsh, sessionID:"other", input:1, output:0, durationMS:100)
        ])
        let service = try TokenDogService(databaseURL:url)
        let p = try await service.sessionPerformance(source:.dsh, id:"s")
        #expect(p.outputPerSecond == 40 && p.tokensPerMinute == 6000)
        #expect(p.firstTokenMedianMS == 200 && p.reportedMedianSpeed == 51)
        #expect(p.events == 3 && p.timedEvents == 2 && p.firstTokenSamples == 2 && p.nativeSamples == 1)
        #expect(try await service.sessionPerformance(source:.codex,id:"s").outputPerSecond == nil)
        #expect(try await service.sessionPerformance(source:.dsh,id:"other").outputPerSecond == 0)
    }

    @Test func codexActiveTurnEndsAndInheritedReplayIsSkipped() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path:"rollout-demo.jsonl")
        let at = Date.now.addingTimeInterval(-2).formatted(.iso8601)
        let header = #"{"type":"session_meta","payload":{"id":"session","model_provider":"openai"}}"#
        let start = #"{"type":"event_msg","timestamp":"\#(at)","payload":{"type":"task_started","turn_id":"one"}}"#
        let finish = #"{"type":"event_msg","timestamp":"\#(at)","payload":{"type":"task_complete","turn_id":"one"}}"#
        try Data([header,start].joined(separator:"\n").utf8).write(to:file)
        #expect(try LogReaders.readCodexWindows(file,quotasOnly:false).activity?.phase == .running)
        try Data([header,start,finish].joined(separator:"\n").utf8).write(to:file)
        #expect(try LogReaders.readCodexWindows(file,quotasOnly:false).activity?.phase == .ended)
        let inherited = #"{"type":"session_meta","payload":{"id":"child","forked_from_id":"parent"}}"#
        try Data([inherited,finish].joined(separator:"\n").utf8).write(to:file)
        #expect(try LogReaders.readCodexWindows(file,quotasOnly:false).activity == nil)
    }

    @Test func latestCollectionCanBeExplicitlyEmpty() throws {
        for (provider, body) in [(QuotaProvider.go, #"{"usage":{}}"#),
                                 (.glmGlobal,#"{"data":{"limits":[]}}"#),(.deepSeek,#"{"balance_infos":[]}"#),
                                 (.devin,#"{"has_quota_allocation":false}"#)] {
            #expect(try QuotaDecoder.decode(Data(body.utf8),for:provider).metrics.isEmpty)
        }
        #expect(throws: QuotaFailure.self) { try QuotaDecoder.decode(Data("{}".utf8),for:.go) }
    }
}
