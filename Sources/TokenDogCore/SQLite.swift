import Darwin
import Foundation
import SQLite3

enum DatabaseError: LocalizedError {
    case sqlite(Int32)
    case changingSource
    case incompatibleSource
    case invalidLedger

    var errorDescription: String? {
        switch self {
        case .sqlite(let code): String(localized: "数据库读取失败（SQLite \(code)）", bundle: .module)
        case .changingSource: String(localized: "来源数据库正在变化，稍后重试", bundle: .module)
        case .incompatibleSource: String(localized: "未识别此版本的数据库结构", bundle: .module)
        case .invalidLedger: String(localized: "账本结构或记录不兼容", bundle: .module)
        }
    }
}

final class SQLiteConnection {
    let handle: OpaquePointer

    init(_ url: URL, flags: Int32) throws {
        var opened: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &opened, flags, nil)
        guard result == SQLITE_OK, let opened else {
            sqlite3_close(opened)
            throw DatabaseError.sqlite(result)
        }
        handle = opened
        sqlite3_busy_timeout(handle, 500)
        try execute("PRAGMA trusted_schema=OFF")
    }

    /// Open an in-memory SQLite image. SQLite owns the buffer after deserialization.
    init(image: Data?) throws {
        var db: OpaquePointer?
        let status = sqlite3_open(":memory:", &db)
        guard status == SQLITE_OK, let db else { sqlite3_close(db); throw DatabaseError.sqlite(status) }
        handle = db
        if let image {
            guard !image.isEmpty, let buffer = sqlite3_malloc64(UInt64(image.count))?.assumingMemoryBound(to: UInt8.self) else { throw DatabaseError.invalidLedger }
            image.copyBytes(to: buffer, count: image.count)
            let size = Int64(image.count)
            let rc = sqlite3_deserialize(db, "main", buffer, size, size, UInt32(SQLITE_DESERIALIZE_FREEONCLOSE | SQLITE_DESERIALIZE_RESIZEABLE))
            guard rc == SQLITE_OK else { throw DatabaseError.sqlite(rc) }
        }
        try execute("PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY; PRAGMA journal_mode=MEMORY")
    }

    func image() throws -> Data {
        var size: Int64 = 0
        guard let bytes = sqlite3_serialize(handle, "main", &size, 0) else { throw DatabaseError.invalidLedger }
        defer { sqlite3_free(bytes) }
        return Data(bytes: bytes, count: Int(size))
    }

    deinit { sqlite3_close(handle) }

    func execute(_ sql: String) throws {
        let result = sqlite3_exec(handle, sql, nil, nil, nil)
        guard result == SQLITE_OK else { throw DatabaseError.sqlite(result) }
    }

    func prepare(_ sql: String) throws -> SQLiteStatement {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else { throw DatabaseError.sqlite(result) }
        return SQLiteStatement(statement)
    }

    func userVersion() throws -> Int {
        let query = try prepare("PRAGMA user_version")
        guard try query.next(), let value = query.integer(0) else { throw DatabaseError.invalidLedger }
        return value
    }

    func columns(in table: String) throws -> Set<String> {
        let query = try prepare("SELECT name FROM pragma_table_info(?1)")
        try query.bind(.text(table), at: 1)
        var result = Set<String>()
        while try query.next() {
            if let name = query.text(0) { result.insert(name) }
        }
        return result
    }

    func transaction(_ action: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try action()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}

enum SQLiteValue {
    case text(String?), integer(Int?), real(Double?)
}

final class SQLiteStatement {
    private let handle: OpaquePointer
    init(_ handle: OpaquePointer) { self.handle = handle }
    deinit { sqlite3_finalize(handle) }

