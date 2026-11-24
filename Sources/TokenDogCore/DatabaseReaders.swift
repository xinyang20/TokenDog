import Foundation

public enum DatabaseReaders {
    public static func read(_ url: URL, source: SourceKind) throws -> [UsageEvent] {
        try SQLiteSourceSnapshot.read(url) { db in
            try read(db, source:source)
        }
    }

    static func read(_ db: SQLiteConnection, source: SourceKind) throws -> [UsageEvent] {
        switch source {
        case .devinCLI: try devin(db)
        case .openCode: try openCode(db)
        case .zcode: try zcode(db)
        default: throw DatabaseError.incompatibleSource
        }
    }

    private static func devin(_ db: SQLiteConnection) throws -> [UsageEvent] {
        let nodes = try db.columns(in: "message_nodes")
        guard nodes.isSuperset(of: ["session_id", "chat_message"]) else { throw DatabaseError.incompatibleSource }
        let sessions = try db.columns(in: "sessions")
        let join = sessions.contains("id") ? "LEFT JOIN sessions s ON s.id=m.session_id" : ""
        let row = nodes.contains("row_id") ? "m.row_id" : "m.rowid"
        let project = !join.isEmpty && sessions.contains("working_directory") ? "s.working_directory" : "NULL"
        let sessionModel = !join.isEmpty && sessions.contains("model") ? "s.model" : "NULL"
        let created = nodes.contains("created_at") ? "m.created_at" : "NULL"
        let branches = try DevinBranches.supported(db)
        let owner = branches ? "coalesce(owned.branch,m.session_id)" : "m.session_id"
        let query = try db.prepare("""
            \(branches ? DevinBranches.ownership : "")
            SELECT m.session_id, \(row), json_extract(m.chat_message,'$.metadata.request_id'), \(project),
                   coalesce(nullif(json_extract(m.chat_message,'$.metadata.generation_model'),''), \(sessionModel)),
                   \(created), json_extract(m.chat_message,'$.metadata.metrics.input_tokens'),
                   json_extract(m.chat_message,'$.metadata.metrics.output_tokens'),
                   json_extract(m.chat_message,'$.metadata.metrics.cache_read_tokens'),
                   json_extract(m.chat_message,'$.metadata.metrics.cache_creation_tokens'),
                   json_extract(m.chat_message,'$.metadata.metrics.total_time_ms'),
                   json_extract(m.chat_message,'$.metadata.metrics.ttft_ms'),
                   json_extract(m.chat_message,'$.metadata.metrics.tokens_per_sec'),
                   json_extract(m.chat_message,'$.metadata.num_tokens'),
                   json_extract(m.chat_message,'$.metadata.metrics.context_input_tokens'), \(owner)
            FROM message_nodes m \(join) \(branches ? DevinBranches.join : "") WHERE json_valid(m.chat_message)
                AND json_extract(m.chat_message,'$.role')='assistant' ORDER BY \(row)
            """)
        var events: [String: UsageEvent] = [:]
        while try query.next() {
            try Task.checkCancellation()
            guard let session = nonempty(query.text(0)), let native = nonempty(query.text(1)) else { continue }
            let input = count(query, 6), output = count(query, 7)
            var read = count(query, 8), write = count(query, 9)
            // Devin writes null for a cache lane the provider did not report. Wherever the
            // independent context count exists, it equals the lanes with those nulls at zero.
            if input != nil, output != nil { (read, write) = (read ?? 0, write ?? 0) }
            let fallbackOutput = (input == nil && output == nil && read == nil && write == nil) ? count(query, 13) : nil
            guard input != nil || output != nil || read != nil || write != nil || fallbackOutput != nil else { continue }
            let request = nonempty(query.text(2)).map { "request:" + $0 } ?? "row:" + native
            let id = "\(session.utf8.count):\(session):\(request)"
            let duration = positive(query.real(10))
            let timestamp = query.real(5).map { Date(timeIntervalSince1970: $0 - (duration ?? 0) / 1000) }
            let event = UsageEvent(id: id, source: .devinCLI, sessionID: query.text(15) ?? session,
                project: nonempty(query.text(3)), model: nonempty(query.text(4)), provider: "devin",
                timestamp: timestamp, input: input, output: output ?? fallbackOutput, cacheRead: read, cacheWrite: write,
                durationMS: duration, firstTokenMS: query.real(11).flatMap { $0 >= 0 ? $0 : nil }, reportedSpeed: positive(query.real(12)),
                contextTokens: count(query, 14))
            if events[id]?.total == nil || event.total != nil { events[id] = event }
        }
        return Array(events.values)
    }

