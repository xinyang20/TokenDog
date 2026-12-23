import Foundation

public struct CodexLocalQuotaSnapshot: Codable, Equatable, Sendable {
    public let observedAt: Date
    public let windows: [CodexQuotaWindow]
    public init(observedAt: Date, windows: [CodexQuotaWindow]) {
        self.observedAt = observedAt
        self.windows = windows
    }
}

public struct CodexQuotaWindow: Codable, Equatable, Sendable {
    public let limitID: String
    public let label: String?
    public let slot: String
    public let usedPercent: Double?
    public let windowMinutes: Int?
    public let resetsAt: Date?
    public let observedAt: Date
    public let provider: String?

    public init(limitID: String, label: String?, slot: String, usedPercent: Double?,
                windowMinutes: Int?, resetsAt: Date?, observedAt: Date, provider: String? = nil) {
        self.limitID = limitID
        self.label = label
        self.slot = slot
        self.usedPercent = usedPercent
        self.windowMinutes = windowMinutes
        self.resetsAt = resetsAt
        self.observedAt = observedAt
        self.provider = provider
    }
}

private struct CodexUsage: Equatable {
    let input: Int?
    let output: Int?
    let read: Int?
    let write: Int?
    let reasoning: Int?
    let total: Int?

    init?(_ fields: LogFields?) {
        guard let fields else { return nil }
        input = fields.count("input_tokens")
        output = fields.count("output_tokens")
        read = fields.count("cached_input_tokens") ?? fields.count("cache_read_input_tokens")
        write = fields.count("cache_write_input_tokens")
        reasoning = fields.count("reasoning_output_tokens")
        total = fields.count("total_tokens")
        guard [input, output, read, write, reasoning, total].contains(where: { $0 != nil }) else { return nil }
    }

    func delta(from old: Self) -> Self? {
        var fields: LogFields = [:]
        for (key, current, previous) in [
            ("input_tokens", input, old.input), ("output_tokens", output, old.output),
            ("cached_input_tokens", read, old.read), ("cache_write_input_tokens", write, old.write),
            ("reasoning_output_tokens", reasoning, old.reasoning), ("total_tokens", total, old.total)
        ] {
            if let current, let previous {
                guard current >= previous else { return nil }
                fields[key] = current - previous
            }
        }
        return Self(fields)
    }

    var uncached: Int? {
        input.map { max(0, max(0, $0 - (read ?? 0)) - (write ?? 0)) }
    }

    // Compaction may report a context-size estimate in last.total_tokens
    // while all usage counters are zero. It isn't another model response.
    var isContextEstimate: Bool {
        (total ?? 0) > 0 && [input, output, read, write, reasoning].allSatisfy { ($0 ?? 0) == 0 }
    }
}

struct CodexLog {
    let quotasOnly: Bool
    init(quotasOnly: Bool = false) { self.quotasOnly = quotasOnly }
    private var session: String?
    private var ownsHeader = false
    private(set) var lineage: SessionMetadata?
    private var model: String?
    private var provider: String?
    private var project: String?
    private var turn: String?
    // The tier belongs to the thread and stays in force until a later snapshot names another.
    // Inherited history keeps the parent's setting, so it is followed while replaying too.
    private var serviceMode: String?
    private(set) var activity: HarnessActivity?

