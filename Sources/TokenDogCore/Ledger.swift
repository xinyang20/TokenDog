import Foundation
import SQLite3

public final class UsageLedger: @unchecked Sendable {
    let db: SQLiteConnection
    let lock = NSLock()
    let readDB: SQLiteConnection
    private let readLock = NSLock()
    static let schemaVersion = 16

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        db = try SQLiteConnection(url, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        try db.execute("PRAGMA busy_timeout=5000")
        let saved = try db.userVersion()
        guard saved <= Self.schemaVersion else { throw LedgerOpenIssue.savedByNewerVersion }
        if saved > 0, saved < Self.schemaVersion { try LedgerBackup.save(db, version: saved, beside: url) }
        try db.execute("PRAGMA journal_mode=WAL")
        readDB = try SQLiteConnection(url, flags: SQLITE_OPEN_READONLY)
        try readDB.registerMoneyAggregate()
        try readDB.registerModelFamily()
        try readDB.registerCodexReviewModel()
        try readDB.execute("PRAGMA query_only=ON")
        try db.transaction {
            let value = try db.userVersion()
            guard value <= Self.schemaVersion else { throw LedgerOpenIssue.savedByNewerVersion }
            if value == 0 {
                try db.execute("""
                    CREATE TABLE events (
                        source TEXT NOT NULL, id TEXT NOT NULL, session_id TEXT NOT NULL,
                        project TEXT, model TEXT, provider TEXT, event_time REAL,
                        input INTEGER, output INTEGER, cache_read INTEGER, cache_write INTEGER,
                        reasoning INTEGER, reported_total INTEGER, duration_ms REAL,
                        first_token_ms REAL, reported_speed REAL, PRIMARY KEY (source, id)
                    ) WITHOUT ROWID;
                    CREATE INDEX events_by_time ON events(event_time);
                    CREATE TABLE scan_progress (
                        file_key TEXT PRIMARY KEY, source TEXT NOT NULL, stamp TEXT NOT NULL
                    ) WITHOUT ROWID;
                    PRAGMA user_version=1;
                    """)
            }
            if value < 2 {
                try db.execute("""
                    CREATE TABLE codex_quota_windows (
                        limit_id TEXT NOT NULL, slot TEXT NOT NULL, observed_at REAL NOT NULL,
                        snapshot TEXT NOT NULL, PRIMARY KEY (limit_id,slot,observed_at)
                    ) WITHOUT ROWID;
                    PRAGMA user_version=2;
                    """)
            }
            try LedgerProjection.install(db, upgrading: value < 3)
            if value < 15, try !db.columns(in: "sessions").contains("project_root") {
                try db.execute("ALTER TABLE sessions ADD COLUMN project_root TEXT")
            }
            if value < 16 {
                for table in ["events", "event_facts"] where try !db.columns(in: table).contains("codex_credits") {
                    try db.execute("ALTER TABLE \(table) ADD COLUMN codex_credits INTEGER")
                }
            }
            if value < 13 {
                for table in ["events", "event_facts"] {
                    let existing = try db.columns(in: table)
                    if !existing.contains("cache_write_1h") { try db.execute("ALTER TABLE \(table) ADD COLUMN cache_write_1h INTEGER") }
                    if !existing.contains("service_mode") { try db.execute("ALTER TABLE \(table) ADD COLUMN service_mode TEXT") }
                }
            }
            if value < 7 {
                for table in ["events", "event_facts"] {
                    let existing = try db.columns(in: table)
                    if !existing.contains("outcome") { try db.execute("ALTER TABLE \(table) ADD COLUMN outcome TEXT") }
                    for column in ["context_tokens", "context_window", "turn_duration_ms", "turn_first_token_ms", "turn_output_tokens"] where !existing.contains(column) {
                        try db.execute("ALTER TABLE \(table) ADD COLUMN \(column) INTEGER")
                    }
                }
                try db.execute("CREATE INDEX IF NOT EXISTS facts_by_time ON event_facts(event_time DESC,source,id DESC)")
            }
            if value < 8 {
                for table in ["events", "event_facts"] {
                    let existing = try db.columns(in: table)
                    for column in ["factory_credits", "observation_start", "observation_end"] where !existing.contains(column) {
                        try db.execute("ALTER TABLE \(table) ADD COLUMN \(column) REAL")
                    }
                }
                let hourlyColumns = try db.columns(in: "hourly")
                for column in ["fsc_sum", "fsc_count"] where !hourlyColumns.contains(column) {
                    try db.execute("ALTER TABLE hourly ADD COLUMN \(column) NUMERIC NOT NULL DEFAULT 0")
                }
                try db.execute("CREATE INDEX IF NOT EXISTS droid_facts_time ON event_facts(event_time,observation_start) WHERE source='droid'")
                try db.execute("CREATE TABLE IF NOT EXISTS droid_baselines(session_id TEXT PRIMARY KEY, payload TEXT NOT NULL, conflict INTEGER NOT NULL) WITHOUT ROWID")
            }
            if value < 10 {
                if try !db.columns(in: "event_facts").contains("price_tier") {
                    try db.execute("ALTER TABLE event_facts ADD COLUMN price_tier TEXT NOT NULL DEFAULT ''")
                }
                let virtuals = try db.prepare("SELECT 1 FROM pragma_table_xinfo('event_facts') WHERE name='rate_provider'")
                let alreadyMigrated = try virtuals.next()
                if alreadyMigrated { _ = try virtuals.next() }
                if !alreadyMigrated {
                    try db.execute("ALTER TABLE event_facts ADD COLUMN rate_provider TEXT GENERATED ALWAYS AS (coalesce(provider,'')) VIRTUAL")
                    // A quarter-hour subgroup retains each modern local month boundary inside a UTC hour.
                    try db.execute("ALTER TABLE event_facts ADD COLUMN quarter INTEGER GENERATED ALWAYS AS (coalesce(CAST(event_time / 900 AS INTEGER) % 4,0)) VIRTUAL")
                }
                try db.execute("""
                    DROP TABLE hourly;
                    CREATE TABLE hourly (source TEXT NOT NULL,session_id TEXT NOT NULL,hour INTEGER NOT NULL,
                        project_key TEXT NOT NULL,display_name TEXT NOT NULL,model_key TEXT NOT NULL,channel TEXT NOT NULL,
                        bot INTEGER NOT NULL,price_reason TEXT NOT NULL,price_tier TEXT NOT NULL,rate_provider TEXT NOT NULL,quarter INTEGER NOT NULL,
                        \(LedgerProjection.metrics.map { $0.0 + " NUMERIC NOT NULL" }.joined(separator: ",")), first_at REAL,last_at REAL,
                        PRIMARY KEY(\(LedgerProjection.dimensions))) WITHOUT ROWID;
                    CREATE INDEX hourly_time ON hourly(hour);
                    CREATE INDEX hourly_project ON hourly(project_key,hour);
                    CREATE INDEX hourly_model ON hourly(model_key,hour);
                    CREATE TABLE IF NOT EXISTS monthly_fx (month TEXT PRIMARY KEY,payload TEXT NOT NULL) WITHOUT ROWID;
                    """)
            }
            if value < 12 { try migrateValuationStorage() }
            let repairedDroid = value < 11 ? try repairDroidComponentTotals() : []
            let catalog = PriceBook.updates.snapshot()
            let stored = try LedgerProjection.setting(db, "catalog", String.self)
            let storedRules = stored?.components(separatedBy: "/").first
            let incremental = PriceBook.rulesVersion == "2026.12.r5.9"
            let needsEarlierEstimates = incremental && ["2026.11.r5.1", "2026.11.r5.2", "2026.11.r5.3", "2026.11.r5.4", "2026.11.r5.5",
                                                        "2026.11.r5.6", "2026.11.r5.7", "2026.11.r5.8"].contains(storedRules)
            let migrateZCodeGo = incremental && ["2026.11.r5.1", "2026.11.r5.2", "2026.11.r5.3"].contains(storedRules)
            if value < 10 || (storedRules != PriceBook.rulesVersion && !needsEarlierEstimates) {
                try rebuildAllFacts()
            } else {
                if needsEarlierEstimates { try repriceUnpricedFacts() }
                if migrateZCodeGo {
                    // Some records already have a generic estimate. Rebuild both the channel
                    // and the amount from the original event, keeping its (source, id) key.
                    let writer = try FactWriter(db)
                    try streamRows("WHERE source='zcode' AND provider LIKE 'opencode-go%'", []) { event in
                        if event.billingChannelCode == "opencode_go" { try writer.write(event) }
                    }
                    try LedgerProjection.flush(db)
                }
                if !repairedDroid.isEmpty { try refreshFacts([], changedMetadata: [.droid: repairedDroid], replaced: nil) }
                let bundled = try LedgerProjection.setting(db, "officialRows", [String: [PriceRow]].self)
                if stored != PriceBook.rulesVersion + "/" + catalog.version || (bundled != nil && bundled != catalog.official) {
                    if try bundled == nil || LedgerProjection.setting(db, "priceRows", [String: [PriceRow]].self) == nil {
                        try rebuildAllFacts()
                    } else { try applyCatalog(catalog) }
                } else if bundled == nil {
                    try catalog.save(to: db)
                }
            }
            if value < 4 {
                let columns = try db.prepare("SELECT 1 FROM pragma_table_info('codex_quota_windows') WHERE name='source_root'")
                if try !columns.next() {
                    try db.execute("""
                        ALTER TABLE codex_quota_windows RENAME TO unscoped_codex_windows;
                        CREATE TABLE codex_quota_windows (
                            source_root TEXT NOT NULL, limit_id TEXT NOT NULL, slot TEXT NOT NULL, observed_at REAL NOT NULL,
                            snapshot TEXT NOT NULL, PRIMARY KEY (source_root,limit_id,slot,observed_at)
                        ) WITHOUT ROWID;
                        INSERT INTO codex_quota_windows SELECT '',limit_id,slot,observed_at,snapshot FROM unscoped_codex_windows;
                        DROP TABLE unscoped_codex_windows;
                        """)
                }
                try db.execute("PRAGMA user_version=4")
            }
            if value < 5 {
                try db.execute("""
                    CREATE TABLE IF NOT EXISTS codex_quota_packets (
                        source_root TEXT NOT NULL, file_key TEXT NOT NULL, observed_at REAL NOT NULL, packet TEXT NOT NULL,
                        PRIMARY KEY (source_root,file_key)) WITHOUT ROWID;
                    CREATE INDEX IF NOT EXISTS codex_latest_packet ON codex_quota_packets(source_root,observed_at DESC,file_key DESC);
                    PRAGMA user_version=5;
                    """)
            }
            if value < 14 {
                // Repair raw metering as well as the projection so that a repeated CLI/IDE
                // import compares equal to the same generation returned by the new reader.
                let omitted = "source='antigravity' AND id GLOB 'antigravity/*' AND cache_read IS NULL AND (input IS NOT NULL OR output IS NOT NULL)"
                let writer = try FactWriter(db)
                let repaired = try db.prepare("UPDATE events SET cache_read=0 WHERE " + omitted + " RETURNING " + LedgerProjection.eventColumns)
                while try repaired.next() { try writer.write(LedgerProjection.raw(repaired)) }
                try LedgerProjection.flush(db)
                try db.execute("PRAGMA user_version=14")
                if value > 0 && value < 12 { try LedgerProjection.save(db, "compactAfterMigration", true) }
            }
            if value < 15 {
                if value > 0 { try migrateProjectPaths() }
            }
            if value < Self.schemaVersion { try db.execute("PRAGMA user_version=\(Self.schemaVersion)") }
        }
        if try LedgerProjection.setting(db, "compactAfterMigration", Bool.self) == true {
            try db.execute("VACUUM")
            try db.run("DELETE FROM query_settings WHERE key=?", [.text("compactAfterMigration")])
        }
    }