    private static func openCode(_ db: SQLiteConnection) throws -> [UsageEvent] {
        var events: [String: UsageEvent] = [:]
        var recognized = false
        // Migrated stores may provide both shapes. Current records replace the
        // same native message; old-only compaction and subtask rows survive.
        for table in ["message", "session_message"] {
            let columns = try db.columns(in: table)
            guard !columns.isEmpty else { continue }
            let isCurrent = table == "session_message"
            guard columns.isSuperset(of: ["id", "session_id", "data"]),
                  !isCurrent || columns.contains("type") else { throw DatabaseError.incompatibleSource }
            recognized = true
            var joins: [String] = []
            var directories = ["json_extract(m.data,'$.path.root')"]
            for sessionTable in (isCurrent ? ["session_v2", "session"] : ["session"]) {
                let meta = try db.columns(in: sessionTable)
                if meta.isSuperset(of: ["id", "directory"]) {
                    joins.append("LEFT JOIN \(sessionTable) ON \(sessionTable).id=m.session_id")
                    directories.append("\(sessionTable).directory")
                }
            }
            directories.append("NULL")
            let role = isCurrent ? "m.type='assistant'" : "json_extract(m.data,'$.role')='assistant'"
            let query = try db.prepare("""
                SELECT coalesce(nullif(json_extract(m.data,'$.id'),''),m.id), m.session_id,
                       coalesce(\(directories.joined(separator: ","))),
                       coalesce(json_extract(m.data,'$.modelID'), json_extract(m.data,'$.model.id')),
                       coalesce(json_extract(m.data,'$.providerID'), json_extract(m.data,'$.model.providerID')),
                       json_extract(m.data,'$.time.created'), json_extract(m.data,'$.time.completed'),
                       json_extract(m.data,'$.tokens.input'), json_extract(m.data,'$.tokens.output'),
                       json_extract(m.data,'$.tokens.cache.read'), json_extract(m.data,'$.tokens.cache.write'),
                       json_extract(m.data,'$.tokens.reasoning'), json_extract(m.data,'$.tokens.total'),
                       CASE WHEN json_extract(m.data,'$.error.name') IN ('MessageAbortedError','AbortError') THEN 'cancelled'
                            WHEN json_type(m.data,'$.error')='object' THEN 'failed'
                            WHEN json_extract(m.data,'$.finish') IN ('stop','tool-calls','length') THEN 'completed' END
                FROM \(table) m \(joins.joined(separator: " ")) WHERE json_valid(m.data) AND \(role)
                       AND json_type(m.data,'$.tokens')='object' ORDER BY m.id
                """)
            while try query.next() {
                try Task.checkCancellation()
                guard let id = nonempty(query.text(0)), let session = nonempty(query.text(1)) else { continue }
                let start = query.real(5)
                let duration = start.flatMap { begin in query.real(6).flatMap { positive($0 - begin) } }
                let reportedOutput = count(query, 8), reasoning = count(query, 11)
                // OpenCode stores reasoning in addition to text output.
                let inclusiveOutput = reportedOutput.flatMap { add($0, reasoning ?? 0) }
                events[id] = UsageEvent(id: id, source: .openCode, sessionID: session, project: nonempty(query.text(2)),
                    model: nonempty(query.text(3)), provider: nonempty(query.text(4)), timestamp: millisDate(start),
                    input: count(query, 7), output: inclusiveOutput, cacheRead: count(query, 9), cacheWrite: count(query, 10),
                    reasoning: reasoning, reportedTotal: count(query, 12), durationMS: duration, outcome: RequestOutcome.reported(query.text(13)))
            }
        }
        guard recognized else { throw DatabaseError.incompatibleSource }
        return Array(events.values)
    }

