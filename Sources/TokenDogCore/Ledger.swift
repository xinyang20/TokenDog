import Foundation
import SQLite3

public final class UsageLedger: @unchecked Sendable {
    private let db: SQLiteConnection
    private let lock = NSLock()

    public init(url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        db = try SQLiteConnection(url, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        try db.execute("PRAGMA journal_mode=WAL")
        try db.transaction {
            let version = try db.prepare("PRAGMA user_version")
            guard try version.next(), let value = version.integer(0), value <= 2 else { throw DatabaseError.invalidLedger }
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
        }
    }

    public func upsert(_ events: [UsageEvent]) throws {
        try write(events, progress: nil)
    }

    public func upsert(_ events: [UsageEvent], fileKey: String, stamp: String, quotas: [CodexQuotaWindow] = []) throws {
        guard let separator = fileKey.firstIndex(of: ":"),
              let source = SourceKind(rawValue: String(fileKey[..<separator])),
              events.allSatisfy({ $0.source == source }), quotas.isEmpty || source == .codex else {
            throw DatabaseError.invalidLedger
        }
        try write(events, progress: (fileKey, source, stamp), quotas: quotas)
    }

    private func write(_ events: [UsageEvent], progress: (String, SourceKind, String)?, quotas: [CodexQuotaWindow] = []) throws {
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
                    INSERT OR REPLACE INTO events (
                        source, id, session_id, project, model, provider, event_time,
                        input, output, cache_read, cache_write, reasoning, reported_total,
                        duration_ms, first_token_ms, reported_speed
                    ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """)
                for event in events {
                    try Task.checkCancellation()
                    guard !event.id.isEmpty, !event.sessionID.isEmpty else { throw DatabaseError.invalidLedger }
                    let values: [SQLiteValue] = [
                        .text(event.source.rawValue), .text(event.id), .text(event.sessionID),
                        .text(event.project), .text(event.model), .text(event.provider),
                        .real(event.timestamp?.timeIntervalSince1970), .integer(event.input),
                        .integer(event.output), .integer(event.cacheRead), .integer(event.cacheWrite),
                        .integer(event.reasoning), .integer(event.reportedTotal), .real(event.durationMS),
                        .real(event.firstTokenMS), .real(event.reportedSpeed)
                    ]
                    for (index, value) in values.enumerated() { try statement.bind(value, at: Int32(index + 1)) }
                    _ = try statement.next()
                    try statement.reset()
                }
                if !quotas.isEmpty {
                    let insert = try db.prepare("INSERT OR REPLACE INTO codex_quota_windows(limit_id,slot,observed_at,snapshot) VALUES(?,?,?,?)")
                    let encoder = JSONEncoder()
                    for window in quotas {
                        try Task.checkCancellation()
                        try insert.bind(.text(window.limitID), at: 1)
                        try insert.bind(.text(window.slot), at: 2)
                        try insert.bind(.real(window.observedAt.timeIntervalSince1970), at: 3)
                        try insert.bind(.text(String(decoding: encoder.encode(window), as: UTF8.self)), at: 4)
                        _ = try insert.next()
                        try insert.reset()
                    }
                }
                if let (fileKey, source, stamp) = progress {
                    let cursor = try db.prepare("INSERT OR REPLACE INTO scan_progress(file_key,source,stamp) VALUES(?,?,?)")
                    try cursor.bind(.text(fileKey), at: 1)
                    try cursor.bind(.text(source.rawValue), at: 2)
                    try cursor.bind(.text(stamp), at: 3)
                    _ = try cursor.next()
                }
            }
        }
    }

    public func codexQuotaWindows() throws -> [CodexQuotaWindow] {
        try lock.withLock {
            let query = try db.prepare("""
                SELECT snapshot FROM codex_quota_windows q WHERE observed_at=(
                  SELECT max(observed_at) FROM codex_quota_windows WHERE limit_id=q.limit_id AND slot=q.slot
                ) ORDER BY limit_id,slot
                """)
            let decoder = JSONDecoder()
            var windows: [CodexQuotaWindow] = []
            while try query.next() {
                guard let snapshot = query.text(0) else { throw DatabaseError.invalidLedger }
                windows.append(try decoder.decode(CodexQuotaWindow.self, from: Data(snapshot.utf8)))
            }
            return windows
        }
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
            let query = try db.prepare("""
                SELECT source, id, session_id, project, model, provider, event_time, input, output,
                       cache_read, cache_write, reasoning, reported_total, duration_ms, first_token_ms, reported_speed
                FROM events ORDER BY event_time, source, id
                """)
            var result: [UsageEvent] = []
            while try query.next() {
                try Task.checkCancellation()
                guard let raw = query.text(0), let source = SourceKind(rawValue: raw),
                      let id = query.text(1), let session = query.text(2) else { throw DatabaseError.invalidLedger }
                result.append(UsageEvent(
                    id: id, source: source, sessionID: session, project: query.text(3), model: query.text(4),
                    provider: query.text(5), timestamp: query.real(6).map(Date.init(timeIntervalSince1970:)),
                    input: query.integer(7), output: query.integer(8), cacheRead: query.integer(9),
                    cacheWrite: query.integer(10), reasoning: query.integer(11), reportedTotal: query.integer(12),
                    durationMS: query.real(13), firstTokenMS: query.real(14), reportedSpeed: query.real(15)
                ))
            }
            return result
        }
    }

    public func clear(source: SourceKind) throws {
        try lock.withLock {
            try db.transaction {
                for table in ["events", "scan_progress"] {
                    let delete = try db.prepare("DELETE FROM \(table) WHERE source=?")
                    try delete.bind(.text(source.rawValue), at: 1)
                    _ = try delete.next()
                }
                if source == .codex { try db.execute("DELETE FROM codex_quota_windows") }
            }
        }
    }
}
