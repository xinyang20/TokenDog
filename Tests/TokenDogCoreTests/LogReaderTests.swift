import Foundation
import Testing
@testable import TokenDogCore

@Suite("会话日志与压缩历史")
struct LogReaderTests {
    /// A valid single-segment Zstandard frame containing a raw block. Two such
    /// frames let the test split a JSON line across independent compressed frames.
    private func frame(_ value: String) -> Data {
        let bytes = Array(value.utf8)
        precondition(bytes.count <= 65_791)
        let size = bytes.count
        let block = size * 8 + 1
        var header: [UInt8] = [0x28, 0xb5, 0x2f, 0xfd]
        if size < 256 { header += [0x20, UInt8(size)] }
        else { header += [0x60, UInt8(truncatingIfNeeded: size - 256), UInt8((size - 256) >> 8)] }
        header += [UInt8(truncatingIfNeeded: block), UInt8(truncatingIfNeeded: block >> 8), UInt8(block >> 16)]
        return Data(header + bytes)
    }

    private func read(_ bytes: Data, _ source: SourceKind, name: String = "source.jsonl") throws -> [UsageEvent] {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        try bytes.write(to: url)
        return try LogReaders.read(url, source: source)
    }

    private let header = #"{"type":"session_meta","payload":{"id":"session","model_provider":"openai","cwd":"/example/project"}}"#
    private let turn = #"{"type":"turn_context","payload":{"turn_id":"turn","model":"model-a"}}"#
    private func count(_ stamp: String, _ input: Int, _ output: Int, cached: Int = 0,
                       lastInput: Int? = nil, lastOutput: Int? = nil) -> String {
        let last = #""input_tokens":\#(lastInput ?? input),"output_tokens":\#(lastOutput ?? output),"cached_input_tokens":\#(cached)"#
        return #"{"type":"event_msg","timestamp":"\#(stamp)","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\#(input),"output_tokens":\#(output),"cached_input_tokens":\#(cached),"total_tokens":\#(input+output)},"last_token_usage":{\#(last)}}}}"#
    }

    @Test func codexRepeatedSnapshotsAndMultipleRequests() throws {
        let first = count("2026-11-04T01:00:00.000Z", 30, 10, cached: 4)
        let second = count("2026-11-04T01:01:00.000Z", 37, 16, cached: 5, lastInput: 7, lastOutput: 6)
        let raw = [header, turn, first, first, second].joined(separator: "\n")
        let plain = try read(Data(raw.utf8), .codex).sorted { $0.id < $1.id }
        let encoded = frame(String(raw.prefix(140))) + frame(String(raw.dropFirst(140)))
        let compressed = try read(encoded, .codex, name: "source.jsonl.zst").sorted { $0.id < $1.id }
        #expect(plain == compressed)
        let renamed = try read(encoded, .codex, name: "rollout-2026-11-01T12-00-00-00000000-0000-4000-8000-000000000001.jsonl.zst")
        #expect(renamed.sorted { $0.id < $1.id } == plain)
        #expect(plain.count == 2)
        #expect(plain.compactMap(\.total).reduce(0,+) == 53)
        #expect(plain.compactMap(\.input).reduce(0,+) == 32)
        #expect(plain.allSatisfy { $0.timestamp != nil && $0.project == "/example/project" })
        #expect(throws: ImportError.self) { try read(Data(encoded.dropLast()), .codex) }
    }

    @Test func codexResponseAndMirroredCount() throws {
        let response = #"{"type":"token_usage_record","timestamp":"2026-11-04T02:30:00Z","payload":{"response_id":"response","thread_id":"session","usage":{"input_tokens":12,"output_tokens":8,"reasoning_output_tokens":5,"total_tokens":20}}}"#
        let snapshot = count("2026-11-04T02:30:01Z", 12, 8)
        let next = count("2026-11-04T02:30:05Z", 16, 12, lastInput: 4, lastOutput: 4)
        let raw = [header,turn,response,snapshot,snapshot,next].joined(separator: "\n")
        let rows = try read(Data(raw.utf8), .codex)
        #expect(rows.count == 2)
        #expect(rows.first { $0.id.contains("response") }?.reasoning == 5)
        #expect(rows.compactMap(\.total).reduce(0,+) == 28)
    }

    @Test func codexForkOmitsRepeatedParentPrefix() throws {
        let child = #"{"type":"session_meta","payload":{"id":"child","forked_from_id":"parent"}}"#
        let started = #"{"type":"event_msg","payload":{"type":"task_started","turn_id":"new-turn"}}"#
        let owned = count("2026-11-04T02:40:00Z", 125, 15, lastInput: 25, lastOutput: 5)
        let rows = try read(Data([child,count("2026-11-04T02:00:00Z",100,10),started,turn,owned].joined(separator:"\n").utf8), .codex)
        #expect(rows.count == 1 && rows.first?.total == 30)
    }

    @Test func compactionKeepsUnconfirmedResponseWithoutResponseID() throws {
        let record = #"{"type":"token_usage_record","timestamp":"2026-10-01T00:02:00.005Z","payload":{"turn_id":"turn","usage":{"input_tokens":500,"cached_input_tokens":200,"output_tokens":40,"reasoning_output_tokens":10,"total_tokens":540}}}"#
        let compacted = #"{"type":"compacted","timestamp":"2026-10-01T00:02:00.010Z","payload":{"message":"","replacement_history":[]}}"#
        let estimate = #"{"type":"event_msg","timestamp":"2026-10-01T00:02:00.020Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":0,"cached_input_tokens":0,"output_tokens":0,"reasoning_output_tokens":0,"total_tokens":15823},"total_token_usage":{"input_tokens":0,"output_tokens":0,"total_tokens":0}}}}"#
        let rows = try read(Data([header, turn, record, compacted, estimate].joined(separator:"\n").utf8), .codex)
        #expect(rows.count == 1)
        let event = try #require(rows.first)
        #expect(event.total == 540 && event.input == 300 && event.cacheRead == 200)
        #expect(event.output == 40 && event.reasoning == 10)
    }

