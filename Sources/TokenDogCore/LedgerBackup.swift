import Foundation
import SQLite3

public enum LedgerOpenIssue: Error, Equatable {
    case savedByNewerVersion, backupFailed
}

/// Upgrading the ledger is one-way: an older TokenDog cannot open the result.
enum LedgerBackup {
    static let kept = 2

    static func save(_ db: SQLiteConnection, version: Int, beside ledger: URL, now: Date = .now) throws {
        let folder = ledger.deletingLastPathComponent().appending(path: "Backups")
        let files = FileManager.default
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let stamp = now.formatted(.verbatim("\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                                               locale: Locale(identifier: "en_US_POSIX"), timeZone: .current, calendar: Calendar(identifier: .gregorian)))
            let partial = folder.appending(path: UUID().uuidString + ".partial")
            defer { try? files.removeItem(at: partial) }
            try db.copy(to: partial)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: partial.path)
            _ = try files.replaceItemAt(folder.appending(path: "\(prefix(ledger))\(stamp)-v\(version).sqlite"), withItemAt: partial)
        } catch { throw LedgerOpenIssue.backupFailed }
        for old in (try? existing(for: ledger))?.dropLast(kept) ?? [] { try? files.removeItem(at: old) }
    }

    private static func prefix(_ ledger: URL) -> String { ledger.deletingPathExtension().lastPathComponent + "-" }

    static func existing(for ledger: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: ledger.deletingLastPathComponent().appending(path: "Backups"), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix(prefix(ledger)) && $0.pathExtension == "sqlite" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

extension SQLiteConnection {
    /// A consistent copy that includes committed WAL pages.
    func copy(to url: URL) throws {
        let target = try SQLiteConnection(url, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard let backup = sqlite3_backup_init(target.handle, "main", handle, "main") else { throw DatabaseError.sqlite(sqlite3_errcode(target.handle)) }
        let step = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard step == SQLITE_DONE, finish == SQLITE_OK else { throw DatabaseError.sqlite(step == SQLITE_DONE ? finish : step) }
        // The copied header still asks for WAL, which a lone read-only file cannot provide.
        try target.execute("PRAGMA journal_mode=DELETE")
    }
}
