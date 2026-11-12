import Foundation
import SQLite3

public final class UsageLedger: @unchecked Sendable {
    let db: SQLiteConnection
    let lock = NSLock()
    let readDB: SQLiteConnection
    private let readLock = NSLock()

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        db = try SQLiteConnection(url, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        try db.execute("PRAGMA busy_timeout=5000")
        try db.execute("PRAGMA journal_mode=WAL")
        readDB = try SQLiteConnection(url, flags: SQLITE_OPEN_READONLY)
        try readDB.execute("PRAGMA query_only=ON")
        try db.transaction {
            let version = try db.prepare("PRAGMA user_version")
            guard try version.next(), let value = version.integer(0), value <= 8 else { throw DatabaseError.invalidLedger }
            _ = try version.next()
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
            if value < 3 {
                try rebuildAllFacts()
                try db.execute("PRAGMA user_version=3")
            } else if (try LedgerProjection.setting(db, "catalog", String.self)) != PriceBook.catalogVersion {
                try rebuildAllFacts()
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
            if value < 8 { try db.execute("PRAGMA user_version=8") }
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
        try write(events, progress: nil)
    }

    public func upsert(_ events: [UsageEvent], fileKey: String, stamp: String, quotas: [CodexQuotaWindow] = [], sessions: [SessionMetadata] = [], sourceRoot: URL? = nil, latestCodex: CodexLocalQuotaSnapshot? = nil) throws {
        guard let separator = fileKey.firstIndex(of: ":"),
              let source = SourceKind(rawValue: String(fileKey[..<separator])),
              events.allSatisfy({ $0.source == source }), sessions.allSatisfy({ $0.source == source }), (quotas.isEmpty && latestCodex == nil) || source == .codex else {
            throw DatabaseError.invalidLedger
        }
        try write(events, progress: (fileKey, source, stamp), quotas: quotas, sessions: sessions, sourceRoot: sourceRoot, latestCodex:latestCodex)
    }

    private func write(_ events: [UsageEvent], progress: (String, SourceKind, String)?, quotas: [CodexQuotaWindow] = [], sessions: [SessionMetadata] = [], sourceRoot: URL? = nil, latestCodex: CodexLocalQuotaSnapshot? = nil) throws {
        try lock.withLock {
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
                for event in events {
                    try Task.checkCancellation()
                    guard !event.id.isEmpty, !event.sessionID.isEmpty else { throw DatabaseError.invalidLedger }
                    try statement.bind(LedgerProjection.bindings(event))
                    _ = try statement.next()
                    try statement.reset()
                }
                let changedMetadata = try mergeMetadata(sessions)
                try refreshFacts(events, changedMetadata: changedMetadata, replaced: progress?.1)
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
            let args: [SQLiteValue] = [.real(Date.timeIntervalBetween1970AndReferenceDate)] + (root.map { [.text($0)] } ?? [])
            let query = try readDB.statement("""
                WITH observations AS (
                    SELECT source_root,limit_id,slot,observed_at,snapshot,
                           json_extract(snapshot,'$.resetsAt') + ? AS reset,
                           json_extract(snapshot,'$.windowMinutes') AS duration
                    FROM codex_quota_windows WHERE json_type(snapshot,'$.usedPercent') IN ('integer','real')
                        AND json_extract(snapshot,'$.provider')='openai'
                        \(root == nil ? "" : "AND source_root=?")
                ), bounds AS (
                    SELECT source_root,limit_id,slot,min(observed_at) AS first_seen,max(observed_at) AS last_seen
                    FROM observations GROUP BY source_root,limit_id,slot,reset,duration,
                        CASE WHEN reset IS NULL OR observed_at >= reset OR observed_at < reset - duration * 60
                             THEN CAST(observed_at/86400 AS INTEGER) END
                )
                SELECT q.snapshot FROM bounds b JOIN codex_quota_windows q
                  ON q.source_root=b.source_root AND q.limit_id=b.limit_id AND q.slot=b.slot AND q.observed_at IN (b.first_seen,b.last_seen)
                ORDER BY q.observed_at
                """, args)
            return try decodeQuotaSamples(query)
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