    @Test func dshAttemptsSeedAndStreamClock() throws {
        let session = #"{"type":"session","id":"s","cwd":"/my/project","seedLength":3}"#
        let start = #"{"type":"step/start","seq":3,"time":1000,"data":{"turn":1,"step":1}}"#
        let retry = #"{"type":"llm/retry-started","seq":5,"time":1100,"data":{"turn":1,"step":1}}"#
        let attempt = #"{"type":"assistant/attempt","seq":4,"time":1070,"data":{"turn":1,"step":1,"stream":[{"type":"text-chunks","time0":1020,"dt":[2],"texts":["a","b"]},{"type":"chunk","time":1060,"chunk":{"type":"usage","usage":{"inputTokens":10,"outputTokens":4,"cacheReadTokens":8}}}]}}"#
        let message = #"{"type":"assistant/message","seq":6,"time":1200,"data":{"turn":1,"step":1,"message":{"id":"msg","source":{"provider":"p","model":"alias","replayState":{"response":{"responseModel":"served"}}}},"usage":{"inputTokens":7,"outputTokens":2,"reasoningTokens":1}}}"#
        let seed = message.replacingOccurrences(of: #""seq":6"#, with: #""seq":2"#)
        let raw = [session,seed,start,attempt,retry,message,message].joined(separator:"\n")
        let rows = try read(frame(raw), .dsh, name: "session.v4.jsonl.zstd")
        #expect(rows.count == 2)
        #expect(rows.compactMap(\.total).reduce(0,+) == 31)
        #expect(rows.first { $0.firstTokenMS != nil }?.firstTokenMS == 20)
        #expect(rows.first { $0.model == "served" }?.durationMS == 100)
    }

    @Test func dshOmittedCacheLanesAreZeroOnceTheTotalAccountsForTheRest() throws {
        let session = #"{"type":"session","id":"s","cwd":"/my/project"}"#
        func message(_ step: Int, _ usage: String) -> String {
            #"{"type":"assistant/message","seq":\#(step),"time":\#(1000 + step),"data":{"turn":1,"step":\#(step),"message":{"id":"m\#(step)","source":{"provider":"p","model":"m"}},"usage":\#(usage)}}"#
        }
        let raw = [session,
            message(1, #"{"inputTokens":3,"outputTokens":48,"totalTokens":10583,"cacheWriteTokens":10532}"#),
            message(2, #"{"inputTokens":11232,"outputTokens":215,"totalTokens":11447}"#),
            message(3, #"{"inputTokens":0,"outputTokens":0,"totalTokens":0}"#),
            message(4, #"{"inputTokens":5,"outputTokens":1,"totalTokens":9}"#),
            message(5, #"{"inputTokens":5,"outputTokens":1}"#)].joined(separator: "\n")
        let rows = try read(frame(raw), .dsh, name: "session.v4.jsonl.zstd").sorted { $0.timestamp! < $1.timestamp! }
        #expect(rows.map(\.cacheRead) == [0, 0, 0, nil, nil])
        #expect(rows.map(\.cacheWrite) == [10532, 0, 0, nil, nil])
    }

    @Test func incompleteJSONRetriesInsteadOfCommittingAFile() throws {
        #expect(throws: ImportError.self) {
            try read(Data((header + "\n" + #"{"type":"event_msg""#).utf8), .codex)
        }
    }

    @Test func quotaWindowsPreserveOriginalObservationTimes() throws {
        let first = #"{"type":"event_msg","timestamp":"2026-11-04T02:00:00Z","payload":{"type":"token_count","rate_limits":{"limit_id":"main","primary":{"window_minutes":300,"used_percent":41,"resets_at":1800000000},"secondary":{"window_minutes":10080,"used_percent":22}}}}"#
        let newest = #"{"type":"event_msg","timestamp":"2026-11-04T04:00:00Z","payload":{"type":"token_count","rate_limits":{"limit_id":"main","primary":{"window_minutes":300,"used_percent":0}}}}"#
        let another = #"{"type":"event_msg","timestamp":"2026-11-04T03:00:00Z","payload":{"type":"token_count","rate_limits":{"limit_id":"review","limit_name":"Review","primary":{"used_percent":3.5}}}}"#
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try frame([header,first,newest,another,first,newest].joined(separator:"\n")).write(to: url)
        let result = try LogReaders.readWithQuota(url, source: .codex)
        #expect(result.events.isEmpty && result.quotas.count == 1)
        let primary = try #require(result.quotas.first { $0.limitID == "main" && $0.slot == "primary" })
        #expect(primary.usedPercent == 0 && primary.resetsAt == nil)
        let history = try LogReaders.readCodexWindows(url,quotasOnly:true).quotas
        let secondary = try #require(history.first { $0.slot == "secondary" })
        #expect(secondary.usedPercent == 22 && secondary.observedAt < primary.observedAt)
        #expect(history.first { $0.label == "Review" }?.usedPercent == 3.5)
    }
}
