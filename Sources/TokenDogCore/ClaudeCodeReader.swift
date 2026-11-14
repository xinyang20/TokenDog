import Foundation

/// Only metering, routing and title fields cross the decoding boundary. Message
/// content, tool input and results, prompts and attachments have no keys here.
private struct ClaudeRecord: Decodable {
    struct Present: Decodable { init(from decoder: Decoder) throws {} }
    struct Message: Decodable {
        struct Usage: Decodable {
            struct Creation: Decodable {
                let ephemeral_5m_input_tokens: Int?
                let ephemeral_1h_input_tokens: Int?
            }
            struct Details: Decodable { let thinking_tokens: Int? }
            let input_tokens: Int?
            let output_tokens: Int?
            let cache_read_input_tokens: Int?
            let cache_creation_input_tokens: Int?
            let cache_creation: Creation?
            let output_tokens_details: Details?
            let speed: String?
            let inference_geo: String?
        }
        let id: String?
        let model: String?
        let stop_reason: String?
        let usage: Usage?
    }
    let type: String?
    let sessionId: String?
    let timestamp: String?
    let cwd: String?
    let gitBranch: String?
    let isSidechain: Bool?
    let isMeta: Bool?
    let entrypoint: String?
    let customTitle: String?
    let aiTitle: String?
    let uuid: String?
    let toolUseResult: Present?
    let message: Message?
}

/// Claude Code writes one transcript per session under `projects/<folder>/`. Subagent
/// transcripts live in `<session>/subagents/` and carry the parent session ID.
enum ClaudeCodeReader {
    struct Result {
        var events: [UsageEvent]
        var sessions: [SessionMetadata]
        var activity: HarnessActivity?
    }

    static func read(_ url: URL) throws -> Result {
        try autoreleasepool { try decode(url) }
    }

    private static func decode(_ url: URL) throws -> Result {
        let decoder = JSONDecoder()
        let stem = url.deletingPathExtension().lastPathComponent
        let isSubagent = url.deletingLastPathComponent().lastPathComponent == "subagents"
        // Claude Desktop's third-party inference mode keeps its sessions in a separate data folder.
        let thirdPartyDesktop = url.path.contains("/Library/Application Support/Claude-3p/")
        var events: [String: UsageEvent] = [:]
        var order: [String] = []
        var session: String?
        var directory: String?
        var branch: String?
        var customTitle: String?
        var aiTitle: String?
        var started: Date?
        var updated: Date?
        var activity: HarnessActivity?
        var rows = 0
        try LineStream.read(url) { line, complete in
            guard let row = try? decoder.decode(ClaudeRecord.self, from: line) else {
                if line.allSatisfy({ [9, 13, 32].contains($0) }) { return }
                if complete { return }
                throw ImportError.sourceChanged
            }
            rows += 1
            if let title = row.customTitle?.trimmingCharacters(in: .whitespacesAndNewlines), row.type == "custom-title" {
                customTitle = title.isEmpty ? nil : title
            }
            if let title = row.aiTitle?.trimmingCharacters(in: .whitespacesAndNewlines), row.type == "ai-title", !title.isEmpty {
                aiTitle = title
            }
            guard let type = row.type, ["user", "assistant"].contains(type), let id = row.sessionId, !id.isEmpty else { return }
            let time = CursorReader.date(row.timestamp)
            if session == nil { session = id }
            if let cwd = row.cwd, cwd.hasPrefix("/") { directory = cwd }
            if let value = row.gitBranch, !value.isEmpty { branch = value }
            if let time {
                started = min(started ?? time, time)
                updated = max(updated ?? time, time)
            }
            let sidechain = row.isSidechain == true
            if type == "user" {
                if !sidechain, row.isMeta != true, row.toolUseResult == nil, let time, time >= (activity?.observedAt ?? .distantPast) {
                    activity = HarnessActivity(source: .claude, sessionID: id, observedAt: time, phase: .running)
                }
                return
            }
            guard let message = row.message, let usage = message.usage,
                  let raw = message.model, raw != "<synthetic>" else { return }
            let key = message.id ?? row.uuid ?? ""
            guard !key.isEmpty else { return }
            let input = usage.input_tokens, output = usage.output_tokens
            guard input != nil || output != nil else { return }
            let writes = usage.cache_creation_input_tokens
            var oneHour: Int?
            if let creation = usage.cache_creation, let writes {
                let short = creation.ephemeral_5m_input_tokens ?? 0, long = creation.ephemeral_1h_input_tokens ?? 0
                if short >= 0, long >= 0, short + long == writes { oneHour = long }
            }
            let mode = [usage.speed?.lowercased() == "fast" ? "fast" : nil,
                        usage.inference_geo?.lowercased() == "us" ? "us" : nil].compactMap { $0 }.joined(separator: "+")
            var event = UsageEvent(
                id: key, source: .claude, sessionID: id, project: row.cwd, model: normalizedModel(raw),
                provider: thirdPartyDesktop || row.entrypoint?.lowercased().hasSuffix("-3p") == true ? "third-party" : "anthropic",
                timestamp: time, input: input, output: output, cacheRead: usage.cache_read_input_tokens,
                cacheWrite: writes, reasoning: usage.output_tokens_details?.thinking_tokens,
                contextTokens: sidechain ? nil : promptSize(input, usage.cache_read_input_tokens, writes))
            event.cacheWrite1h = oneHour
            event.serviceMode = mode.isEmpty ? nil : mode
            // A message is logged once per content block. Partial streaming copies and
            // zero placeholders share its ID; the most complete reading is kept.
            if let old = events[key] {
                if rank(event) >= rank(old) { events[key] = event }
            } else {
                events[key] = event
                order.append(key)
            }
            if !sidechain, let time, time >= (activity?.observedAt ?? .distantPast) {
                let ended = message.stop_reason.map { $0 != "tool_use" } ?? false
                activity = HarnessActivity(source: .claude, sessionID: id, observedAt: time, phase: ended ? .ended : .running)
            }
        }
        guard rows > 0 else { return Result(events: [], sessions: [], activity: nil) }
        var sessions: [SessionMetadata] = []
        if !isSubagent, let session, session == stem {
            var resolver = ProjectResolver()
            let identity = resolver.resolve(directory: directory)
            sessions = [SessionMetadata(source: .claude, id: session, title: customTitle ?? aiTitle,
                                        project: identity.key, projectName: identity.name, directory: directory,
                                        startedAt: started, updatedAt: updated, gitOrigin: identity.origin, gitBranch: branch)]
        }
        return Result(events: order.compactMap { events[$0] }, sessions: sessions, activity: activity)
    }

