import Foundation
import SQLite3
import Testing
@testable import TokenDogCore

private func withDirectory<T>(_ run: (URL) throws -> T) throws -> T {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TokenDog-tests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    return try run(directory)
}

private func create(_ url: URL) throws -> SQLiteConnection {
    try SQLiteConnection(url, flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
}

@Test func ledgerCommitsEventsAndPositionTogether() throws {
    try withDirectory { directory in
        let url = directory.appendingPathComponent("ledger.sqlite")
        let db = try UsageLedger(url: url)
        let event = UsageEvent(id: "id", source: .codex, sessionID: "s", model: "m", timestamp: Date(timeIntervalSince1970: 125),
                               input: 2, output: 5, cacheRead: 3, reasoning: 2, firstTokenMS: 8)
        let other = UsageEvent(id: "id", source: .dsh, sessionID: "s", reportedTotal: 0)
        try db.upsert([other])
        try db.upsert([event,event], fileKey: "codex:file", stamp: "1")
        let reopened = try UsageLedger(url: url)
        #expect(try reopened.events().contains(event))
        #expect(try reopened.events().count == 2)
        #expect(try reopened.stamp(for: "codex:file") == "1")

        let correction = UsageEvent(id: "id", source: .codex, sessionID: "s", input: 0, output: 0)
        let invalid = UsageEvent(id: "", source: .codex, sessionID: "s")
        #expect(throws: DatabaseError.self) { try reopened.upsert([correction,invalid], fileKey: "codex:file", stamp: "2") }
        #expect(try reopened.stamp(for: "codex:file") == "1")
        #expect(try reopened.events().contains(event))

        try reopened.upsert([correction], fileKey: "codex:file", stamp: "2")
        #expect(try reopened.events().contains(correction))
        try reopened.clear(source: .codex)
        #expect(try reopened.stamp(for: "codex:file") == nil)
        #expect(try reopened.events() == [other])
    }
}

@Test func snapshotSeesCommittedWALAndPreservesSourceFiles() throws {
    try withDirectory { directory in
        let url = directory.appendingPathComponent("sessions.db")
        let writer = try create(url)
        try writer.execute("""
            PRAGMA journal_mode=WAL;
            PRAGMA wal_autocheckpoint=0;
            CREATE TABLE sessions(id TEXT, working_directory TEXT, model TEXT);
            CREATE TABLE message_nodes(row_id INTEGER PRIMARY KEY,session_id TEXT,chat_message TEXT,created_at REAL);
            INSERT INTO sessions VALUES ('s','/example/project','adaptive');
            PRAGMA wal_checkpoint(TRUNCATE);
            INSERT INTO message_nodes VALUES
            (1,'s','{"role":"assistant","metadata":{"request_id":"r","generation_model":"one","metrics":{"input_tokens":6,"output_tokens":5,"cache_read_tokens":7,"total_time_ms":1000,"context_input_tokens":27,"ttft_ms":80,"tokens_per_sec":8}},"content":"PRIVATE_TEST_MARKER"}',1000),
            (2,'s','{"role":"assistant","metadata":{"request_id":"r","generation_model":"one","metrics":{"input_tokens":6,"output_tokens":5,"cache_read_tokens":7,"total_time_ms":1000,"context_input_tokens":27,"ttft_ms":80,"tokens_per_sec":8}}}',1000),
            (3,'s','{"role":"user","metadata":{"metrics":{"input_tokens":888}}}',1001);
            BEGIN IMMEDIATE;
            INSERT INTO message_nodes VALUES (4,'s','{"role":"assistant","metadata":{"metrics":{"input_tokens":7,"output_tokens":8}}}',1002);
            """)
        func fileBytes() throws -> [Data] {
            try ["","-wal","-shm"].map { try Data(contentsOf: URL(fileURLWithPath: url.path + $0)) }
        }
        let before = try fileBytes()
        let events = try DatabaseReaders.read(url, source: .devinCLI)
        #expect(try fileBytes() == before)
        #expect(events.count == 1)
        let event = try #require(events.first)
        #expect(event.total == 18)
        #expect(event.cacheRead == 7 && event.cacheWrite == 0)
        #expect(event.timestamp == Date(timeIntervalSince1970: 999))
        #expect(event.project == "/example/project")
        #expect(event.firstTokenMS == 80)
        #expect(event.reportedSpeed == 8 && event.contextTokens == 27 && event.contextWindow == nil)
        #expect(!String(decoding: try JSONEncoder().encode(events), as: UTF8.self).contains("PRIVATE_TEST_MARKER"))
        try writer.execute("""
            COMMIT;
            INSERT INTO message_nodes VALUES
            (5,'s','{"role":"assistant","metadata":{"request_id":"nulls","metrics":{"input_tokens":3,"output_tokens":14,"cache_read_tokens":null,"cache_creation_tokens":40549,"context_input_tokens":null}}}',1003),
            (6,'s','{"role":"assistant","metadata":{"request_id":"summary","num_tokens":9}}',1004);
            """)
        let rows = try DatabaseReaders.read(url, source: .devinCLI)
        #expect(rows.count == 4)
        // A null cache lane beside reported input and output is zero. A row without metrics stays unknown.
        let created = try #require(rows.first { $0.cacheWrite == 40549 })
        #expect(created.cacheRead == 0 && created.total == 40566)
        #expect(rows.first { $0.total == 15 }?.cacheRead == 0)
        let summary = try #require(rows.first { $0.input == nil })
        #expect(summary.output == 9 && summary.cacheRead == nil && summary.cacheWrite == nil)
    }
}

@Test func openCodeMergedStorageUsesOneRowPerMessage() throws {
    try withDirectory { directory in
        let url = directory.appendingPathComponent("opencode.db")
        let writer = try create(url)
        try writer.execute("""
            CREATE TABLE session(id TEXT PRIMARY KEY,directory TEXT);
            CREATE TABLE message(id TEXT PRIMARY KEY,session_id TEXT,data TEXT);
            CREATE TABLE session_v2(id TEXT PRIMARY KEY,directory TEXT);
            CREATE TABLE session_message(id TEXT PRIMARY KEY,session_id TEXT,type TEXT,data TEXT);
            INSERT INTO session VALUES ('s','/old');
            INSERT INTO session_v2 VALUES ('s','/new');
            INSERT INTO message VALUES
              ('shared','s','{"role":"assistant","tokens":{"input":900,"output":10}}'),
              ('legacy','s','{"role":"assistant","tokens":{"input":0,"output":0}}'),
              ('user','s','{"role":"user","tokens":{"input":999}}'),
              ('bad','s','invalid json');
            INSERT INTO session_message VALUES
              ('shared','s','assistant','{"model":{"id":"m","providerID":"go"},"time":{"created":1700000000000,"completed":1700000000300},"finish":"stop","tokens":{"input":10,"output":7,"reasoning":3,"cache":{"read":5,"write":2},"total":27}}');
            """)
        let events = try DatabaseReaders.read(url, source: .openCode)
        #expect(events.count == 2)
        let current = try #require(events.first { $0.id == "shared" })
        #expect(current.total == 27)
        #expect(current.output == 10)
        #expect(current.project == "/new")
        #expect(current.durationMS == 300 && current.outcome == .completed)
        #expect(current.provider == "go")
        #expect(events.first { $0.id == "legacy" }?.total == 0)
    }
}

@Test func zcodePreservesAttemptsAndCacheInclusion() throws {
    try withDirectory { directory in
        let url = directory.appendingPathComponent("zcode.sqlite")
        let writer = try create(url)
        try writer.execute("""
            CREATE TABLE session(id TEXT PRIMARY KEY,directory TEXT);
            INSERT INTO session VALUES('s','/project');
            CREATE TABLE model_usage(id TEXT PRIMARY KEY,logical_request_id TEXT,attempt_index INTEGER,session_id TEXT,
              model_id TEXT,provider_id TEXT,input_tokens INTEGER,output_tokens INTEGER,cache_read_input_tokens INTEGER,
              cache_creation_input_tokens INTEGER,reasoning_tokens INTEGER,provider_total_tokens INTEGER,
              started_at INTEGER, duration_ms INTEGER,time_to_first_token_ms INTEGER);
            INSERT INTO model_usage VALUES
              ('u1','req',0,'s','m','account:bigmodel-start-plan',20,10,12,3,4,30,1700000000000,100,15),
              ('u2','req',1,'s','m','account:bigmodel-start-plan',5,6,12,3,4,30,1700000000300,100,15);
            ALTER TABLE model_usage ADD COLUMN status TEXT;
            ALTER TABLE model_usage ADD COLUMN cancelled_by_user INTEGER;
            UPDATE model_usage SET status='completed';
            UPDATE model_usage SET cancelled_by_user=1 WHERE id='u2';
            """)
        let events = try DatabaseReaders.read(url, source: .zcode)
        #expect(events.count == 2)
        #expect(events.map(\.input) == [5,5])
        #expect(events.map(\.output) == [10,10])
        #expect(events.map(\.total) == [30,30])
        #expect(events.map(\.outcome) == [.completed, .cancelled])
        #expect(events.allSatisfy { $0.provider == "account:bigmodel-start-plan" && $0.project == "/project" })
    }
}

@Test func zcodeGoUsesOneSourceRecordAcrossImportsMigrationAndSubscriptionWindows() throws {
    try withDirectory { directory in
        let source = directory.appending(path: "source.sqlite")
        let ledgerURL = directory.appending(path: "ledger.sqlite")
        let start = try Date.ISO8601FormatStyle().parse("2026-11-14T12:00:00Z")
        let window = DateInterval(start: start, duration: 3600)
        let writer = try create(source)
        try writer.execute("""
            CREATE TABLE model_usage(id TEXT PRIMARY KEY,session_id TEXT,provider_id TEXT,model_id TEXT,
                started_at INTEGER,input_tokens INTEGER,output_tokens INTEGER,cache_read_input_tokens INTEGER);
            INSERT INTO model_usage VALUES('attempt','s','opencode-go-responses','glm-5.3-flash',
                \(Int(start.timeIntervalSince1970) * 1000),1000000,0,0);
            """)
        let rows = try DatabaseReaders.read(source, source: .zcode)
        let event = try #require(rows.first)
        #expect(rows.count == 1 && event.provider == "opencode-go-responses" && event.source == .zcode)

        func verify(_ ledger: UsageLedger) throws {
            let total = try ledger.totals()
            #expect(total.events == 1 && total.tokens == 1_000_000 && total.usd == 0.15)
            #expect(try ledger.totals(.init(source: .zcode)).events == 1)
            #expect(try ledger.totals(.init(source: .openCode)).events == 0)
            #expect(try ledger.totals(.init(source: .dsh)).events == 0)
            let detail = try #require(ledger.details().first)
            #expect(detail.estimate?.sourceURL.path.hasSuffix("/opencode-go/models/glm-5.3-flash.toml") == true)
            #expect(detail.event.provider == event.provider)
            for interval in [window, DateInterval(start: start, duration: 60)] {
                let go = try ledger.subscriptionUsage(plan: .openCodeGo, interval: interval)
                #expect(go.confirmed.requests == 1 && go.confirmed.records == 1 && go.confirmed.tokens == total.tokens)
                #expect(go.confirmed.usd == total.usd && go.confirmed.cny == nil && go.unattributed.records == 0)
                #expect(go.tools.count == 1 && go.tools["zcode"]?.records == 1)
            }
            #expect(try ledger.subscriptionUsage(plan: .glmDomestic, interval: window).confirmed.records == 0)
        }
        do {
            let ledger = try UsageLedger(url: ledgerURL)
            try ledger.upsert(rows)
            try ledger.upsert(rows)
            try verify(ledger)
            try ledger.db.execute("UPDATE event_facts SET channel='other',currency='CNY',amount=1,price_exact='1',price_version='2026.11.r5.3'")
            try LedgerProjection.flush(ledger.db)
            try LedgerProjection.save(ledger.db, "catalog", "2026.11.r5.3/" + PriceBook.updates.version)
            #expect(try ledger.subscriptionUsage(plan: .openCodeGo, interval: window).confirmed.records == 0)
        }
        for _ in 0..<2 { try verify(UsageLedger(url: ledgerURL)) }
    }
}

@Test func refusesChangingOrUnknownSQLiteSource() throws {
    try withDirectory { directory in
        let url = directory.appendingPathComponent("unknown.sqlite")
        let writer = try create(url)
        try writer.execute("CREATE TABLE other(id INTEGER)")
        #expect(throws: DatabaseError.self) { try DatabaseReaders.read(url, source: .openCode) }
        try Data("active journal".utf8).write(to: URL(fileURLWithPath: url.path + "-journal"))
        #expect(throws: DatabaseError.self) { try DatabaseReaders.read(url, source: .openCode) }
        #expect(!FileManager.default.fileExists(atPath: url.path + "-shm"))
    }
}

@Test func checkpointedSourceDoesNotAcquireNewSidecars() throws {
    try withDirectory { directory in
        let url = directory.appendingPathComponent("snapshot.sqlite")
        do {
            let writer = try create(url)
            try writer.execute("PRAGMA journal_mode=WAL; CREATE TABLE checks(n); INSERT INTO checks VALUES(3); PRAGMA wal_checkpoint(TRUNCATE);")
        }
        let manager = FileManager.default
        for suffix in ["-wal","-shm"] where manager.fileExists(atPath: url.path + suffix) {
            try manager.removeItem(atPath: url.path + suffix)
        }
        let result = try SQLiteSourceSnapshot.read(url) { db in
            let item = try db.prepare("SELECT n FROM checks")
            _ = try item.next()
            return item.integer(0)
        }
        #expect(result == 3)
        #expect(!manager.fileExists(atPath: url.path + "-wal"))
        #expect(!manager.fileExists(atPath: url.path + "-shm"))
    }
}

@Test func legacyCodexQuotaChoosesOneObservationAndClearsOnlyCodex() throws {
    try withDirectory { directory in
        let url = directory.appendingPathComponent("ledger.sqlite")
        let db = try UsageLedger(url: url)
        func window(_ slot: String, _ n: Int, _ percent: Double) -> CodexQuotaWindow {
            CodexQuotaWindow(limitID: "codex", label: nil, slot: slot, usedPercent: percent,
                             windowMinutes: 300, resetsAt: nil, observedAt: Date(timeIntervalSince1970: Double(n)))
        }
        try db.upsert([], fileKey: "codex:first", stamp: "1", quotas: [window("weekly",12,70), window("daily",10,0)])
        try db.upsert([], fileKey: "codex:second", stamp: "2", quotas: [window("weekly",12,71),window("weekly",8,15)])
        let read = try db.codexQuotaWindows()
        #expect(read.count == 1)
        #expect(read.first { $0.slot == "weekly" }?.usedPercent == 71)
        #expect(read.allSatisfy { $0.slot != "daily" })
        try db.clear(source: .dsh)
        #expect(try db.codexQuotaWindows() == read)
        try db.clear(source: .codex)
        #expect(try db.codexQuotaWindows().isEmpty)
        #expect(try db.stamp(for: "codex:first") == nil)
    }
}

@Test func sourceSnapshotNeverFollowsSymlinkedFilesOrSidecars() throws {
    try withDirectory { directory in
        let source = directory.appendingPathComponent("store.sqlite")
        let writer = try create(source)
        try writer.execute("CREATE TABLE sample(n)")
        let symlink = directory.appendingPathComponent("alias.sqlite")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: source)
        #expect(throws: DatabaseError.self) { try SQLiteSourceSnapshot.read(symlink) { _ in true } }
        let sentinel = directory.appendingPathComponent("detached-file")
        try Data([1,2,3]).write(to: sentinel)
        try FileManager.default.createSymbolicLink(atPath: source.path + "-wal", withDestinationPath: sentinel.path)
        #expect(throws: DatabaseError.self) { try SQLiteSourceSnapshot.read(source) { _ in true } }
        #expect(try Data(contentsOf: sentinel) == Data([1,2,3]))
    }
}

