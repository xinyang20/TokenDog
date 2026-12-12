import CryptoKit
import Foundation
import IOKit
import SQLite3

public enum CredentialRecoveryError: Error, Equatable {
    case cannotDecrypt, resetNotNeeded
}

/// SQLite is opened only in memory. The entire image is sealed before atomic replacement.
public struct CredentialDatabase: Sendable {
    private let directory: URL
    public init(directory: URL) { self.directory = directory.resolvingSymlinksInPath() }

    private func key() throws -> SymmetricKey {
        let platform = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard platform != 0 else { throw CocoaError(.fileReadUnknown) }
        defer { IOObjectRelease(platform) }
        guard let uuid = IORegistryEntryCreateCFProperty(platform, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? String, !uuid.isEmpty else { throw CocoaError(.fileReadUnknown) }
        let secret = try InstallationKey.load(in: directory, filename: "installation.key")
        return HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, salt: Data(uuid.utf8),
                                      info: Data("TokenDog credentials v1".utf8), outputByteCount: 32)
    }

    private func withLock<T>(writing: Bool, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = open(directory.appending(path: "credentials.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw CocoaError(.fileReadUnknown) }
        defer { close(lock) }
        guard flock(lock, writing ? LOCK_EX : LOCK_SH) == 0 else { throw CocoaError(.fileReadUnknown) }

        return try body()
    }

    private var databaseFile: URL { directory.appending(path: "credentials.sqlite") }
    private var keyFile: URL { directory.appending(path: "installation.key") }

    private func validKeyLength() throws -> Bool {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: keyFile.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileReadUnknown) }
            return attributes[.size] as? Int == 32
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return false }
    }

    private func openImage(_ bytes: Data) throws -> Data {
        guard try validKeyLength() else { throw CredentialRecoveryError.cannotDecrypt }
        let secret = try key()
        do { return try AES.GCM.open(.init(combined: bytes), using: secret) }
        catch { throw CredentialRecoveryError.cannotDecrypt }
    }

    private func access<T>(writing: Bool = false, _ body: (SQLiteConnection) throws -> T) throws -> T {
        try withLock(writing: writing) {
            let sealed: Data?
            do { sealed = try Data(contentsOf: databaseFile) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { sealed = nil }
            let image = try sealed.map(openImage)
            let db = try SQLiteConnection(image: image)
            if image == nil { try createTable(in: db) }
            let result = try body(db)
            if writing { try persist(db) }
            return result
        }
    }

    private func createTable(in db: SQLiteConnection) throws {
        try db.execute("CREATE TABLE credentials(provider TEXT PRIMARY KEY, payload TEXT NOT NULL, cleanup INTEGER NOT NULL)")
    }

    private func persist(_ db: SQLiteConnection) throws {
        guard let bytes = try AES.GCM.seal(db.image(), using: key()).combined else { throw CocoaError(.fileWriteUnknown) }
        let temp = directory.appending(path: UUID().uuidString)
        let fd = open(temp.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { unlink(temp.path) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: bytes)
        try file.synchronize()
        try file.close()
        guard rename(temp.path, databaseFile.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Recheck under the writer lock: a stale confirmation must never reset a readable vault.
    public func resetUnreadable() throws -> URL {
        try withLock(writing: true) {
            let bytes = try Data(contentsOf: databaseFile)
            do {
                _ = try openImage(bytes)
                throw CredentialRecoveryError.resetNotNeeded
            } catch CredentialRecoveryError.cannotDecrypt {}
            let suffix = ".unreadable-" + String(Int(Date.now.timeIntervalSince1970)) + "-" + UUID().uuidString
            let backup = directory.appending(path: databaseFile.lastPathComponent + suffix)
            // Keep the original at its active path until the new encrypted image is ready.
            try FileManager.default.linkItem(at: databaseFile, to: backup)
            if try !validKeyLength(), FileManager.default.fileExists(atPath: keyFile.path) {
                try FileManager.default.moveItem(at: keyFile, to: directory.appending(path: keyFile.lastPathComponent + suffix))
            }
            let db = try SQLiteConnection(image: nil)
            try createTable(in: db)
            try persist(db)
            return backup
        }
    }

    public func store(_ data: Data, for provider: QuotaProvider, removeLegacyAfterSave: Bool = false) throws {
        try access(writing: true) { db in
            let q = try db.prepare("INSERT OR REPLACE INTO credentials VALUES(?,?,?)")
            try q.bind(.text(provider.rawValue), at: 1)
            try q.bind(.text(data.base64EncodedString()), at: 2)
            try q.bind(.integer(removeLegacyAfterSave ? 1 : 0), at: 3)
            _ = try q.next()
        }
    }

    public func read(_ provider: QuotaProvider) throws -> Data? {
        try read(key: provider.rawValue)
    }

    private func read(key: String) throws -> Data? {
        try access { db in
            let q = try db.prepare("SELECT payload FROM credentials WHERE provider=?")
            try q.bind(.text(key), at: 1)
            guard try q.next() else { return nil }
            guard let raw = q.text(0), let bytes = Data(base64Encoded: raw) else { throw CocoaError(.fileReadCorruptFile) }
            return bytes
        }
    }

    func cursorAccessToken() throws -> String? {
        guard let bytes = try read(key: "cursor-access-token") else { return nil }
        guard let token = String(data: bytes, encoding: .utf8) else { throw CocoaError(.fileReadCorruptFile) }
        return token
    }

    // Separate processes may be refreshing. A late 401 must only evict the token it rejected.
    func discardCursorToken(_ token: String) throws {
        try access(writing: true) { db in
            try db.run("DELETE FROM credentials WHERE provider='cursor-access-token' AND payload=?",
                       [.text(Data(token.utf8).base64EncodedString())])
        }
    }

    func cacheCursorToken(_ token: String) throws {
        try access(writing: true) { db in
            try db.run("INSERT OR IGNORE INTO credentials VALUES('cursor-access-token',?,0)",
                       [.text(Data(token.utf8).base64EncodedString())])
        }
    }

    func claudeAccessToken() throws -> ClaudeAccessToken? {
        guard let bytes = try read(key: "claude-access-token") else { return nil }
        return try JSONDecoder().decode(ClaudeAccessToken.self, from: bytes)
    }

    // A late 401 from another refresh must only evict the token it rejected.
    func discardClaudeToken(_ token: String) throws {
        try access(writing: true) { db in
            let q = try db.prepare("SELECT payload FROM credentials WHERE provider='claude-access-token'")
            guard try q.next(), let raw = q.text(0) else { return }
            let stored = Data(base64Encoded: raw).flatMap { try? JSONDecoder().decode(ClaudeAccessToken.self, from: $0) }
            guard stored == nil || stored?.token == token else { return }
            try db.run("DELETE FROM credentials WHERE provider='claude-access-token' AND payload=?", [.text(raw)])
        }
    }

    func cacheClaudeToken(_ token: ClaudeAccessToken) throws {
        let payload = try JSONEncoder().encode(token).base64EncodedString()
        try access(writing: true) { db in
            try db.run("INSERT OR REPLACE INTO credentials VALUES('claude-access-token',?,0)", [.text(payload)])
        }
    }

    public func needsLegacyCleanup(_ provider: QuotaProvider) throws -> Bool {
        try access { db in
            let q = try db.prepare("SELECT cleanup FROM credentials WHERE provider=?")
            try q.bind(.text(provider.rawValue), at: 1)
            return try q.next() && q.integer(0) == 1
        }
    }

    public func markLegacyRemoved(_ provider: QuotaProvider) throws {
        try access(writing: true) { db in
            let q = try db.prepare("UPDATE credentials SET cleanup=0 WHERE provider=?")
            try q.bind(.text(provider.rawValue), at: 1)
            _ = try q.next()
        }
    }

    /// Deletes the credential of a source TokenDog no longer reads. A missing vault is not created.
    public func removeRetired(_ provider: String) throws {
        guard FileManager.default.fileExists(atPath: databaseFile.path) else { return }
        try access(writing: true) { db in try db.run("DELETE FROM credentials WHERE provider=?", [.text(provider)]) }
    }

    public func remove(_ provider: QuotaProvider) throws {
        try access(writing: true) { db in
            let q = try db.prepare("DELETE FROM credentials WHERE provider=?")
            try q.bind(.text(provider.rawValue), at: 1)
            _ = try q.next()
        }
    }
}