    static func rank(_ event: UsageEvent) -> (Int, Int) {
        (event.output ?? 0, event.total ?? 0)
    }

    private static func promptSize(_ values: Int?...) -> Int? {
        guard let first = values.first, first != nil else { return nil }
        return values.reduce(0) { $0 + ($1 ?? 0) }
    }

    /// Gateways may spell versions with dots or add a context marker; prices use Anthropic IDs.
    static func normalizedModel(_ raw: String) -> String {
        var name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name.lowercased().hasPrefix("claude-") else { return name }
        name = name.lowercased()
        if let marker = name.range(of: #"\[[^\]]*\]$"#, options: .regularExpression) { name.removeSubrange(marker) }
        if let date = name.range(of: #"-\d{8}$"#, options: .regularExpression) { name.removeSubrange(date) }
        return name.replacingOccurrences(of: #"(?<=\d)\.(?=\d)"#, with: "-", options: .regularExpression)
    }
}

extension UsageEvent {
    func reassigned(to session: String, project: String?) -> UsageEvent {
        let copy = UsageEvent(id: id, source: source, sessionID: session, project: project, model: model, provider: provider,
                              timestamp: timestamp, input: input, output: output, cacheRead: cacheRead, cacheWrite: cacheWrite,
                              reasoning: reasoning, reportedTotal: reportedTotal, durationMS: durationMS, firstTokenMS: firstTokenMS,
                              reportedSpeed: reportedSpeed, contextTokens: contextTokens, contextWindow: contextWindow,
                              turnDurationMS: turnDurationMS, turnFirstTokenMS: turnFirstTokenMS, turnOutputTokens: turnOutputTokens,
                              outcome: outcome, factoryCredits: factoryCredits, observationStart: observationStart,
                              observationEnd: observationEnd, cacheWrite1h: cacheWrite1h, serviceMode: serviceMode)
        return copy
    }
}

extension UsageLedger {
    /// A resumed or forked Claude session copies earlier messages under its own ID, sometimes
    /// before the copy was complete. The earliest session keeps each message so session totals
    /// do not move with forks, and the most complete reading of the message is kept.
    func claimClaudeEvents(_ events: [UsageEvent], startedAt: Date?) throws -> [UsageEvent] {
        guard !events.isEmpty else { return events }
        let ids = String(decoding: try JSONEncoder().encode(events.map(\.id)), as: UTF8.self)
        let columns = LedgerProjection.eventColumns.split(separator: ",").map { "e." + $0 }.joined(separator: ",")
        var stored: [String: (event: UsageEvent, started: Double?)] = [:]
        try read {
            let q = try readDB.statement("""
                SELECT \(columns),s.started_at FROM events e
                LEFT JOIN sessions s ON s.source=e.source AND s.id=e.session_id
                WHERE e.source='claude' AND e.id IN (SELECT value FROM json_each(?))
                """, [.text(ids)])
            let startColumn = Int32(LedgerProjection.eventColumns.split(separator: ",").count)
            while try q.next() {
                let event = try LedgerProjection.raw(q)
                stored[event.id] = (event, q.real(startColumn))
            }
        }
        let incoming = startedAt?.timeIntervalSince1970
        return events.map { event in
            guard let (old, started) = stored[event.id] else { return event }
            let reading = ClaudeCodeReader.rank(old) > ClaudeCodeReader.rank(event) ? old : event
            let keepsOwner = old.sessionID == event.sessionID || {
                switch (started, incoming) {
                case let (old?, new?): return old <= new
                case (nil, _?): return false
                default: return true
                }
            }()
            let owner = keepsOwner ? old : event
            return reading.sessionID == owner.sessionID && reading.project == owner.project
                ? reading : reading.reassigned(to: owner.sessionID, project: owner.project)
        }
    }
}
