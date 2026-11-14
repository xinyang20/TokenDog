import Foundation
import SQLite3
import Testing
@testable import TokenDogCore

private func cursorDirectory<T>(_ run: (URL) throws -> T) throws -> T {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("TokenDog-Cursor-tests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    return try run(directory)
}

@Test func cursorNativeIdentityMatchesExportsAndKeepsUncertainRowsForReview() throws {
    try cursorDirectory { directory in
        let cache = directory.appendingPathComponent("usage.json")
        let csv = directory.appendingPathComponent("usage.csv")
        try """
            {"usageEventsDisplay":[
            {"usageEventId":"a","conversationId":"c","timestamp":"1767225600500","model":"default","tokenUsage":{"inputTokens":4,"outputTokens":2,"cacheReadTokens":1}},
            {"usageEventId":"a","conversationId":"c","timestamp":"1767225600500","model":"default","tokenUsage":{"inputTokens":4,"outputTokens":2,"cacheReadTokens":1}}
            ]}
            """.write(to: cache, atomically: true, encoding: .utf8)
        try """
            Date,Usage Event ID,Model,Input (w/o Cache Write),Output Tokens,Total Tokens
            2026-01-01T00:00:00Z,a,auto,4,2,7
            2026-01-01T00:00:00Z,,auto,4,2,7
            2026-01-04T00:00:00Z,,auto,1,2,3
            """.write(to: csv, atomically: true, encoding: .utf8)
        let all = try CursorReader.read(csv) + CursorReader.read(cache)
        let result = CursorReader.reconcile(all, projects: ["c":"/work/project"])
        #expect(result.events.count == 2)
        #expect(result.pending.count == 1)
        #expect(result.events.compactMap(\.total).reduce(0,+) == 10)
        #expect(result.events.first { $0.sessionID == "c" }?.model == "Cursor Auto")
        #expect(result.events.first { $0.sessionID == "c" }?.project == "/work/project")

        let start = Date(timeIntervalSince1970: 1767225600)
        let selected = CursorReader.reconcile(all, projects: ["c":"/work/project"], preferredCSV: csv,
                                              coverage: DateInterval(start: start, duration: 86400 * 10))
        #expect(selected.events.count == 3)
        #expect(selected.events.filter { $0.total == 7 }.count == 2)
        #expect(selected.events.first { $0.sessionID == "c" }?.project == "/work/project")
    }
}

@Test func cursorJSONOmitsZeroCountsWhileCSVCellsStayAsExported() throws {
    try cursorDirectory { directory in
        let cache = directory.appendingPathComponent("usage.json")
        let csv = directory.appendingPathComponent("usage.csv")
        try """
            {"usageEventsDisplay":[
            {"usageEventId":"read-omitted","timestamp":"1767225600000","model":"claude-opus-4-7-max","isTokenBasedCall":true,"tokenUsage":{"inputTokens":6,"outputTokens":168,"cacheWriteTokens":16201}},
            {"usageEventId":"empty","timestamp":"1767225601000","model":"composer-2-fast","isTokenBasedCall":true,"tokenUsage":{}},
            {"usageEventId":"untokenized","timestamp":"1767225602000","model":"grok-bot-automation","isTokenBasedCall":false},
            {"usageEventId":"unstated","timestamp":"1767225603000","model":"grok-bot-automation"},
            {"usageEventId":"malformed","timestamp":"1767225604000","model":"m","tokenUsage":{"inputTokens":"x","outputTokens":2}},
            {"usageEventId":"metered","timestamp":"1767225605000","model":"m","tokenUsage":{"inputTokens":5,"outputTokens":2}}
            ]}
            """.write(to: cache, atomically: true, encoding: .utf8)
        let rows = try CursorReader.read(cache).sorted { $0.timestamp! < $1.timestamp! }
        #expect(rows.map(\.input) == [6, 0, 0, nil, nil, 5])
        #expect(rows.map(\.output) == [168, 0, 0, nil, 2, 2])
        #expect(rows.map(\.cacheRead) == [0, 0, 0, nil, 0, 0])
        #expect(rows.map(\.cacheWrite) == [16201, 0, 0, nil, 0, 0])
        #expect(rows.map(\.total) == [16375, 0, 0, nil, nil, 7])
        #expect(PriceBook.estimate(rows[0])?.amount == Decimal(string: "0.10548625"))
        #expect(CursorActivity.grokBotSessions(in: rows).isEmpty)

        try """
            Date,Usage Event ID,Model,Input (w/o Cache Write),Output Tokens,Total Tokens
            2026-01-01T00:00:02Z,untokenized,grok-bot-automation,4,3,7
            2026-01-01T00:00:05Z,metered,m,0,0,0
            """.write(to: csv, atomically: true, encoding: .utf8)
        let exported = try CursorReader.read(csv)
        #expect(exported.allSatisfy { $0.cacheRead == nil && $0.cacheWrite == nil })
        // Both lanes name the same events. A zero reading does not displace a metered one.
        let merged = CursorReader.reconcile(rows + exported).events.sorted { $0.timestamp! < $1.timestamp! }
        #expect(merged.count == 6 && merged.map(\.total) == [16375, 0, 7, nil, nil, 7])
    }
}

@Test func cursorRevisedIdlessCSVDoesNotAddToEarlierVersion() throws {
    try cursorDirectory { directory in
        let file = directory.appendingPathComponent("usage.csv")
        func revision(_ output: Int, _ revision: Double) throws -> [UsageEvent] {
            try "Date,Model,Output Tokens,Total Tokens\n2026-01-01T00:00:00Z,m,\(output),\(output)\n"
                .write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: revision)], ofItemAtPath: file.path)
            return try CursorReader.read(file)
        }
        let older = try revision(10,100), latest = try revision(12,200)
        let ledger = try UsageLedger(url: directory.appendingPathComponent("ledger.sqlite"))
        let fileKey = "cursor:" + file.path
        try ledger.upsert(older, fileKey: fileKey, stamp: "1")
        try ledger.upsert(latest, fileKey: fileKey, stamp: "2")
        try ledger.upsert(latest, fileKey: fileKey, stamp: "2")
        try FileManager.default.removeItem(at: file)
        #expect(try ledger.knownFileKeys(for: .cursor) == [fileKey])
        let result = CursorReader.reconcile(try ledger.events())
        #expect(result.events.map(\.total) == [12])
        #expect(result.pending.isEmpty)
    }
}