    func bind(_ value: SQLiteValue, at index: Int32) throws {
        let result: Int32
        switch value {
        case .text(.some(let string)):
            result = sqlite3_bind_text(handle, index, string, Int32(string.utf8.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        case .integer(.some(let number)): result = sqlite3_bind_int64(handle, index, Int64(number))
        case .real(.some(let number)): result = sqlite3_bind_double(handle, index, number)
        default: result = sqlite3_bind_null(handle, index)
        }
        guard result == SQLITE_OK else { throw DatabaseError.sqlite(result) }
    }

    func next() throws -> Bool {
        switch sqlite3_step(handle) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        case let code: throw DatabaseError.sqlite(code)
        }
    }

    func reset() throws {
        let code = sqlite3_reset(handle)
        guard code == SQLITE_OK else { throw DatabaseError.sqlite(code) }
        sqlite3_clear_bindings(handle)
    }

    func text(_ index: Int32) -> String? {
        guard let pointer = sqlite3_column_text(handle, index) else { return nil }
        let count = Int(sqlite3_column_bytes(handle, index))
        return String(decoding: UnsafeBufferPointer(start: pointer, count: count), as: UTF8.self)
    }

    func blob(_ index: Int32) -> Data? {
        guard sqlite3_column_type(handle, index) == SQLITE_BLOB, let bytes = sqlite3_column_blob(handle, index) else { return nil }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(handle, index)))
    }

    func integer(_ index: Int32) -> Int? {
        guard sqlite3_column_type(handle, index) == SQLITE_INTEGER else { return nil }
        return Int(sqlite3_column_int64(handle, index))
    }

    func real(_ index: Int32) -> Double? {
        switch sqlite3_column_type(handle, index) {
        case SQLITE_INTEGER, SQLITE_FLOAT: return sqlite3_column_double(handle, index)
        default: return nil
        }
    }
}

// Even a READONLY connection may initialize or update the source WAL index. Read a
// private copy instead. Only the main DB and WAL are authoritative; SQLite rebuilds
// its temporary SHM there. Reject hot rollback journals and changes during copying.
enum SQLiteSourceSnapshot {
    private struct FileVersion: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modifiedSeconds: Int
        let modifiedNanos: Int
        let changedSeconds: Int
        let changedNanos: Int

        static func read(_ path: String) throws -> Self? {
            var detail = stat()
            guard fstatat(AT_FDCWD, path, &detail, AT_SYMLINK_NOFOLLOW) == 0 else {
                if errno == ENOENT { return nil }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            guard detail.st_mode & S_IFMT == S_IFREG else { throw DatabaseError.incompatibleSource }
            return Self(device: detail.st_dev, inode: detail.st_ino, size: detail.st_size,
                        modifiedSeconds: detail.st_mtimespec.tv_sec, modifiedNanos: detail.st_mtimespec.tv_nsec,
                        changedSeconds: detail.st_ctimespec.tv_sec, changedNanos: detail.st_ctimespec.tv_nsec)
        }
    }

    static func read<T>(_ url: URL, _ action: (SQLiteConnection) throws -> T) throws -> T {
        let manager = FileManager.default
        let temp = manager.temporaryDirectory.appendingPathComponent("TokenDog-sqlite-" + UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: temp) }
        let copy = temp.appendingPathComponent("snapshot.sqlite")
        let suffixes = ["", "-wal", "-journal"]
        let before = try suffixes.map { try FileVersion.read(url.path + $0) }
        guard before[0] != nil else { throw CocoaError(.fileReadNoSuchFile) }
        guard (before[2]?.size ?? 0) == 0 else { throw DatabaseError.changingSource }
        do {
            for (index, suffix) in suffixes.prefix(2).enumerated() where before[index] != nil {
                try manager.copyItem(atPath: url.path + suffix, toPath: copy.path + suffix)
                // copyItem preserves symlinks. If a file was swapped while
                // copying, refuse the result before chmod or SQLite can follow it.
                guard try FileVersion.read(copy.path + suffix) != nil else { throw DatabaseError.changingSource }
                try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path + suffix)
            }
        } catch {
            if try suffixes.map({ try FileVersion.read(url.path + $0) }) != before { throw DatabaseError.changingSource }
            throw error
        }
        guard try suffixes.map({ try FileVersion.read(url.path + $0) }) == before else { throw DatabaseError.changingSource }
        // A checkpointed database can still carry the WAL-mode header without
        // either sidecar. Allow SQLite to initialize them only on our copy.
        let db = try SQLiteConnection(copy, flags: SQLITE_OPEN_READWRITE)
        try db.execute("PRAGMA query_only=ON")
        return try action(db)
    }
}

extension SQLiteConnection {
    func statement(_ sql: String, _ parameters: [SQLiteValue] = []) throws -> SQLiteStatement {
        let statement = try prepare(sql)
        try statement.bind(parameters)
        return statement
    }

