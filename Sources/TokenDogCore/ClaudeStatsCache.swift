import Foundation

/// Claude Code's own `stats-cache.json`. It is used only for days whose transcripts are gone:
/// per-day model totals (input plus output) and undated per-model cache totals. It has no
/// sessions, projects or requests, so none are created.
enum ClaudeStatsCache {
    static let fileName = "stats-cache.json"
    static let sessionID = "stats-cache"
    static let idPrefix = "stats:"

    static func read(_ url: URL, coveredDays: Set<String>, calendar: Calendar = .current) throws -> (events: [UsageEvent], session: SessionMetadata?) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attributes[.size] as? Int ?? .max) <= 16_777_216 else { throw ImportError.incompatibleFormat }
        guard let root = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any],
              let days = root["dailyModelTokens"] as? [[String: Any]] else { throw ImportError.incompatibleFormat }
        let totals = root["modelUsage"] as? [String: [String: Any]] ?? [:]
        func count(_ value: Any?) -> Int? {
            QuotaDecoder.number(value).flatMap { $0 >= 0 && $0 <= 1e15 ? Int(exactly: $0.rounded()) : nil }
        }
        var events: [UsageEvent] = []
        var skippedDay = false
        var dates: [Date] = []
        for day in days {
            guard let text = day["date"] as? String, let date = noon(text, calendar: calendar),
                  let models = day["tokensByModel"] as? [String: Any] else { continue }
            // A day with surviving transcripts is already metered per request.
            if coveredDays.contains(text) { skippedDay = true; continue }
            dates.append(date)
            for (raw, value) in models.sorted(by: { $0.key < $1.key }) {
                guard let tokens = count(value), tokens > 0, raw != "<synthetic>" else { continue }
                let usage = totals[raw]
                let input = count(usage?["inputTokens"]), output = count(usage?["outputTokens"])
                // The daily figure is input plus output; the split follows the model's recorded ratio.
                let share = input.flatMap { i in output.flatMap { o in i + o > 0 ? Double(i) / Double(i + o) : nil } }
                let estimatedInput = share.map { Int((Double(tokens) * $0).rounded()) }
                events.append(UsageEvent(id: idPrefix + text + ":" + raw, source: .claude, sessionID: sessionID,
                                         model: ClaudeCodeReader.normalizedModel(raw), provider: "anthropic", timestamp: date,
                                         input: estimatedInput, output: estimatedInput.map { tokens - $0 },
                                         reportedTotal: estimatedInput == nil ? tokens : nil))
            }
        }
        // Cache totals cover every counted day; they are kept only when none overlaps a transcript.
        if !skippedDay {
            for (raw, usage) in totals.sorted(by: { $0.key < $1.key }) where raw != "<synthetic>" {
                let read = count(usage["cacheReadInputTokens"]), write = count(usage["cacheCreationInputTokens"])
                guard (read ?? 0) > 0 || (write ?? 0) > 0 else { continue }
                events.append(UsageEvent(id: idPrefix + "cache:" + raw, source: .claude, sessionID: sessionID,
                                         model: ClaudeCodeReader.normalizedModel(raw), provider: "anthropic",
                                         input: 0, output: 0, cacheRead: read ?? 0, cacheWrite: write ?? 0))
            }
        }
        guard !events.isEmpty else { return ([], nil) }
        return (events, SessionMetadata(source: .claude, id: sessionID, startedAt: dates.min(), updatedAt: dates.max()))
    }

    private static func noon(_ text: String, calendar: Calendar) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
    }
}

extension UsageLedger {
    /// Local calendar days that already have per-request Claude Code records.
    func claudeTranscriptDays() throws -> Set<String> {
        try read {
            let q = try readDB.statement("""
                SELECT DISTINCT date(event_time,'unixepoch','localtime') FROM events
                WHERE source='claude' AND event_time IS NOT NULL AND id NOT GLOB 'stats:*'
                """)
            var days = Set<String>()
            while try q.next() { if let day = q.text(0) { days.insert(day) } }
            return days
        }
    }
}
