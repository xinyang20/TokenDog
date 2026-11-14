import Foundation

struct DSHLog {
    private struct Step: Hashable { let turn: Int; let step: Int }
    private struct Attempt { var index = 0; var start: Int? }
    private var session: String?
    private var project: String?
    private var started: Int?
    private var updated: Int?
    private var title: String?
    private var titleTime: Int?
    private var seedLength = 0
    private var model: String?
    private var provider: String?
    private var contextWindow: Int?
    private var contextModel: String?
    private var contextProvider: String?
    private var steps: [Step: Attempt] = [:]
    private var events: [String: UsageEvent] = [:]
    private(set) var activity: HarnessActivity?

    private mutating func mark(_ phase: HarnessActivity.Phase, at time: Int?, sequence: Int?, stepOnly: Bool = false) {
        guard let session, let time, (sequence ?? seedLength) >= seedLength else { return }
        let date = Date(timeIntervalSince1970: Double(time) / 1000)
        guard date >= (activity?.observedAt ?? .distantPast) else { return }
        // A step keeps the island active while the menu continues measuring the same turn.
        var latest = HarnessActivity(source: .dsh, sessionID: session, observedAt: date, phase: phase)
        if stepOnly { latest.taskBoundary = activity?.taskBoundary }
        activity = latest
    }

    mutating func consume(_ row: LogFields) {
        guard let type = row.string("type") else { return }
        let data = row.field("data") ?? [:]
        let slot: Step?
        if let turn = data.count("turn"), let step = data.count("step") {
            slot = Step(turn: turn, step: step)
        } else { slot = nil }
        let time = row.count("time")
        if let time { updated = max(updated ?? time, time) }
        switch type {
        case "session":
            if let id = row.string("id") {
                session = id
                project = row.string("cwd")
                seedLength = row.count("seedLength") ?? 0
                started = row.count("createdAt") ?? time ?? started
            }
        case "session/title":
            let isLatest = titleTime.map { (time ?? 0) >= $0 } ?? true
            if let new = data.string("title"), !new.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty, isLatest {
                title = new
                titleTime = time
            }
        case "request/context":
            contextWindow = data.count("contextWindow").flatMap { $0 > 0 ? $0 : nil }
            contextModel = data.string("model")
            contextProvider = data.string("provider")
        case "request/header":
            let config = data.field("header")?.field("config")
            model = config?.string("model")
            provider = config?.string("provider")
        case "step/start":
            if let slot { steps[slot] = Attempt(start: time) }
            mark(.running, at: time, sequence: row.count("seq"), stepOnly: true)
        case "turn/start":
            mark(.running, at: time, sequence: row.count("seq"))
        case "turn/end", "session/cancel":
            mark(.ended, at: time, sequence: row.count("seq"))
        case "llm/retry-started":
            if let slot { steps[slot] = Attempt(index: (steps[slot]?.index ?? 0) + 1, start: time) }
        case "assistant/message", "assistant/attempt", "compaction/summary":
            guard let session, (row.count("seq") ?? seedLength) >= seedLength else { return }
            let stream = data["stream"] as? [LogFields] ?? []
            let final = stream.last { $0.field("chunk")?.string("type") == "usage" }?.field("chunk")?.field("usage")
            guard let usage = data.field("usage") ?? final else { return }
            let input = usage.count("inputTokens"), output = usage.count("outputTokens")
            var cache = usage.count("cacheReadTokens"), write = usage.count("cacheWriteTokens")
            let total = usage.count("totalTokens")
            // DSH leaves out a cache lane that is zero. The reported total confirms the omission
            // once the lanes that are present account for all of it.
            if let total, DroidMeter.sum([input, output, cache ?? 0, write ?? 0]) == total {
                (cache, write) = (cache ?? 0, write ?? 0)
            }
            guard [input, output, cache, write, total].contains(where: { $0 != nil }) else { return }
            let message = data.field("message")
            let routing = message?.field("source")
            let servedModel = routing?.field("replayState")?.field("response")?.string("responseModel")
            let summary = type == "compaction/summary"
            let attempt = slot.flatMap { steps[$0] }
            let key: String
            if let slot, !summary {
                // A final assistant/message can replace an earlier assistant/attempt
                // for this slot. Its key must stay fixed across partial file rescans.
                key = "\(session)|step|\(slot.turn)|\(slot.step)|\(attempt?.index ?? 0)"
            } else if let id = message?.string("id") ?? data.string("compactionId") ?? data.string("attemptId") {
                key = "\(type)|\(id)"
            } else if let seq = row.count("seq") {
                key = "\(session)|seq|\(seq)"
            } else { return }

            let start = summary ? nil : attempt?.start
            let end = ([time] + stream.compactMap { record -> Int? in
                guard let kind = record.field("chunk")?.string("type"), ["usage", "finish"].contains(kind) else { return nil }
                return record.count("time")
            }).compactMap { $0 }.max()
            let firstOutput = stream.compactMap { record -> Int? in
                if ["text-chunks", "reasoning-chunks", "tool-call-chunks"].contains(record.string("type")) {
                    return record.count("time0")
                }
                if let kind = record.field("chunk")?.string("type"),
                   ["text-delta", "reasoning-delta", "tool-call-delta"].contains(kind) { return record.count("time") }
                return nil
            }.min()
            func interval(_ until: Int?) -> Double? {
                guard let start, let until, until >= start else { return nil }
                return Double(until - start)
            }
            let stamp = time.map { Date(timeIntervalSince1970: Double($0) / 1000) }
            let requestedModel = routing?.string("model") ?? model
            let requestedProvider = routing?.string("provider") ?? provider
            let sameRoute = (contextModel == nil || requestedModel == contextModel) && (contextProvider == nil || requestedProvider == contextProvider)
            events[key] = UsageEvent(id: key, source: .dsh, sessionID: session, project: project,
                model: servedModel ?? routing?.string("model") ?? model,
                provider: routing?.string("provider") ?? provider, timestamp: stamp, input: input,
                output: output, cacheRead: cache, cacheWrite: write, reasoning: usage.count("reasoningTokens"),
                reportedTotal: total, durationMS: interval(end), firstTokenMS: interval(firstOutput),
                contextTokens: summary ? nil : total, contextWindow: !summary && sameRoute ? contextWindow : nil)
        default: break
        }
    }

    func finish() throws -> [UsageEvent] {
        guard session != nil else { throw ImportError.incompatibleFormat }
        return Array(events.values)
    }

    func metadata() -> [SessionMetadata] {
        guard let session else { return [] }
        var resolver = ProjectResolver()
        let identity = resolver.resolve(directory:project)
        func date(_ ms:Int?) -> Date? { ms.map { Date(timeIntervalSince1970:Double($0) / 1000) } }
        return [SessionMetadata(source:.dsh, id:session, title:title, project:identity.key, projectName:identity.name,
            directory:project, startedAt:date(started), updatedAt:date(updated), gitOrigin:identity.origin, titleUpdatedAt:date(titleTime))]
    }
}