    private static func zcode(_ db: SQLiteConnection) throws -> [UsageEvent] {
        let usage = try db.columns(in: "model_usage")
        guard usage.isSuperset(of: ["id", "session_id", "input_tokens", "output_tokens"]) else { throw DatabaseError.incompatibleSource }
        let session = try db.columns(in: "session")
        let join = session.contains("id") ? "LEFT JOIN session s ON s.id=m.session_id" : ""
        let dirs = ["directory", "path"].filter { !join.isEmpty && session.contains($0) }.map { "nullif(s.\($0),'')" }
        let project = dirs.isEmpty ? "NULL" : "coalesce(" + (dirs + ["NULL"]).joined(separator: ",") + ")"
        let columns = ["model_id","provider_id","started_at","completed_at","duration_ms","time_to_first_token_ms",
                       "input_tokens","output_tokens","cache_read_input_tokens","cache_creation_input_tokens",
                       "reasoning_tokens","provider_total_tokens","computed_total_tokens","status","cancelled_by_user"]
        let fields = columns.map { usage.contains($0) ? "m." + $0 : "NULL" }
        let query = try db.prepare("""
            SELECT m.id,m.session_id,\(project),\(fields.joined(separator: ","))
            FROM model_usage m \(join) ORDER BY m.id
            """)
        var events: [UsageEvent] = []
        while try query.next() {
            try Task.checkCancellation()
            guard let id = nonempty(query.text(0)) else { continue }
            let session = nonempty(query.text(1)) ?? "未关联会话/" + id
            let rawInput = count(query, 9), rawOutput = count(query, 10)
            let read = count(query, 11), write = count(query, 12), reasoning = count(query, 13)
            let total = count(query, 14) ?? count(query, 15)
            let rawSum = rawInput.flatMap { input in rawOutput.flatMap { add(input, $0) } }
            let cache = add(read ?? 0, write ?? 0)
            let exclusiveTotal = rawSum.flatMap { s in cache.flatMap { add(s,$0) } }.flatMap { add($0,reasoning ?? 0) }
            let exclusive = total != nil && total != rawSum && total == exclusiveTotal
            let input: Int? = exclusive ? rawInput : rawInput.flatMap { i in cache.flatMap { i >= $0 ? i - $0 : nil } }
            let output = exclusive ? rawOutput.flatMap { add($0,reasoning ?? 0) } : rawOutput
            let duration = positive(query.real(7))
            let start = query.real(5) ?? query.real(6).map { $0 - (duration ?? 0) }
            events.append(UsageEvent(id: id, source: .zcode, sessionID: session, project: nonempty(query.text(2)),
                model: nonempty(query.text(3)), provider: nonempty(query.text(4)), timestamp: millisDate(start),
                input: input, output: output, cacheRead: read, cacheWrite: write, reasoning: reasoning,
                reportedTotal: total, durationMS: duration, firstTokenMS: query.real(8).flatMap { $0 >= 0 ? $0 : nil },
                outcome: query.integer(17) == 1 ? .cancelled : RequestOutcome.reported(query.text(16))))
        }
        return events
    }

    private static func count(_ query: SQLiteStatement, _ index: Int32) -> Int? {
        query.integer(index).flatMap { $0 >= 0 ? $0 : nil }
    }

    private static func add(_ left: Int, _ right: Int) -> Int? {
        let (sum, overflow) = left.addingReportingOverflow(right)
        return overflow ? nil : sum
    }

    private static func nonempty(_ string: String?) -> String? {
        guard let value = string?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func millisDate(_ number: Double?) -> Date? {
        number.map { Date(timeIntervalSince1970: $0 / 1000) }
    }

    private static func positive(_ number: Double?) -> Double? {
        number.flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
    }
}
