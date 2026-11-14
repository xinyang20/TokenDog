import Foundation

enum CursorReader {
    // Keep observations from separate exports available for reconciliation. A
    // raw key includes the lane, file and event id. The ledger replaces that
    // file's raw snapshot atomically when a corrected export is imported.
    private static func part(_ value: String) -> String { Data(value.utf8).base64EncodedString() }
    private static func textPart(_ value: Substring) -> String? {
        Data(base64Encoded: String(value)).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func rawPrefix(for file: URL) -> String {
        (file.pathExtension.lowercased() == "csv" ? "csv:" : "cache:") + part(file.standardizedFileURL.path) + ":"
    }

    static func read(_ file: URL) throws -> [UsageEvent] {
        let rows: [[String: Any]]
        let isCSV = file.pathExtension.lowercased() == "csv"
        if isCSV {
            rows = try csvRows(String(contentsOf: file, encoding: .utf8))
        } else {
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file))
            guard let root = json as? [String: Any], let events = root["usageEventsDisplay"] as? [[String: Any]] else {
                throw ImportError.incompatibleFormat
            }
            rows = events
        }
        let prefix = rawPrefix(for: file)
        var occurrences: [String: Int] = [:]
        var observations: [String: UsageEvent] = [:]
        for row in rows {
            try Task.checkCancellation()
            let date = Self.date(row["timestamp"] ?? row["Date"])
            let rawModel = row.string("model") ?? row.string("Model")
            let model = ["auto", "default"].contains(rawModel?.lowercased() ?? "") ? "Cursor Auto" : rawModel
            let usage = row.field("tokenUsage")
            // Cursor's JSON leaves out counts that are zero: a lane missing from a present
            // tokenUsage is zero, and a call that is not token based has no tokens at all.
            // An exported CSV cell is taken as written.
            let untokenized = !isCSV && usage == nil && row["isTokenBasedCall"] as? Bool == false
            func lane(_ key: String, _ column: String) -> Int? {
                if isCSV { return integer(row[column]) }
                guard let usage else { return untokenized ? 0 : nil }
                return usage[key] == nil ? 0 : integer(usage[key])
            }
            let input = lane("inputTokens", "Input (w/o Cache Write)")
            let output = lane("outputTokens", "Output Tokens")
            let read = lane("cacheReadTokens", "Cache Read")
            let write = lane("cacheWriteTokens", "Input (w/ Cache Write)")
            let total = integer(row["Total Tokens"])
            let session = row.string("conversationId") ?? row.string("Conversation ID")
            let native = nativeID(row)
            let product = (row.string("Product") ?? row.string("product"))?.lowercased()
            let botMarker = ["grok bot", "grokbot", "grok-bot"].contains(product ?? "") ? "bot." : ""
            let fallback: String
            if native == nil {
                let identity = [date.map { String($0.timeIntervalSince1970) } ?? "?", part(session ?? ""), part(model ?? ""),
                                [input,output,read,write,total].map { $0.map(String.init) ?? "?" }.joined(separator: "/")]
                    .joined(separator: "|")
                let ordinal = occurrences[identity, default: 0]
                occurrences[identity] = ordinal + 1
                fallback = part("\(identity)#\(ordinal)")
            } else { fallback = "" }
            let id = prefix + part(native ?? "") + ":" + botMarker + fallback
            let event = UsageEvent(id: id, source: .cursor, sessionID: session ?? "未关联会话/" + id,
                                   model: model, provider: "cursor", timestamp: date, input: input,
                                   output: output, cacheRead: read, cacheWrite: write, reportedTotal: total)
            if evidence(event) >= evidence(observations[id]) { observations[id] = event }
        }
        return Array(observations.values)
    }

    /// A zero reading never displaces a metered one, and an unknown reading displaces neither.
    private static func evidence(_ event: UsageEvent?) -> Int {
        event?.total.map { $0 > 0 ? 2 : 1 } ?? 0
    }

    private static func nativeID(_ row: [String: Any]) -> String? {
        if let id = row.string("usageEventId") ?? row.string("Usage Event ID") { return "usage:" + id }
        return (row.string("requestId") ?? row.string("Request ID")).map { "request:" + $0 }
    }

    struct Reconciliation {
        var events: [UsageEvent] = []
        var pending: [UsageEvent] = []
    }

    private struct Scope {
        let first: Date?
        let last: Date?
        let includesUnknownTime: Bool
        let idless: Bool
        var endExclusive = false

        func couldContain(_ date: Date?) -> Bool {
            guard !includesUnknownTime, let date, let first, let last else { return true }
            return date >= first && (endExclusive ? date < last : date <= last)
        }
    }

    /// A native usage/request id proves duplication across lanes. Without one,
    /// overlapping exports are separate observations; ambiguous rows stay out
    /// of totals. Cache continuity takes priority unless an explicit CSV and
    /// coverage interval were selected by the user.
    static func reconcile(_ rows: [UsageEvent], projects: [String: String] = [:],
                          preferredCSV: URL? = nil, coverage: DateInterval? = nil) -> Reconciliation {
        var output = Reconciliation()
        var batches: [String: [(UsageEvent, String?)]] = [:]
        for event in rows {
            if event.source != .cursor { output.events.append(event); continue }
            let key = event.id.split(separator: ":", omittingEmptySubsequences: false)
            guard key.count == 4, key[0] == "cache" || key[0] == "csv", let native = textPart(key[2]) else {
                // Never infer that older, unscoped records are additional usage.
                output.pending.append(event); continue
            }
            let batch = String(key[0]) + ":" + String(key[1]) + ":"
            batches[batch, default: []].append((event, native.isEmpty ? nil : native))
        }
        let preferredBatch = coverage == nil ? nil : preferredCSV.map(rawPrefix(for:))
        let ordered = batches.keys.sorted { a, b in
            if a == b { return false }
            if a == preferredBatch || b == preferredBatch { return a == preferredBatch }
            return a < b
        }
        var seen: [String: Int] = [:]
        var prior: [Scope] = []
        for batch in ordered {
            guard let observations = batches[batch] else { continue }
            let selected = batch == preferredBatch
            let eligible = observations.filter { row, _ in
                guard selected, let coverage else { return true }
                return row.timestamp.map { $0 >= coverage.start && $0 < coverage.end } ?? false
            }
            if selected && eligible.count < observations.count {
                output.pending += observations.filter { row, _ in
                    guard let coverage, let date = row.timestamp else { return true }
                    return date < coverage.start || date >= coverage.end
                }.map(\.0)
            }
            for (row, native) in eligible {
                if let native, let index = seen[native] {
                    let previous = output.events[index]
                    // A native id proves both observations represent one event.
                    // A known meter and an identified composer may come from
                    // different exports, without adding their counts together.
                    let known = evidence(row) > evidence(previous) ? row : previous
                    let session = previous.sessionID.hasPrefix("未关联会话/") ? row.sessionID : previous.sessionID
                    let bot = CursorActivity.hasBotEvidence(previous) || CursorActivity.hasBotEvidence(row)
                    output.events[index] = mapped(known, session: session, projects: projects, bot: bot)
                    continue
                }
                let blocked = prior.contains { scope in
                    scope.couldContain(row.timestamp) && (native == nil || scope.idless)
                }
                if blocked { output.pending.append(row); continue }
                if let native { seen[native] = output.events.count }
                output.events.append(mapped(row, session: row.sessionID, projects: projects))
            }
            if selected, let coverage {
                prior.append(Scope(first: coverage.start, last: coverage.end,
                                   includesUnknownTime: false, idless: true, endExclusive: true))
            } else if !eligible.isEmpty {
                let dates = eligible.compactMap { $0.0.timestamp }
                // CSVs may round a JSON timestamp down to a whole second.
                let first = dates.min().map { Date(timeIntervalSince1970: floor($0.timeIntervalSince1970)) }
                let end = dates.max().map { Date(timeIntervalSince1970: floor($0.timeIntervalSince1970) + 1) }
                prior.append(Scope(first: first, last: end, includesUnknownTime: dates.count != eligible.count,
                                   idless: eligible.contains { $0.1 == nil }, endExclusive: true))
            }
        }
        return output
    }

    private static func mapped(_ row: UsageEvent, session: String, projects: [String: String], bot: Bool = false) -> UsageEvent {
        let project = projects[session] ?? row.project
        var id = row.id
        if bot, !CursorActivity.hasBotEvidence(row), let end = id.lastIndex(of: ":") {
            id.insert(contentsOf: "bot.", at: id.index(after: end))
        }
        if id == row.id && session == row.sessionID && project == row.project { return row }
        return UsageEvent(id: id, source: row.source, sessionID: session, project: project, model: row.model,
                          provider: row.provider, timestamp: row.timestamp, input: row.input, output: row.output,
                          cacheRead: row.cacheRead, cacheWrite: row.cacheWrite, reasoning: row.reasoning,
                          reportedTotal: row.reportedTotal, durationMS: row.durationMS, firstTokenMS: row.firstTokenMS,
                          reportedSpeed: row.reportedSpeed)
    }

    static func date(_ value: Any?) -> Date? {
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite, number.doubleValue > 0 else { return nil }
            return Date(timeIntervalSince1970: number.doubleValue / 1000)
        }
        guard let text = value as? String else { return nil }
        if let number = Double(text), number.isFinite, number > 0 { return Date(timeIntervalSince1970: number / 1000) }
        return (try? Date(text, strategy: .iso8601.time(includingFractionalSeconds: true)))
            ?? (try? Date(text, strategy: .iso8601))
    }

    private static func integer(_ raw: Any?) -> Int? {
        let text: String
        if let string = raw as? String { text = string.trimmingCharacters(in: .whitespacesAndNewlines) }
        else if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { text = number.stringValue }
        else { return nil }
        if let count = Int(text), count >= 0 { return count }
        guard let number = Double(text), number.isFinite, number >= 0 else { return nil }
        return Int(exactly: number)
    }

    /// Cursor exports can contain quoted commas, doubled quotes, a BOM and CRLF.
    private static func csvRows(_ text: String) throws -> [[String: Any]] {
        var rows: [[String]] = [], fields: [String] = [], field = "", quoted = false
        let chars = Array(text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars)
        var index = 0
        while index < chars.count {
            let c = chars[index]
            if c == "\"" {
                if quoted, index + 1 < chars.count, chars[index+1] == "\"" { field.append("\""); index += 1 }
                else { quoted.toggle() }
            } else if !quoted, c == "," { fields.append(field); field = "" }
            else if !quoted, c == "\n" { fields.append(field); rows.append(fields); field = ""; fields = [] }
            else { field.unicodeScalars.append(c) }
            index += 1
        }
        guard !quoted else { throw ImportError.incompatibleFormat }
        if !fields.isEmpty || !field.isEmpty { rows.append(fields + [field]) }
        guard let first = rows.first else { throw ImportError.incompatibleFormat }
        let headers = first.map { $0.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{FEFF}"))) }
        let hasUsageColumns = headers.contains("Total Tokens") || headers.contains("Output Tokens")
        let unifiedExport = headers.contains("Product") && (headers.contains("Type") || headers.contains("Kind")) && headers.contains("Cost")
        guard Set(headers).count == headers.count, headers.contains("Date"), headers.contains("Model"),
              hasUsageColumns || unifiedExport else { throw ImportError.incompatibleFormat }
        return try rows.dropFirst().filter { $0 != [""] }.map { row in
            guard row.count == headers.count else { throw ImportError.incompatibleFormat }
            return Dictionary(uniqueKeysWithValues: zip(headers, row))
        }
    }
}

/// A product label classifies where the activity occurred, never which model
/// ran or which allowance paid for it. A confirmed session carries all its rows.
public enum CursorActivity {
    public static func grokBotSessions(in events: [UsageEvent]) -> Set<String> {
        Set(events.lazy.filter(hasBotEvidence).map(\.sessionID))
    }

    fileprivate static func hasBotEvidence(_ event: UsageEvent) -> Bool {
        guard event.source == .cursor else { return false }
        let prefix = "sand-subagent-"
        if event.sessionID.hasPrefix(prefix) && event.sessionID.count > prefix.count { return true }
        if event.id.split(separator: ":", omittingEmptySubsequences: false).last?.hasPrefix("bot.") == true { return true }
        guard event.model?.lowercased().hasPrefix("grok-bot-") == true else { return false }
        return [event.reportedTotal, event.input, event.output, event.cacheRead, event.cacheWrite].contains { ($0 ?? 0) > 0 }
    }
}