    private mutating func mark(_ phase: HarnessActivity.Phase, row: LogFields) {
        guard !replaying, let session, let stamp = time(row),
              stamp >= (activity?.observedAt ?? .distantPast) else { return }
        activity = HarnessActivity(source: .codex, sessionID: session, observedAt: stamp, phase: phase)
    }
    private var eventTurns: [String: String] = [:]
    private var turnOutputs: [String: Int] = [:]
    private var turnTimings: [String: (Int?, Int?)] = [:]
    private var previous: CodexUsage?
    private var previousBalance: Decimal?
    private var replaying = false
    private var userFork = false
    private var previousStamp: String?
    private var stampOrdinal = 0
    private var pending: (event: UsageEvent, usage: CodexUsage)?
    private var events: [String: UsageEvent] = [:]
    private(set) var latestQuotaPacket: CodexLocalQuotaSnapshot?
    var quotas: [CodexQuotaWindow] { latestQuotaPacket?.windows ?? [] }
    private struct WindowKey: Hashable {
        let limit: String
        let slot: String
        let reset: Date?
        let minutes: Int?
        let unplacedDay: Int?
    }
    private var periods: [WindowKey: (first: CodexQuotaWindow, last: CodexQuotaWindow)] = [:]
    var quotaHistory: [CodexQuotaWindow] {
        var samples = periods.values.flatMap { $0.first == $0.last ? [$0.first] : [$0.first, $0.last] }
        // Some sources send sparse metadata-only heartbeats. Keep the latest for
        // the live card without losing earlier measured endpoints.
        samples += quotas.filter { !samples.contains($0) }
        return samples
    }

    mutating func consume(_ row: LogFields) {
        guard let type = row.string("type"), let payload = row.field("payload") else { return }
        switch type {
        case "session_meta":
            guard let id = payload.string("id") else { return }
            // Archives may be renamed or copied under another rollout UUID.
            // The first native header owns the stream, subsequent foreign
            // headers in a fork are inherited history.
            if let session, id.caseInsensitiveCompare(session) != .orderedSame { return }
            if !ownsHeader {
                session = id
                replaying = payload.string("forked_from_id") != nil
                userFork = payload.string("thread_source") == "user"
                let agent = payload.field("source")?.field("subagent")
                let isAgent = agent != nil || ["subagent", "guardian_review", "agent_created_thread"].contains(payload.string("thread_source"))
                if isAgent {
                    let parent = agent?.field("thread_spawn")?.string("parent_thread_id") ?? payload.string("forked_from_id")
                    lineage = SessionMetadata(source: .codex, id: id, parentID: parent == id ? nil : parent, role: "subagent")
                }
                ownsHeader = true
            }
            project = payload.string("cwd") ?? project
            provider = payload.string("model_provider") ?? provider
        case "turn_context":
            let id = payload.string("turn_id")
            if replaying && isOwnTurn(id, separator: false) { replaying = false }
            if !replaying {
                model = payload.string("model") ?? model
                project = payload.string("cwd") ?? project
                turn = id ?? turn
            }
        case "token_usage_record":
            guard !quotasOnly, !replaying, let usage = CodexUsage(payload.field("usage")), !usage.isContextEstimate,
                  payload.string("thread_id") == nil || payload.string("thread_id") == session else { return }
            flushPending()
            let key: String
            if let id = payload.string("response_id") {
                key = "\(session ?? "")|response|\(id)"
            } else {
                guard let stamp = row.string("timestamp") else { return }
                let counters = [usage.input, usage.output, usage.read, usage.write, usage.reasoning].map {
                    $0.map(String.init) ?? "-"
                }.joined(separator: "/")
                key = "\(session ?? "")|record|\(payload.string("turn_id") ?? turn ?? "")|\(stamp)|\(counters)"
            }
            if let id = payload.string("turn_id") ?? turn {
                eventTurns[key] = id
                turnOutputs[id] = payload.field("turn_token_usage")?.count("output_tokens")
            }
            pending = (event(key, row: row, usage: usage, model: payload.string("model") ?? model), usage)
        case "event_msg":
            switch payload.string("type") {
            case "thread_settings_applied":
                if let tier = payload.field("thread_settings")?.string("service_tier") { serviceMode = Self.serviceMode(tier) }
            case "task_started":
                let id = payload.string("turn_id")
                if replaying && isOwnTurn(id, separator: true) { replaying = false }
                if !replaying { turn = id ?? turn }
                mark(.running, row: row)
            case "task_complete", "turn_aborted":
                if !quotasOnly, !replaying, let id = payload.string("turn_id") {
                    turnTimings[id] = (payload.count("duration_ms"), payload.count("time_to_first_token_ms"))
                }
                if let id = payload.string("turn_id"), let turn, id != turn { break }
                mark(.ended, row: row)
            case "token_count":
                let observed = time(row)
                if !replaying, let limits = payload.field("rate_limits"), let at = observed {
                    observe(limits, at: at)
                }
                if !quotasOnly, let info = payload.field("info") {
                    let credits = payload.field("rate_limits").flatMap { limits -> Decimal? in
                        guard (limits.string("limit_id") ?? "codex") == "codex",
                              provider == nil || provider?.lowercased() == "openai" else { return nil }
                        return limits.field("credits").flatMap(CodexCredits.init)?.balance
                    }
                    let exhausted = observed.map { at in
                        latestQuotaPacket?.windows.contains { window in
                            window.limitID == "codex" && window.observedAt == at && window.currentPercent(at: at) == 100
                        } == true
                    } ?? false
                    let inferred = credits.map { balance in
                        // The final included request can reach 100% without drawing credits.
                        exhausted && (previousBalance.map { balance < $0 } ?? (balance > 0))
                    } ?? false
                    count(info, row: row, inferredCredits: inferred)
                    if !replaying { previousBalance = credits }
                }
            default: break
            }
        default: break
        }
    }