    func read<T>(_ action: () throws -> T) throws -> T {
        try readLock.withLock {
            try readDB.execute("BEGIN")
            defer { try? readDB.execute("ROLLBACK") }
            return try action()
        }
    }

    public func upsert(_ events: [UsageEvent]) throws {
        _ = try write(events, progress: nil)
    }

    @discardableResult public func upsert(_ events: [UsageEvent], fileKey: String, stamp: String, quotas: [CodexQuotaWindow] = [], sessions: [SessionMetadata] = [], sourceRoot: URL? = nil, latestCodex: CodexLocalQuotaSnapshot? = nil) throws -> [UsageEvent] {
        guard let separator = fileKey.firstIndex(of: ":"),
              let source = SourceKind(rawValue: String(fileKey[..<separator])),
              events.allSatisfy({ $0.source == source }), sessions.allSatisfy({ $0.source == source }), (quotas.isEmpty && latestCodex == nil) || source == .codex else {
            throw DatabaseError.invalidLedger
        }
        return try write(events, progress: (fileKey, source, stamp), quotas: quotas, sessions: sessions, sourceRoot: sourceRoot, latestCodex:latestCodex)
    }

    private func write(_ events: [UsageEvent], progress: (String, SourceKind, String)?, quotas: [CodexQuotaWindow] = [], sessions: [SessionMetadata] = [], sourceRoot: URL? = nil, latestCodex: CodexLocalQuotaSnapshot? = nil) throws -> [UsageEvent] {
        try lock.withLock {
            var accepted = progress?.1 == .antigravity ? [] : events
            try db.transaction {
                if let (key, source, _) = progress, source == .cursor {
                    let path = String(key.dropFirst(source.rawValue.count + 1))
                    let prefix = CursorReader.rawPrefix(for: URL(fileURLWithPath: path))
                    guard events.allSatisfy({ $0.id.hasPrefix(prefix) }) else { throw DatabaseError.invalidLedger }
                    // Only a successful import replaces the old snapshot. A
                    // missing file or failed parse never reaches this transaction.
                    let prune = try db.prepare("DELETE FROM events WHERE source=? AND id GLOB ?")
                    try prune.bind(.text(source.rawValue), at: 1)
                    try prune.bind(.text(prefix + "*"), at: 2)
                    _ = try prune.next()
                }
                let statement = try db.prepare("""
                    INSERT OR REPLACE INTO events (\(LedgerProjection.eventColumns))
                    VALUES (\(Array(repeating: "?", count: LedgerProjection.eventColumns.split(separator: ",").count).joined(separator: ",")))
                    """)
                let prior = progress?.1 == .antigravity ? try db.prepare("SELECT \(LedgerProjection.eventColumns) FROM events WHERE source='antigravity' AND id=?") : nil
                for var event in events {
                    try Task.checkCancellation()
                    if let prior {
                        try prior.bind(.text(event.id), at: 1)
                        if try prior.next() {
                            var stored = try LedgerProjection.raw(prior)
                            let before = stored
                            // CLI and IDE can hold the same generation with different optional timing coverage.
                            for key in [\UsageEvent.durationMS, \.firstTokenMS] {
                                event[keyPath: key] = event[keyPath: key] ?? stored[keyPath: key]
                                stored[keyPath: key] = stored[keyPath: key] ?? event[keyPath: key]
                            }
                            for key in [\UsageEvent.contextTokens, \.contextWindow] {
                                event[keyPath: key] = event[keyPath: key] ?? stored[keyPath: key]
                                stored[keyPath: key] = stored[keyPath: key] ?? event[keyPath: key]
                            }
                            if stored.input == nil && event.input == 0 { stored.input = 0 }
                            guard stored == event else { throw ImportError.incompatibleFormat }
                            if before == event { try prior.reset(); continue }
                        }
                        try prior.reset()
                        accepted.append(event)
                    }
                    guard !event.id.isEmpty, !event.sessionID.isEmpty else { throw DatabaseError.invalidLedger }
                    try statement.bind(LedgerProjection.bindings(event))
                    _ = try statement.next()
                    try statement.reset()
                }
                let changedMetadata = try mergeMetadata(sessions)
                try refreshFacts(accepted, changedMetadata: changedMetadata, replaced: progress?.1)
                if !quotas.isEmpty {
                    let insert = try db.prepare("INSERT OR REPLACE INTO codex_quota_windows(limit_id,slot,observed_at,snapshot,source_root) VALUES(?,?,?,?,?)")
                    let encoder = JSONEncoder()
                    let root = sourceRoot?.resolvingSymlinksInPath().standardizedFileURL.path ?? ""
                    for window in quotas {
                        try Task.checkCancellation()
                        try insert.bind(.text(window.limitID), at: 1)
                        try insert.bind(.text(window.slot), at: 2)
                        try insert.bind(.real(window.observedAt.timeIntervalSince1970), at: 3)
                        try insert.bind(.text(String(decoding: encoder.encode(window), as: UTF8.self)), at: 4)
                        try insert.bind(.text(root), at: 5)
                        _ = try insert.next()
                        try insert.reset()
                    }
                }
                if let (fileKey, source, stamp) = progress {
                    if source == .codex {
                        let root = sourceRoot?.resolvingSymlinksInPath().standardizedFileURL.path ?? ""
                        if let packet = latestCodex {
                            let json = try JSONEncoder().encode(packet)
                            try db.run("INSERT OR REPLACE INTO codex_quota_packets VALUES(?,?,?,?)",
                                [.text(root),.text(fileKey),.real(packet.observedAt.timeIntervalSince1970),.text(String(decoding:json,as:UTF8.self))])
                        } else {
                            try db.run("DELETE FROM codex_quota_packets WHERE source_root=? AND file_key=?", [.text(root),.text(fileKey)])
                        }
                    }
                    let cursor = try db.prepare("INSERT OR REPLACE INTO scan_progress(file_key,source,stamp) VALUES(?,?,?)")
                    try cursor.bind(.text(fileKey), at: 1)
                    try cursor.bind(.text(source.rawValue), at: 2)
                    try cursor.bind(.text(stamp), at: 3)
                    _ = try cursor.next()
                }
            }
            return accepted
        }
    }

