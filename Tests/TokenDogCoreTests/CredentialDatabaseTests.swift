import Foundation
import Testing
@testable import TokenDogCore

@Test func credentialDatabaseReopensAndRejectsModifiedCiphertext() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = CredentialDatabase(directory: dir)
    let secret = Data("fixture-credential-with-organization".utf8)
    try db.store(secret, for: .go)
    #expect(try CredentialDatabase(directory: dir).read(.go) == secret)
    let path = dir.appending(path: "credentials.sqlite")
    #expect(try Data(contentsOf: path).range(of: secret) == nil)
    #expect(try FileManager.default.attributesOfItem(atPath: dir.appending(path: "installation.key").path)[.posixPermissions] as? Int == 0o600)
    let original = try Data(contentsOf: path)
    #expect(!original.starts(with: Data("SQLite format 3".utf8)))
    var modified = original
    modified[modified.count - 1] ^= 1
    try modified.write(to: path)
    #expect(throws: (any Error).self) { try db.read(.go) }
    #expect(throws: (any Error).self) { try db.store(secret, for: .devin) }
    try original.write(to: path)
    try db.store(secret, for: .devin, removeLegacyAfterSave: true)
    #expect(try db.needsLegacyCleanup(.devin))
    try db.markLegacyRemoved(.devin)
    #expect(try !db.needsLegacyCleanup(.devin))
    try db.remove(.go)
    #expect(try db.read(.go) == nil)
    #expect(try db.read(.devin) == secret)
}

@Test(arguments: [0, 8, 32]) func resetPreservesUndecryptableImageAndAllowsNewCredentials(keyLength: Int) throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = CredentialDatabase(directory: dir)
    let data = Data("old fixture".utf8)
    try db.store(data, for: .go)
    let original = try Data(contentsOf: dir.appending(path: "credentials.sqlite"))
    let key = dir.appending(path: "installation.key")
    if keyLength == 0 { try FileManager.default.removeItem(at: key) }
    else { try Data(repeating: 42, count: keyLength).write(to: key) }
    #expect(throws: CredentialRecoveryError.cannotDecrypt) { try db.read(.go) }
    #expect(throws: CredentialRecoveryError.cannotDecrypt) { try db.store(data, for: .devin) }
    let backup = try db.resetUnreadable()
    #expect(try Data(contentsOf: backup) == original)
    #expect(try db.read(.go) == nil)
    let replacement = Data("new fixture".utf8)
    try db.store(replacement, for: .devin)
    #expect(throws: CredentialRecoveryError.resetNotNeeded) { try db.resetUnreadable() }
    #expect(try CredentialDatabase(directory: dir).read(.devin) == replacement)
}

@Test func retiredCredentialsAreRemovedWithoutCreatingAVault() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = CredentialDatabase(directory: dir)
    try db.removeRetired("geminiWeb")
    #expect(!FileManager.default.fileExists(atPath: dir.appending(path: "credentials.sqlite").path))
    try db.store(Data("kept".utf8), for: .go)
    try db.cacheCursorToken("retired-fixture")
    try db.removeRetired("cursor-access-token")
    #expect(try db.cursorAccessToken() == nil)
    #expect(try db.read(.go) == Data("kept".utf8))
}
