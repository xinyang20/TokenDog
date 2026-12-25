import Foundation
import SQLite3
import Testing
@testable import TokenDogCore

private let macOS15 = OperatingSystemVersion(majorVersion: 15, minorVersion: 2, patchVersion: 0)

private func manifest(version: String = "0.0.5", minimum: String = "0.0.1", system: String = "14.0", schema: Int = 1,
                      download: String? = nil, releases: [String] = ["0.0.3", "0.0.5", "0.0.4"]) throws -> Data {
    try JSONSerialization.data(withJSONObject: [
        "schema": schema, "version": version, "publishedAt": "2027-01-05T08:00:00Z", "minimumVersion": minimum, "minimumSystem": system,
        "download": download ?? "https://github.com/xinyang20/TokenDog/releases/download/v\(version)/TokenDog.dmg",
        "releases": releases.map { ["version": $0, "notes": ["zh-Hans": ["中文 " + $0], "en": ["English " + $0]]] },
    ])
}

@Test func releaseVersionsCompareByNumber() throws {
    let older = try #require(ReleaseVersion("0.0.9")), newer = try #require(ReleaseVersion("0.0.10"))
    #expect(older < newer)
    for text in ["", "1.2", "1.2.3.4", "v1.2.3", "1.2.x", "1..3", "-1.0.0", "1.0.٣"] { #expect(ReleaseVersion(text) == nil, "\(text)") }
}

@Test func minimumVersionDecidesWhetherAnUpdateIsRequired() throws {
    let update = try AppUpdate(data: manifest(minimum: "0.0.4"))
    func status(_ current: String, _ system: OperatingSystemVersion = macOS15) -> AppUpdate.Status {
        update.status(current: ReleaseVersion(current)!, system: system)
    }
    #expect(status("0.0.3") == .required)
    #expect(status("0.0.4") == .optional)
    #expect(status("0.0.5") == .current)
    #expect(status("0.0.6") == .current)
    #expect(status("0.0.3", .init(majorVersion: 13, minorVersion: 7, patchVersion: 0)) == .unsupported)
    #expect(update.notes(since: ReleaseVersion("0.0.3")!).map(\.version.description) == ["0.0.5", "0.0.4"])
}

@Test func releaseNotesFollowTheInterfaceLanguage() throws {
    let notes = try #require(AppUpdate(data: manifest()).notes(since: ReleaseVersion("0.0.4")!).first)
    #expect(notes.lines(for: "zh-Hans") == ["中文 0.0.5"])
    #expect(notes.lines(for: "zh-Hant") == ["中文 0.0.5"])
    #expect(notes.lines(for: "de") == ["English 0.0.5"])
}

@Test func untrustedManifestsAreRejected() throws {
    let bad = [
        try manifest(schema: 2), try manifest(version: "0.0"), try manifest(minimum: "0.0.6"), try manifest(system: "14.x"),
        try manifest(download: "https://example.com/TokenDog.dmg"),
        try manifest(download: "https://github.com/xinyang20/TokenDog/releases/download/v0.0.4/TokenDog.dmg"),
        Data("not json".utf8), Data(count: AppUpdate.sizeLimit + 1),
    ]
    for data in bad { #expect(throws: AppUpdateError.invalid) { try AppUpdate(data: data) } }
    #expect(GitHubRedirect.allows(URL(string: "https://release-assets.githubusercontent.com/a")))
    for text in ["http://github.com/a", "https://github.com.example.com/a", "https://evilgithubusercontent.com/a"] {
        #expect(!GitHubRedirect.allows(URL(string: text)), "\(text)")
    }
}

private func ledgerFolder(_ run: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "TokenDog-backup-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer {
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        try? FileManager.default.removeItem(at: folder)
    }
    try run(folder)
}

/// Rewinds a current ledger to the structure shipped in 0.0.2.
private func makeVersion15(_ url: URL) throws {
    let ledger = try UsageLedger(url: url)
    try ledger.upsert([UsageEvent(id: "kept", source: .codex, sessionID: "s", input: 2, output: 5)])
    try ledger.db.execute("ALTER TABLE events DROP COLUMN codex_credits; ALTER TABLE event_facts DROP COLUMN codex_credits; PRAGMA user_version=15")
}

private func version(_ url: URL) throws -> Int { try SQLiteConnection(url, flags: SQLITE_OPEN_READONLY).userVersion() }

@Test func upgradingLedgerKeepsABackupOfTheOldStructure() throws {
    try ledgerFolder { folder in
        let url = folder.appending(path: "usage.sqlite")
        _ = try UsageLedger(url: url)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "Backups").path))
        try makeVersion15(url)

        let upgraded = try UsageLedger(url: url)
        #expect(try upgraded.events().map(\.id) == ["kept"])
        #expect(try version(url) == UsageLedger.schemaVersion)
        let backup = try #require(LedgerBackup.existing(for: url).first)
        #expect(try version(backup) == 15)
        let row = try SQLiteConnection(backup, flags: SQLITE_OPEN_READONLY).prepare("SELECT id FROM events")
        #expect(try row.next())
        #expect(row.text(0) == "kept")
        #expect(try FileManager.default.attributesOfItem(atPath: backup.path)[.posixPermissions] as? Int == 0o600)

        _ = try UsageLedger(url: url)
        #expect(try LedgerBackup.existing(for: url).count == 1)
        for second in 1...3 { try LedgerBackup.save(upgraded.db, version: 16, beside: url, now: .now.addingTimeInterval(Double(second) * 60)) }
        #expect(try LedgerBackup.existing(for: url).count == LedgerBackup.kept)
        #expect(try LedgerBackup.existing(for: url).allSatisfy { $0.lastPathComponent.hasSuffix("-v16.sqlite") })
    }
}

@Test func ledgerStaysUntouchedWhenBackupFailsOrVersionIsNewer() throws {
    try ledgerFolder { folder in
        let url = folder.appending(path: "usage.sqlite")
        try makeVersion15(url)
        // A file where the folder should be stands in for a full or read-only disk.
        try Data().write(to: folder.appending(path: "Backups"))
        #expect(throws: LedgerOpenIssue.backupFailed) { try UsageLedger(url: url) }
        #expect(try version(url) == 15)

        try SQLiteConnection(url, flags: SQLITE_OPEN_READWRITE).execute("PRAGMA user_version=\(UsageLedger.schemaVersion + 1)")
        #expect(throws: LedgerOpenIssue.savedByNewerVersion) { try UsageLedger(url: url) }
        #expect(try version(url) == UsageLedger.schemaVersion + 1)
    }
}