@Test func normalServiceRefreshFollowsWALAndRetainsRemovedSourceHistory() async throws {
    try await withAsyncDirectory { directory in
        let file = directory.appendingPathComponent("opencode.db")
        let ledgerURL = directory.appendingPathComponent("ledger.sqlite")
        let source = LocalSource(kind: .openCode, url: file)
        let service = try TokenDogService(databaseURL: ledgerURL)
        do {
            let writer = try create(file)
            try writer.execute("""
                PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;
                CREATE TABLE message(id TEXT PRIMARY KEY,session_id TEXT,data TEXT);
                INSERT INTO message VALUES('1','s','{"role":"assistant","tokens":{"input":1,"output":2}}');
                """)
            let first = try await service.refresh(source)
            #expect(first.imported == 1 && first.filesFailed == 0)
            let repeated = try await service.refresh(source)
            #expect(repeated.filesSkipped == 1)
            try writer.execute("""
                INSERT INTO message VALUES('2','s','{"role":"assistant","tokens":{"input":3,"output":4}}');
                """)
            let update = try await service.refresh(source)
            #expect(update.filesRead == 1 && update.filesFailed == 0)
            #expect(try await service.events().compactMap(\.total).reduce(0,+) == 10)
        }
        try FileManager.default.removeItem(at: file)
        let reopened = try TokenDogService(databaseURL: ledgerURL)
        let missing = try await reopened.refresh(source)
        #expect(missing.missingPreviouslySeen == 1)
        #expect(try await reopened.events().count == 2)
        try await reopened.clear(source: .openCode)
        #expect(try await reopened.events().isEmpty)
    }
}

private func withAsyncDirectory<T>(_ run: (URL) async throws -> T) async throws -> T {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("TokenDog-service-tests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    return try await run(dir)
}