    public func codexQuotaWindows(sourceRoot: URL? = nil) throws -> [CodexQuotaWindow] {
        if let snapshot = try codexLatestQuota(sourceRoot:sourceRoot) { return snapshot.windows }
        // Old unscoped ledgers lack event boundaries. Only the diagnostic query
        // can read their latest unscoped limit. Selected profiles wait for replay.
        guard sourceRoot == nil else { return [] }
        return try read {
            let query = try readDB.statement("""
                SELECT snapshot FROM codex_quota_windows WHERE source_root='' AND (observed_at,limit_id)=(
                    SELECT observed_at,limit_id FROM codex_quota_windows WHERE source_root='' ORDER BY observed_at DESC,limit_id LIMIT 1
                ) ORDER BY slot
                """)
            return try decodeQuotaSamples(query)
        }
    }

    public func codexLatestQuota(sourceRoot: URL?) throws -> CodexLocalQuotaSnapshot? {
        try read {
            let root = sourceRoot?.resolvingSymlinksInPath().standardizedFileURL.path
            let query = try readDB.statement("""
                SELECT packet FROM codex_quota_packets \(root == nil ? "" : "WHERE source_root=?")
                ORDER BY observed_at DESC,file_key DESC LIMIT 1
                """,root.map { [.text($0)] } ?? [])
            guard try query.next(), let json = query.text(0) else { return nil }
            return try JSONDecoder().decode(CodexLocalQuotaSnapshot.self,from:Data(json.utf8))
        }
    }

