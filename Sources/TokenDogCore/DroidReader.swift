import Foundation

enum DroidFiles {
    static func id(_ settings: URL) -> String { String(settings.lastPathComponent.dropLast(".settings.json".count)) }

    static func settings(forTranscript file: URL) -> URL? {
        guard file.pathExtension == "jsonl" else { return nil }
        return file.deletingPathExtension().appendingPathExtension("settings.json")
    }

    static func safeFile(_ url: URL, under root: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path.hasPrefix(root.path + "/") && url.resolvingSymlinksInPath().standardizedFileURL.path == path
            && (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    static func transcript(_ file: URL, source: LocalSource) -> URL? {
        let root = source.url.resolvingSymlinksInPath().standardizedFileURL
        let log = file.deletingLastPathComponent().appending(path: id(file) + ".jsonl")
        return safeFile(log, under: root) ? log : nil
    }

    static func indexURLs(for source: LocalSource) -> [URL] {
        let root = source.url.resolvingSymlinksInPath().standardizedFileURL
        return ["sessions-index.json", "cache/session-discovery-index.json"].map { root.appending(path: $0) }
            .filter { safeFile($0, under: root) }
    }

    static func index(for source: LocalSource) -> [String: LogFields] {
        var result: [String: LogFields] = [:]
        for url in indexURLs(for: source) {
            guard let data = try? Data(contentsOf: url), let object = try? JSONSerialization.jsonObject(with: data) as? LogFields else { continue }
            let rows = object["entries"] as? [LogFields] ?? object.field("entries")?.values.compactMap { $0 as? LogFields } ?? []
            for row in rows {
                if let id = row.string("id") ?? row.string("sessionId") {
                    result[id, default: [:]].merge(row) { _, current in current }
                }
            }
        }
        return result
    }
}

struct DroidMeter: Codable, Equatable {
    let counters: [String: Int]
    let credits: Double?

    static let lanes = ["inputTokens", "outputTokens", "cacheReadTokens", "cacheCreationTokens", "thinkingTokens"]
    // Droid's cumulative format has five separate lanes (the same convention as
    // tokscale's Droid parser). Never infer a missing lane or add Factory credits.
    var componentTotal: Int? { Self.sum(Self.lanes.map { counters[$0] }) }
    var total: Int? { counters["totalTokens"] ?? componentTotal }
    static func sum(_ counts: [Int?]) -> Int? {
        var total = 0
        for count in counts {
            guard let count, count >= 0 else { return nil }
            let (sum, overflow) = total.addingReportingOverflow(count)
            guard !overflow else { return nil }
            total = sum
        }
        return total
    }

    func includes(_ previous: DroidMeter) -> Bool {
        previous.counters.allSatisfy { key, value in counters[key].map { $0 >= value } == true }
            && (previous.credits.map { (credits ?? -1) >= $0 } ?? true)
    }

    static func read(_ file: URL) throws -> (settings: LogFields, meter: Self) {
        guard let settings = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? LogFields,
              let usage = settings.field("tokenUsage") else { throw ImportError.incompatibleFormat }
        return try (settings, Self(usage))
    }

    // Compare copies before choosing a baseline so directory traversal order cannot decide a conflict.
    static func conflictingCopies(_ files: [URL]) throws -> Set<URL> {
        var conflicts = Set<URL>()
        for copies in Dictionary(grouping: files, by: DroidFiles.id).values where copies.count > 1 {
            try Task.checkCancellation()
            let readings = copies.compactMap { url -> (Date, Self)? in
                guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      let reading = try? read(url).meter else { return nil }
                return (date, reading)
            }.sorted { $0.0 < $1.0 }
            if zip(readings, readings.dropFirst()).contains(where: { older, newer in
                !newer.1.includes(older.1) || (older.0 == newer.0 && older.1 != newer.1)
            }) { conflicts.formUnion(copies) }
        }
        return conflicts
    }

    init(_ row: LogFields) throws {
        var counts: [String: Int] = [:]
        for key in ["inputTokens", "outputTokens", "cacheReadTokens", "cacheCreationTokens", "thinkingTokens", "totalTokens"] {
            guard row[key] != nil, !(row[key] is NSNull) else { continue }
            guard let count = row.count(key) else { throw ImportError.incompatibleFormat }
            counts[key] = count
        }
        counters = counts
        credits = QuotaDecoder.number(row["factoryCredits"])
        guard credits.map({ $0 >= 0 }) ?? (row["factoryCredits"] == nil || row["factoryCredits"] is NSNull),
              !counts.isEmpty || credits != nil else { throw ImportError.incompatibleFormat }
    }
}

struct DroidObservation {
    let meter: DroidMeter
    let metadata: SessionMetadata
    let measuredAt: Date
    let model: String?
    let hasToolEchoes: Bool
    let configured: String?
    let routed: String?
    let route: String?
    let effort: String?
    /// Each assistant reply that names a model or could have used one, with the time it was logged.
    let replies: [(time: Date?, model: String?)]

    init(file: URL, source: LocalSource, index: [String: LogFields]) throws {
        let input = try DroidMeter.read(file)
        let settings = input.settings
        meter = input.meter
        let id = DroidFiles.id(file)
        guard !id.isEmpty else { throw ImportError.incompatibleFormat }
        let entry = index[id]
        var cwd: String?
        var start = QuotaDecoder.reset(entry?["createdTimeMs"])
        var end = QuotaDecoder.reset(entry?["modifiedTimeMs"] ?? entry?["mtime"])
        var models = Set<String>()
        var unnamed = false
        var sawToolEcho = false
        var replies: [(time: Date?, model: String?)] = []
        if let transcript = DroidFiles.transcript(file, source: source) {
            try LineStream.read(transcript) { bytes, complete in
                guard let row = try? JSONSerialization.jsonObject(with: bytes) as? LogFields else {
                    throw complete ? ImportError.incompatibleFormat : ImportError.sourceChanged
                }
                let time = QuotaDecoder.reset(row["timestamp"])
                if row.string("type") == "session_start" {
                    if let declared = row.string("id"), declared != id { throw ImportError.incompatibleFormat }
                    cwd = row.string("cwd")
                    if let time { start = min(start ?? time, time) }
                }
                if let time { end = max(end ?? time, time) }
                if row.string("type") == "message", let message = row.field("message"), message.string("role") == "assistant" {
                    if let name = message.string("modelId"), name != "auto" {
                        models.insert(name)
                        replies.append((time, name))
                    } else if row.string("id")?.hasPrefix("repl-tool-call:") == true {
                        sawToolEcho = true
                    } else {
                        unnamed = true
                        replies.append((time, nil))
                    }
                }
            }
        }
        configured = settings.string("model")
        routed = settings.field("effectiveFactoryRouterModel")?.string("modelId")
        route = settings.string("providerLock")
        effort = settings.string("reasoningEffort")
        self.replies = replies
        let configured = settings.string("model")
        model = models.count == 1 && !unnamed ? models.first.flatMap { Self.identity($0, configured: configured) } : nil
        hasToolEchoes = sawToolEcho
        let directory = cwd ?? entry?.string("cwd")
        var resolver = ProjectResolver()
        let project = resolver.resolve(directory: directory)
        guard let modified = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { throw ImportError.unreadable }
        measuredAt = modified
        metadata = SessionMetadata(source: .droid, id: id, title: entry?.string("title"),
            project: project.key, projectName: project.name, directory: directory, startedAt: start,
            updatedAt: end ?? modified, model: models.count > 1 ? "多个模型" : model)
    }

    private static func identity(_ observed: String, configured: String?) -> String? {
        guard let configured, configured.lowercased().hasPrefix("custom:"), !observed.lowercased().hasPrefix("custom:") else { return observed }
        // Some replies identify the API model rather than the Factory slot.
        // Keep the custom identity only when the identifiers agree.
        let slot = String(configured.dropFirst(7)).lowercased()
        let underlying = slot.replacingOccurrences(of: #"-[0-9]+$"#, with: "", options: .regularExpression)
        let name = PriceBook.canonicalModel(observed)
        return name == slot || name == underlying ? configured : nil
    }

    /// The model of a delta in a session that switched models: the one model named by every
    /// reply logged after the earlier reading and by this one. Droid saves the meter a few
    /// milliseconds after the reply it counts, so a reply at the lower bound belongs to the
    /// earlier delta. A reply without a time could belong to any delta.
    func model(after lower: Date, through upper: Date) -> String? {
        guard lower < upper, !replies.contains(where: { $0.time == nil }) else { return nil }
        let inside = replies.filter { $0.time.map { $0 > lower && $0 <= upper } == true }
        guard !inside.isEmpty, inside.allSatisfy({ $0.model != nil }) else { return nil }
        let names = Set(inside.compactMap(\.model))
        guard names.count == 1, let observed = names.first else { return nil }
        return Self.identity(observed, configured: configured)
    }
}

struct DroidBaseline: Codable {
    let meter: DroidMeter
    let measuredAt: Date
    let revision: Int
    let accountedTotal: Int?
    let configured: String?
    let routed: String?
    let route: String?
    let effort: String?
}

public struct DroidSessionReading: Sendable {
    public let counters: [String: Int]
    public let credits: Double?
    public let observedAt: Date
    public let configuredModel: String?
    public let routedModel: String?
    public let provider: String?
    public let reasoningEffort: String?
    public let conflict: Bool
    public let unallocatedDayTokens: Int?
}

extension TokenDogService {
    public nonisolated func droidReading(sessionID: String) async throws -> DroidSessionReading? {
        try await queryWorker.perform { ledger in
            try ledger.read {
                let row = try ledger.readDB.statement("""
                    SELECT payload,conflict,(SELECT sum(total) FROM event_facts WHERE source='droid' AND session_id=?
                        AND (observation_start IS NULL OR date(observation_start,'unixepoch','localtime') != date(observation_end,'unixepoch','localtime')))
                    FROM droid_baselines WHERE session_id=?
                    """, [.text(sessionID), .text(sessionID)])
                guard try row.next(), let json = row.text(0) else { return nil }
                let b = try JSONDecoder().decode(DroidBaseline.self, from: Data(json.utf8))
                return DroidSessionReading(counters: b.meter.counters, credits: b.meter.credits, observedAt: b.measuredAt,
                    configuredModel: b.configured, routedModel: b.routed, provider: b.route, reasoningEffort: b.effort,
                    conflict: row.integer(1) == 1, unallocatedDayTokens: row.integer(2))
            }
        }
    }
}

extension UsageLedger {
    // Rebook pre-v11 deltas, not the last session snapshot. Where the source
    // supplied its own total the old ledger already reconciled it; do not add
    // the historical components a second time. Runs inside the schema transaction.
    func repairDroidComponentTotals() throws -> Set<String> {
        let q = try db.prepare("SELECT session_id,payload FROM droid_baselines")
        var baselines = [(String, DroidBaseline)]()
        var changed = Set<String>()
        while try q.next() {
            guard let id = q.text(0), let json = q.text(1) else { throw DatabaseError.invalidLedger }
            let b = try JSONDecoder().decode(DroidBaseline.self, from: Data(json.utf8))
            if b.meter.counters["totalTokens"] != nil {
                // Preserve the original reconciliation, but refresh normalized output/price.
                changed.insert(id)
            } else if b.meter.componentTotal != nil { baselines.append((id, b)) }
        }
        for (id, baseline) in baselines {
            let prefix = id + "/snapshot/"
            let rows = try db.statement("""
                SELECT id,input,output,cache_read,cache_write,reasoning,reported_total FROM events
                WHERE source='droid' AND session_id=? ORDER BY cast(substr(id,?) AS INTEGER)
                """, [.text(id), .integer(prefix.count + 1)])
            var cumulative = [String: Int](), booked = 0
            var updates = [(String, Int)]()
            while try rows.next() {
                guard let eventID = rows.text(0), eventID.hasPrefix(prefix) else { continue }
                for (i, lane) in DroidMeter.lanes.enumerated() {
                    if let delta = rows.integer(Int32(i + 1)) {
                        guard let sum = DroidMeter.sum([cumulative[lane] ?? 0, delta]) else { throw DatabaseError.invalidLedger }
                        cumulative[lane] = sum
                    }
                }
                guard let total = DroidMeter.sum(DroidMeter.lanes.map { cumulative[$0] }) else { continue }
                let delta = total - booked
                if rows.integer(6) != delta { updates.append((eventID, delta)) }
                booked = total
            }
            // Only change sessions whose stored increments reproduce the source baseline.
            guard DroidMeter.lanes.allSatisfy({ cumulative[$0] == baseline.meter.counters[$0] }) else { continue }
            for (eventID, total) in updates {
                try db.run("UPDATE events SET reported_total=? WHERE source='droid' AND id=?", [.integer(total), .text(eventID)])
            }
            if !updates.isEmpty { changed.insert(id) }
            if booked != baseline.accountedTotal {
                try db.run("UPDATE droid_baselines SET payload=json_set(payload,'$.accountedTotal',?) WHERE session_id=?", [.integer(booked), .text(id)])
            }
        }
        return changed
    }

    func markDroidConflict(_ file: URL, fileKey: String) throws {
        try lock.withLock {
            try db.transaction {
                try db.run("UPDATE droid_baselines SET conflict=1 WHERE session_id=?", [.text(DroidFiles.id(file))])
                try db.run("DELETE FROM scan_progress WHERE file_key=?", [.text(fileKey)])
            }
        }
    }

    func ingestDroid(_ observation: DroidObservation, fileKey: String, stamp: String, repairLegacyModels: Bool) throws -> (imported: Int, conflict: Bool) {
        var imported = 0
        var conflict = false
        try lock.withLock {
            try db.transaction {
                let id = observation.metadata.id
                let query = try db.statement("SELECT payload FROM droid_baselines WHERE session_id=?", [.text(id)])
                let saved = try query.next() ? query.text(0) : nil
                let old = try saved.map { try JSONDecoder().decode(DroidBaseline.self, from: Data($0.utf8)) }
                let now = observation.meter
                let before = old?.meter
                var changes = try mergeMetadata([observation.metadata])
                let regressed = before.map { !now.includes($0) } ?? false
                let booked = old?.accountedTotal ?? before?.total ?? 0
                if regressed || (now.total.map { $0 < booked } == true) || (old.map { observation.measuredAt <= $0.measuredAt && now != $0.meter } == true) {
                    try refreshFacts([], changedMetadata: changes, replaced: nil)
                    try db.run("UPDATE droid_baselines SET conflict=1 WHERE session_id=?", [.text(id)])
                    conflict = true
                    return
                }
                let revision = (old?.revision ?? 0) + (before == now ? 0 : 1)
                // Older scans treated tool echoes as unnamed replies. Reconciliation deltas
                // deliberately have no model and no lower bound, even for single-model sessions.
                if repairLegacyModels, old != nil, observation.hasToolEchoes, let model = observation.model {
                    try db.run("""
                        UPDATE events SET model=? WHERE source='droid' AND session_id=? AND model IS NULL
                        AND (id=? OR observation_start IS NOT NULL) AND observation_end<=?
                        AND (input>0 OR output>0 OR cache_read>0 OR cache_write>0 OR reasoning>0
                             OR reported_total>0 OR factory_credits>0)
                        """, [.text(model), .text(id), .text(id + "/snapshot/1"), .real(observation.measuredAt.timeIntervalSince1970)])
                    changes[.droid, default: []].insert(id)
                }
                // Deltas booked before per-interval attribution kept no model when the session
                // switched models. Give each one the model its own interval resolves to.
                if observation.model == nil, observation.replies.contains(where: { $0.model != nil }) {
                    let unattributed = try db.statement("""
                        SELECT id,observation_start,observation_end FROM events WHERE source='droid' AND session_id=? AND model IS NULL
                        AND observation_start IS NOT NULL AND observation_end IS NOT NULL
                        AND (input>0 OR output>0 OR cache_read>0 OR cache_write>0 OR reasoning>0
                             OR reported_total>0 OR factory_credits>0)
                        """, [.text(id)])
                    var resolved: [(String, String)] = []
                    while try unattributed.next() {
                        guard let row = unattributed.text(0), let start = unattributed.real(1), let end = unattributed.real(2),
                              let model = observation.model(after: Date(timeIntervalSince1970: start), through: Date(timeIntervalSince1970: end))
                        else { continue }
                        resolved.append((row, model))
                    }
                    for (row, model) in resolved {
                        try db.run("UPDATE events SET model=? WHERE source='droid' AND id=?", [.text(model), .text(row)])
                    }
                    if !resolved.isEmpty { changes[.droid, default: []].insert(id) }
                }
                var events: [UsageEvent] = []
                if now != before {
                    let expanded = before.map { old in
                        var added = Set(now.counters.keys).subtracting(old.counters.keys)
                        if old.componentTotal != nil && now.componentTotal == now.total { added.remove("totalTokens") }
                        return !added.isEmpty || (old.credits == nil && now.credits != nil)
                    } ?? false
                    let reconciliation = before != nil && before?.total == nil && now.total != nil
                    let start = observation.metadata.startedAt ?? (now.total == 0 ? observation.measuredAt : nil)
                    let lower = expanded || reconciliation ? nil : old?.measuredAt ?? start
                    let bounded = lower.map { $0 <= observation.measuredAt } == true
                    func delta(_ key: String) -> Int? { now.counters[key].map { $0 - (before?.counters[key] ?? 0) } }
                    let model = expanded || reconciliation ? nil : observation.model
                        ?? (bounded ? lower.flatMap { observation.model(after: $0, through: observation.measuredAt) } : nil)
                    var event = UsageEvent(id: id + "/snapshot/" + String(revision), source: .droid, sessionID: id,
                        model: model, provider: observation.route, timestamp: bounded ? observation.measuredAt : nil,
                        input: delta("inputTokens"), output: delta("outputTokens"), cacheRead: delta("cacheReadTokens"),
                        cacheWrite: delta("cacheCreationTokens"), reasoning: delta("thinkingTokens"), reportedTotal: now.total.map { $0 - booked })
                    event.factoryCredits = now.credits.map { $0 - (before?.credits ?? 0) }
                    event.observationStart = bounded ? lower : nil
                    event.observationEnd = observation.measuredAt
                    let bindings = LedgerProjection.bindings(event)
                    let placeholders = Array(repeating: "?", count: bindings.count).joined(separator: ",")
                    try db.run("INSERT INTO events (" + LedgerProjection.eventColumns + ") VALUES (" + placeholders + ")", bindings)
                    events.append(event)
                }
                let baseline = DroidBaseline(meter: now, measuredAt: before == now ? old?.measuredAt ?? observation.measuredAt : observation.measuredAt,
                    revision: revision, accountedTotal: now.total ?? old?.accountedTotal ?? before?.total, configured: observation.configured, routed: observation.routed, route: observation.route, effort: observation.effort)
                let payload = String(decoding: try JSONEncoder().encode(baseline), as: UTF8.self)
                try db.run("INSERT OR REPLACE INTO droid_baselines VALUES(?,?,0)", [.text(id), .text(payload)])
                try refreshFacts(events, changedMetadata: changes, replaced: nil)
                try db.run("INSERT OR REPLACE INTO scan_progress VALUES(?,?,?)", [.text(fileKey), .text("droid"), .text(stamp)])
                imported = events.count
            }
        }
        return (imported, conflict)
    }
}