    // Turn UUID v7 carries its creation millisecond. An inherited prefix's turn
    // predates the child; a subagent's new task_started disambiguates a tie.
    private func isOwnTurn(_ id: String?, separator: Bool) -> Bool {
        guard let id, let session else { return false }
        func creation(_ raw: String) -> UInt64? {
            guard UUID(uuidString: raw) != nil, raw.dropFirst(14).first == "7" else { return nil }
            return UInt64(raw.replacingOccurrences(of: "-", with: "").prefix(12), radix: 16)
        }
        guard let turnMS = creation(id), let sessionMS = creation(session) else { return separator }
        return turnMS > sessionMS || (turnMS == sessionMS && (separator || userFork))
    }

    private mutating func flushPending() {
        if let pending { events[pending.event.id] = pending.event }
        pending = nil
    }

    private mutating func count(_ info: LogFields, row: LogFields, inferredCredits: Bool) {
        let cumulative = CodexUsage(info.field("total_token_usage"))
        let last = CodexUsage(info.field("last_token_usage"))
        if replaying {
            previous = cumulative ?? previous
            pending = nil
            return
        }
        if last?.isContextEstimate == true {
            if previous == nil { previous = cumulative }
            flushPending()
            return
        }
        var chosen: CodexUsage?
        if let cumulative {
            if previous == cumulative { return }
            if let previous {
                if let delta = cumulative.delta(from: previous) {
                    chosen = delta
                } else if cumulative == last || cumulative.total != nil && cumulative.total == last?.total {
                    // A new counter epoch starts with the first call's own usage.
                    chosen = last
                } else {
                    // Out-of-order or inherited counters must not lower the watermark.
                    return
                }
            } else {
                chosen = last ?? cumulative
            }
            previous = cumulative
        } else {
            chosen = last
        }
        guard let chosen else { return }
        if let pending, let last, pending.usage.input == last.input, pending.usage.output == last.output {
            // The request and the aggregate snapshot are two reports of one response.
            var measured = pending.event
            if inferredCredits { measured.inferredCodexCredits = true }
            if eventTurns[measured.id] == turn {
                measured.contextTokens = last.total
                measured.contextWindow = info.count("model_context_window").flatMap { $0 > 0 ? $0 : nil }
            }
            events[measured.id] = measured
            self.pending = nil
            return
        }
        flushPending()
        let stamp = row.string("timestamp") ?? ""
        if previousStamp == stamp { stampOrdinal += 1 } else { stampOrdinal = 0; previousStamp = stamp }
        let key = "\(session ?? "")|count|\(turn ?? "")|\(stamp)|\(stampOrdinal)"
        var measured = event(key, row: row, usage: chosen, model: model)
        if inferredCredits { measured.inferredCodexCredits = true }
        if let last, chosen == last {
            measured.contextTokens = last.total
            measured.contextWindow = info.count("model_context_window").flatMap { $0 > 0 ? $0 : nil }
        }
        eventTurns[key] = turn
        if let turn { turnOutputs.removeValue(forKey: turn) }
        events[key] = measured
    }