    /// The existing ledger already holds one observation per file/slot. New readers
    /// retain both edges of every observed cycle even when a rollout spans several.
    func codexQuotaHistory(sourceRoot: URL? = nil) throws -> [CodexQuotaWindow] {
        try read {
            let root = sourceRoot?.resolvingSymlinksInPath().standardizedFileURL.path
            let query = try readDB.statement("""
                SELECT limit_id,slot,json_extract(snapshot,'$.observedAt'),json_extract(snapshot,'$.label'),
                       json_extract(snapshot,'$.usedPercent'),json_extract(snapshot,'$.windowMinutes'),json_extract(snapshot,'$.resetsAt')
                FROM codex_quota_windows
                WHERE json_type(snapshot,'$.usedPercent') IN ('integer','real') AND json_extract(snapshot,'$.provider')='openai'
                  \(root == nil ? "" : "AND source_root=?")
                """, root.map { [.text($0)] } ?? [])
            var windows: [CodexQuotaWindow] = []
            while try query.next() {
                try Task.checkCancellation()
                guard let limit = query.text(0), let slot = query.text(1), let at = query.real(2) else {
                    throw DatabaseError.invalidLedger
                }
                windows.append(.init(limitID: limit, label: query.text(3), slot: slot, usedPercent: query.real(4),
                                     windowMinutes: query.integer(5), resetsAt: query.real(6).map(Date.init(timeIntervalSinceReferenceDate:)),
                                     observedAt: Date(timeIntervalSinceReferenceDate: at), provider: "openai"))
            }
            return windows
        }
    }