    func run(_ sql: String, _ parameters: [SQLiteValue]) throws {
        let s = try statement(sql, parameters)
        _ = try s.next()
    }
}

extension SQLiteStatement {
    func bind(_ values: [SQLiteValue]) throws {
        for (index, value) in values.enumerated() { try bind(value, at: Int32(index + 1)) }
    }
}

/// Aggregate original amounts by local calendar month before display conversion.
private final class MonthlyAmounts {
    struct Key: Hashable {
        let month: String, source: SourceKind, channel: String, tier: String
    }
    var buckets: [Key: MoneyBucket] = [:]
}

extension SQLiteConnection {
    func registerModelFamily() throws {
        let result = sqlite3_create_function_v2(handle, "filter_model_family", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { context, _, args in
            guard let args, let raw = sqlite3_value_text(args[0]) else { sqlite3_result_null(context); return }
            sqlite3_result_text(context, FilterModel.family(String(cString: raw)), -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }, nil, nil, nil)
        guard result == SQLITE_OK else { throw DatabaseError.sqlite(result) }
    }
    func registerCodexReviewModel() throws {
        let result = sqlite3_create_function_v2(handle, "codex_review_model", 1, SQLITE_UTF8 | SQLITE_DETERMINISTIC, nil, { context, _, args in
            let model = args.flatMap { sqlite3_value_text($0[0]) }.map { String(cString: $0) }
            sqlite3_result_int(context, CodexReview.matches(model) ? 1 : 0)
        }, nil, nil, nil)
        guard result == SQLITE_OK else { throw DatabaseError.sqlite(result) }
    }

    func registerMoneyAggregate() throws {
        let result = sqlite3_create_function_v2(handle, "monthly_amounts", 9, SQLITE_UTF8, nil, nil, { context, _, args in
            guard let args, sqlite3_value_int(args[6]) + sqlite3_value_int(args[7]) > 0,
                  let storage = sqlite3_aggregate_context(context, Int32(MemoryLayout<OpaquePointer?>.stride)) else { return }
            func text(_ index: Int) -> String { sqlite3_value_text(args[index]).map { String(cString: $0) } ?? "" }
            guard let source = SourceKind(rawValue: text(1)) else { return }
            let pointer = storage.assumingMemoryBound(to: UnsafeMutableRawPointer?.self)
            if pointer.pointee == nil { pointer.pointee = Unmanaged.passRetained(MonthlyAmounts()).toOpaque() }
            let state = Unmanaged<MonthlyAmounts>.fromOpaque(pointer.pointee!).takeUnretainedValue()
            let key = MonthlyAmounts.Key(month: text(0), source: source, channel: text(2), tier: text(3))
            var bucket = state.buckets[key] ?? MoneyBucket(month: key.month, source: source, channel: LedgerVocabulary.channelLabel(key.channel), tier: LedgerVocabulary.tierLabel(key.tier), usd: nil, cny: nil)
            if sqlite3_value_int(args[6]) > 0 { bucket.usd = (bucket.usd ?? 0) + sqlite3_value_double(args[4]) }
            if sqlite3_value_int(args[7]) > 0 { bucket.cny = (bucket.cny ?? 0) + sqlite3_value_double(args[5]) }
            bucket.pricedTokens += Int(sqlite3_value_int64(args[8]))
            state.buckets[key] = bucket
        }, { context in
            guard let pointer = sqlite3_aggregate_context(context, 0)?.assumingMemoryBound(to: UnsafeMutableRawPointer?.self).pointee else { return }
            let state = Unmanaged<MonthlyAmounts>.fromOpaque(pointer).takeRetainedValue()
            let rows = state.buckets.values.sorted { ($0.month,$0.channel,$0.tier,$0.preferred ?? "") < ($1.month,$1.channel,$1.tier,$1.preferred ?? "") }
            do {
                let data = try JSONEncoder().encode(rows)
                data.withUnsafeBytes { sqlite3_result_blob(context, $0.baseAddress, Int32(data.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            } catch { sqlite3_result_error(context, "Invalid monthly amount", -1) }
        }, nil)
        guard result == SQLITE_OK else { throw DatabaseError.sqlite(result) }
    }
}