    /// Codex writes `priority` for the tier its UI and price table call Fast.
    static func serviceMode(_ tier: String) -> String? {
        switch tier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "", "default", "standard", "auto": nil
        case "priority", "fast": "fast"
        case let other: other
        }
    }

    private func time(_ row: LogFields) -> Date? {
        row.string("timestamp").flatMap { value in
            (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
                ?? (try? Date.ISO8601FormatStyle().parse(value))
        }
    }

    private mutating func observe(_ fields: LogFields, at timestamp: Date) {
        let route = provider?.lowercased()
        guard route == nil || route == "openai" else { return }
        let id = fields.string("limit_id") ?? "codex"
        var packet: [CodexQuotaWindow] = []
        for slot in ["primary", "secondary"] {
            guard let window = fields.field(slot) else { continue }
            let raw = window["used_percent"] as? NSNumber
            let percent = raw.flatMap { number -> Double? in
                let value = number.doubleValue
                return CFGetTypeID(number) != CFBooleanGetTypeID() && (0...100).contains(value) ? value : nil
            }
            let minutes = window.count("window_minutes").flatMap { $0 > 0 ? $0 : nil }
            let reset = window.count("resets_at").flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil }
            let sample = CodexQuotaWindow(limitID: id, label: fields.string("limit_name"),
                slot: slot, usedPercent: percent, windowMinutes: minutes, resetsAt: reset, observedAt: timestamp, provider: route)
            packet.append(sample)
            if percent != nil {
                let inside = reset.map { end in
                    timestamp < end && (minutes.map { end.timeIntervalSince(timestamp) <= Double($0) * 60 } ?? true)
                } ?? false
                let key = WindowKey(limit: id, slot: slot, reset: reset, minutes: minutes,
                                    unplacedDay: inside ? nil : Int(floor(timestamp.timeIntervalSince1970 / 86400)))
                let prior = periods[key] ?? (first: sample, last: sample)
                periods[key] = (timestamp < prior.first.observedAt ? sample : prior.first,
                                timestamp >= prior.last.observedAt ? sample : prior.last)
            }
        }
        if timestamp >= (latestQuotaPacket?.observedAt ?? .distantPast) {
            latestQuotaPacket = .init(observedAt:timestamp,windows:packet)
        }
    }

    private func event(_ id: String, row: LogFields, usage: CodexUsage, model: String?) -> UsageEvent {
        let timestamp = time(row)
        return UsageEvent(id: id, source: .codex, sessionID: session ?? "", project: project,
                          model: model, provider: provider, timestamp: timestamp, input: usage.uncached,
                          output: usage.output, cacheRead: usage.read, cacheWrite: usage.write,
                          reasoning: usage.reasoning, reportedTotal: usage.total, serviceMode: serviceMode)
    }

    mutating func finish() throws -> [UsageEvent] {
        guard ownsHeader else { throw ImportError.incompatibleFormat }
        flushPending()
        return events.values.map { event in
            var row = event
            if let turnID = eventTurns[row.id], let timing = turnTimings[turnID] {
                row.turnOutputTokens = turnOutputs[turnID]
                row.turnDurationMS = timing.0
                row.turnFirstTokenMS = timing.1
            }
            return row
        }
    }
}