    private func decodeQuotaSamples(_ query: SQLiteStatement) throws -> [CodexQuotaWindow] {
        let decoder = JSONDecoder()
        var windows: [CodexQuotaWindow] = []
        while try query.next() {
            try Task.checkCancellation()
            guard let snapshot = query.text(0) else { throw DatabaseError.invalidLedger }
            windows.append(try decoder.decode(CodexQuotaWindow.self, from: Data(snapshot.utf8)))
        }
        return windows
    }

    public func stamp(for fileKey: String) throws -> String? {
        try lock.withLock {
            let cursor = try db.prepare("SELECT stamp FROM scan_progress WHERE file_key=?")
            try cursor.bind(.text(fileKey), at: 1)
            return try cursor.next() ? cursor.text(0) : nil
        }
    }

    public func knownFileKeys(for source: SourceKind) throws -> [String] {
        try lock.withLock {
            let cursor = try db.prepare("SELECT file_key FROM scan_progress WHERE source=? ORDER BY file_key")
            try cursor.bind(.text(source.rawValue), at: 1)
            var keys: [String] = []
            while try cursor.next() {
                if let key = cursor.text(0) { keys.append(key) }
            }
            return keys
        }
    }

    public func events() throws -> [UsageEvent] {
        try lock.withLock {
            let query = try db.prepare("SELECT " + LedgerProjection.eventColumns + " FROM events ORDER BY event_time,source,id")
            var result: [UsageEvent] = []
            while try query.next() {
                try Task.checkCancellation()
                result.append(try LedgerProjection.raw(query))
            }
            return result
        }
    }

    public func clear(source: SourceKind) throws {
        try lock.withLock {
            try db.transaction {
                for table in ["events", "scan_progress", "sessions", "event_facts"] {
                    let delete = try db.prepare("DELETE FROM \(table) WHERE source=?")
                    try delete.bind(.text(source.rawValue), at: 1)
                    _ = try delete.next()
                }
                if source == .droid { try db.execute("DELETE FROM droid_baselines") }
                if source == .devinCLI || source == .devinDesktop { try rebuildDevin() }
                if source == .cursor { try db.execute("DELETE FROM cursor_pending") }
                try LedgerProjection.flush(db)
                if source == .codex { try db.execute("DELETE FROM codex_quota_windows; DELETE FROM codex_quota_packets") }
            }
        }
    }
}