@Test func cursorWorkspaceIndexMatchesOnlyConfirmedLocalFolders() throws {
    try cursorDirectory { directory in
        let user = directory.appendingPathComponent("User")
        let global = user.appendingPathComponent("globalStorage")
        try FileManager.default.createDirectory(at: global, withIntermediateDirectories: true)
        let workspace = user.appendingPathComponent("workspaceStorage/test-123")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        try #"{"folder":"file:///local/Project%20A"}"#.write(to: workspace.appendingPathComponent("workspace.json"), atomically: true, encoding: .utf8)
        let db = try SQLiteConnection(global.appendingPathComponent("state.vscdb"), flags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        try db.execute("""
            CREATE TABLE composerHeaders(composerId TEXT,workspaceId TEXT);
            INSERT INTO composerHeaders VALUES('matched','test-123'),('absent','not-found'),('escape','../../private'),
                ('ambiguous','test-123'),('ambiguous','another-workspace');
            """)
        #expect(try CursorWorkspaceIndex.load(userDirectory: user) == ["matched": "/local/Project A"])
    }
}

@Test func botActivityUsesProductOrSessionEvidenceWithoutInventingTokenOrModel() throws {
    try cursorDirectory { directory in
        let file = directory.appendingPathComponent("unified.csv")
        try """
            Date,Product,Type,Model,Cost,Conversation ID
            2026-01-01T00:00:00Z,Grok Bot,Included,,,chat-one
            2026-01-01T00:02:00Z,Cursor,Included,Grok 4.7,,ordinary
            """.write(to: file, atomically: true, encoding: .utf8)
        let rows = try CursorReader.read(file)
        #expect(rows.count == 2)
        #expect(rows.allSatisfy { $0.total == nil })
        let additional = [
            UsageEvent(id: "1", source: .cursor, sessionID: "model-only", model: "grok-bot-medium", reportedTotal: 2),
            UsageEvent(id: "2", source: .cursor, sessionID: "model-only", model: "claude"),
            UsageEvent(id: "3", source: .cursor, sessionID: "none", model: "grok-bot-medium", reportedTotal: 0),
            UsageEvent(id: "4", source: .cursor, sessionID: "sand-subagent-test", model: "claude"),
            UsageEvent(id: "5", source: .openCode, sessionID: "not-cursor", model: "grok-bot-medium", reportedTotal: 100)
        ]
        #expect(CursorActivity.grokBotSessions(in: rows + additional) == ["chat-one","model-only","sand-subagent-test"])
    }
}
