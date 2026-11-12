import Foundation
import SQLite3

/// SQLite IO and legacy imports run outside the UI actor.
public actor SubscriptionWindowArchive {
    private let directory: URL
    private var connection: SQLiteConnection?
    public init(directory: URL) { self.directory = directory }

    private func db(create: Bool) throws -> SQLiteConnection? {
        if let connection { return connection }
        let url = directory.appending(path:"subscription-history.sqlite")
        if !create, !FileManager.default.fileExists(atPath:url.path) { return nil }
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let db = try SQLiteConnection(url,flags:SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS points (
                bucket TEXT NOT NULL, scope TEXT NOT NULL, series TEXT NOT NULL, at REAL NOT NULL, origin TEXT NOT NULL,
                reset REAL, start REAL, has_cap INTEGER NOT NULL, has_bound INTEGER NOT NULL, valid_forecast INTEGER NOT NULL,
                payload TEXT NOT NULL, PRIMARY KEY(bucket,at,origin));
            CREATE INDEX IF NOT EXISTS points_scope ON points(scope,bucket,at);
            CREATE INDEX IF NOT EXISTS points_forecast ON points(series,at) WHERE valid_forecast=1;
            CREATE TABLE IF NOT EXISTS legacy_offsets (
              scope TEXT PRIMARY KEY, file_id TEXT NOT NULL, byte_offset INTEGER NOT NULL,
              file_size INTEGER NOT NULL, modified REAL NOT NULL, skipped INTEGER NOT NULL);
            """)
        connection = db
        return db
    }

    public func add(_ samples:[SubscriptionWindowSample]) throws {
        let rows = samples.filter { $0.hasMeasurements && !$0.scope.isEmpty && !$0.windowKey.isEmpty }
        guard !rows.isEmpty, let db = try db(create:true) else { return }
        try db.transaction { try save(rows, into:db) }
    }

    private func save(_ rows:[SubscriptionWindowSample],into db:SQLiteConnection) throws {
        let insert = try db.prepare("""
            INSERT INTO points(bucket,scope,series,at,origin,reset,start,has_cap,has_bound,valid_forecast,payload)
            VALUES(?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(bucket,at,origin) DO UPDATE SET
            reset=excluded.reset,start=excluded.start,has_cap=excluded.has_cap,has_bound=excluded.has_bound,
            valid_forecast=excluded.valid_forecast,payload=excluded.payload
            """)
        let encoder = JSONEncoder()
        for item in rows {
            try Task.checkCancellation()
            let bounds = item.bounds
            let series = [item.plan.rawValue,item.pool.rawValue,item.scope,item.seriesKey,item.cycle.rawValue]
                .map { "\($0.utf8.count):\($0)" }.joined(separator:"/")
            let active = bounds.end.map { item.observedAt < $0 } == true && bounds.start.map { item.observedAt < $0 } != true
            let payload = try encoder.encode(item)
            let values: [SQLiteValue] = [
                .text(item.bucketID), .text(item.scope), .text(series), .real(item.observedAt.timeIntervalSince1970),
                .text(item.origin.rawValue), .real(bounds.end?.timeIntervalSince1970), .real(item.startsAt?.timeIntervalSince1970),
                .integer(item.cap != nil && item.unit != nil ? 1 : 0), .integer(bounds.start != nil ? 1 : 0), .integer(active ? 1 : 0),
                .text(String(decoding:payload,as:UTF8.self))
            ]
            for (i,value) in values.enumerated() { try insert.bind(value,at:Int32(i+1)) }
            _ = try insert.next(); try insert.reset()
        }
    }

    /// Persist progress only through complete lines. Crashes between the JSONL
    /// append and SQLite commit are recovered by the next incremental import.
    @discardableResult public func migrateLegacy(provider:String,scope:String) throws -> Int {
        guard UUID(uuidString:scope) != nil else { return 0 }
        let file = directory.appending(path:scope + ".jsonl")
        guard FileManager.default.fileExists(atPath:file.path), let db = try db(create:true) else { return 0 }
        let attrs = try FileManager.default.attributesOfItem(atPath:file.path)
        guard attrs[.type] as? FileAttributeType == .typeRegular else { throw ImportError.unreadable }
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        let modified = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let identity = "\(attrs[.systemNumber] ?? "")/\(attrs[.systemFileNumber] ?? "")"
        let cursor = try db.prepare("SELECT file_id,byte_offset,file_size,modified,skipped FROM legacy_offsets WHERE scope=?")
        try cursor.bind(.text(scope),at:1)
        var offset = 0, skipped = 0
        if try cursor.next(), cursor.text(0) == identity, let oldSize = cursor.integer(2),
           size >= oldSize, size > oldSize || cursor.real(3) == modified {
            offset = cursor.integer(1) ?? 0
            skipped = cursor.integer(4) ?? 0
        }
        guard offset < size else { return skipped }
        let handle = try FileHandle(forReadingFrom:file)
        defer { try? handle.close() }
        try handle.seek(toOffset:UInt64(offset))
        try db.transaction {
            let decoder = JSONDecoder()
            var position = offset, line = Data(), oversized = false
            var batch = [SubscriptionWindowSample]()
            while position < size, let chunk = try handle.read(upToCount:min(64*1024,size-position)), !chunk.isEmpty {
                try Task.checkCancellation()
                var start = chunk.startIndex
                for index in chunk.indices where chunk[index] == 10 {
                    if !oversized { line.append(contentsOf:chunk[start..<index]) }
                    if oversized || line.count > 1_048_576 { skipped += 1 }
                    else if !line.isEmpty {
                        if let snap = try? decoder.decode(QuotaSnapshot.self,from:line) {
                            batch += SubscriptionWindowSample.sourceSamples(snap,provider:provider,scope:scope)
                        } else { skipped += 1 }
                    }
                    if batch.count >= 128 { try save(batch,into:db); batch.removeAll(keepingCapacity:true) }
                    line.removeAll(keepingCapacity:true); oversized = false
                    start = index + 1
                    offset = position + start - chunk.startIndex
                }
                if !oversized { line.append(contentsOf:chunk[start...]) }
                if line.count > 1_048_576 { line.removeAll(); oversized = true }
                position += chunk.count
            }
            if !batch.isEmpty { try save(batch,into:db) }
            let mark = try db.prepare("INSERT OR REPLACE INTO legacy_offsets VALUES(?,?,?,?,?,?)")
            let values:[SQLiteValue] = [.text(scope),.text(identity),.integer(offset),.integer(size),.real(modified),.integer(skipped)]
            for (index,value) in values.enumerated() { try mark.bind(value,at:Int32(index+1)) }
            _ = try mark.next()
        }
        return skipped
    }

    public func records(scopes: Set<String>, codexLocal: [CodexQuotaWindow] = [],
                        codexScope: String? = nil, legacyRPCScope: String? = nil) throws -> [SubscriptionWindowRecord] {
        var samples = codexScope.map { scope in codexLocal.compactMap { SubscriptionWindowSample.codex($0, scope: scope) } } ?? []
        if let db = try db(create: false) {
            let query = try db.prepare("SELECT payload FROM points WHERE scope=?")
            let decoder = JSONDecoder()
            for scope in scopes.union([legacyRPCScope].compactMap { $0 }) {
                try query.bind(.text(scope), at: 1)
                while try query.next() {
                    try Task.checkCancellation()
                    guard let payload = query.text(0) else { continue }
                    let sample = try decoder.decode(SubscriptionWindowSample.self, from: Data(payload.utf8))
                    if scope == codexScope && sample.origin == .localLog { continue }
                    if scope == legacyRPCScope, let codexScope {
                        if sample.origin == .codexRPC { samples.append(sample.scopedForHistory(codexScope, origin: .codexRPC)) }
                    } else { samples.append(sample) }
                }
                try query.reset()
            }
        }
        return SubscriptionWindowRecord.group(samples)
    }
}
