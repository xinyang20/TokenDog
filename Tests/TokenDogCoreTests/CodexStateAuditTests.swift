import Foundation
import SQLite3
import Testing
@testable import TokenDogCore

@Test func codexStateAuditComparesOnlyFullThreadEvidenceWithoutAddingStateTotals() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("TokenDog-audit-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("state_5.sqlite")
    let writer = try SQLiteConnection(url, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
    try writer.execute("""
        PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;
        CREATE TABLE threads(id TEXT PRIMARY KEY,tokens_used INTEGER,cwd TEXT,title TEXT);
        INSERT INTO threads VALUES ('exact',0,'/p','PRIVATE'),('changed',11,NULL,'PRIVATE'),('not-scanned',4,NULL,'PRIVATE'),
                                  ('unknown-db',NULL,NULL,'PRIVATE'),('partial',9,NULL,'PRIVATE'),('both-missing',NULL,NULL,'PRIVATE');
        BEGIN IMMEDIATE; INSERT INTO threads VALUES ('uncommitted',88,NULL,'PRIVATE');
        """)
    func bytes() throws -> [Data] { try ["","-wal","-shm"].map { try Data(contentsOf: URL(fileURLWithPath: url.path+$0)) } }
    let before = try bytes()
    var events = [("exact",0),("changed",8),("unknown-db",3),("partial",5),("not-indexed",6)].map {
        UsageEvent(id: $0.0, source: .codex, sessionID: $0.0, reportedTotal: $0.1)
    }
    events += [UsageEvent(id:"missing",source:.codex,sessionID:"partial"),
               UsageEvent(id:"unrelated",source:.dsh,sessionID:"exact",reportedTotal:200)]
    let audit = try CodexStateAudit.compare(stateDatabase: url, events: events)
    let rows = Dictionary(uniqueKeysWithValues: audit.map { ($0.id,$0) })
    #expect(rows.count == 7)
    #expect(rows["exact"]?.status == .matched)
    #expect(rows["changed"]?.difference == -3)
    #expect(rows["not-scanned"]?.status == .noDetails)
    #expect(rows["unknown-db"]?.status == .noStateCount)
    #expect(rows["partial"]?.status == .incompleteDetails)
    #expect(rows["partial"]?.difference == nil)
    #expect(rows["not-indexed"]?.status == .noStateRow)
    #expect(rows["both-missing"]?.status == .neitherCountNorDetails)
    #expect(try bytes() == before)
    #expect(rows["uncommitted"] == nil)
}
