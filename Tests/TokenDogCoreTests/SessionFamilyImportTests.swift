import Foundation
import SQLite3
import Testing
@testable import TokenDogCore

struct SessionFamilyImportTests {
    private func temporaryDirectory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    // Positive scalar and length-delimited protobuf fields in synthetic agy records.
    private func varint(_ number: Int) -> [UInt8] {
        var n = number, bytes = [UInt8]()
        while n >= 128 {
            bytes.append(UInt8(n & 127) | 128)
            n >>= 7
        }
        return bytes + [UInt8(n)]
    }
    private func scalar(_ field: Int, _ value: Int) -> [UInt8] { varint(field * 8) + varint(value) }
    private func bytes(_ field: Int, _ value: [UInt8]) -> [UInt8] { varint(field * 8 + 2) + varint(value.count) + value }
    private func text(_ field: Int, _ value: String) -> [UInt8] { bytes(field, Array(value.utf8)) }
    private func blob(_ bytes: [UInt8]) -> String { "X'" + bytes.map { String(format: "%02x", $0) }.joined() + "'" }

    @Test func agyReadsMessagesOnDemandAndEnrichesExistingRequests() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let root = folder.appending(path: "antigravity/conversations")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let child = UUID().uuidString.lowercased(), parent = UUID().uuidString.lowercased()
        let file = root.appending(path: child + ".db")
        let db = try SQLiteConnection(file, flags: SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE)
        let usage = scalar(2, 10) + scalar(3, 8) + scalar(5, 90)
        let clock = bytes(11, scalar(2, 250_000_000)) + bytes(12, scalar(1, 2))
        let chat = bytes(4, usage) + bytes(9, bytes(10, scalar(4, 200))) + clock
        let user = bytes(3, text(1, "hello ")) + bytes(3, text(1, "world"))
        let answer = text(1, "draft") + text(3, "hidden") + text(8, "final")
        try db.execute("""
            CREATE TABLE gen_metadata(idx INTEGER, data BLOB);
            CREATE TABLE trajectory_metadata_blob(data BLOB);
            CREATE TABLE steps(idx INTEGER,step_type INTEGER,step_payload BLOB);
            INSERT INTO gen_metadata VALUES(0,\(blob(bytes(1, chat))));
            INSERT INTO trajectory_metadata_blob VALUES(\(blob(text(5, parent))));
            INSERT INTO steps VALUES(3,15,\(blob(bytes(20, answer)))),(2,99,X'00'),(1,14,\(blob(bytes(19, user))));
            """)
        // An unselected 4 MiB field may precede a perfectly valid generation.
        try db.execute("UPDATE gen_metadata SET data=CAST(X'4280808002' || zeroblob(4194304) || data AS BLOB)")
        let source = LocalSource(kind: .antigravity, url: folder)
        let page = try await SessionTranscript.read(source: source, sessionID: child)
        #expect(page.messages.map(\.role) == ["user", "assistant"])
        #expect(page.messages.map(\.text) == ["hello world", "final"])
        let observed = try AntigravityReader.observation(file)
        #expect(observed.sessions.first?.isSubagent == true && observed.sessions.first?.parentID == parent)
        let e = try #require(observed.events.first)
        #expect(e.contextWindow == 200 && e.contextTokens == 100 && e.firstTokenMS == 250)
        #expect(e.durationMS == 2250 && e.generationRate == 4 && e.total == 108)
        let ledger = try UsageLedger(url: folder.appending(path: "usage.sqlite"))
        var old = e
        old.contextWindow = nil; old.contextTokens = nil; old.firstTokenMS = nil; old.durationMS = nil
        try ledger.upsert([old])
        try ledger.upsert([e], fileKey: "antigravity:cli", stamp: "1", sessions: observed.sessions)
        try ledger.upsert([old], fileKey: "antigravity:ide", stamp: "1")
        #expect(try ledger.events() == [e])
        #expect(try ledger.requestStatistics(.init()).peakWindowRatio == 0.5)
    }

    @Test func codexHeaderIdentifiesSpawnedWorkersButKeepsUserForkIndependent() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "rollout-test.jsonl")
        func header(_ payload: String) throws -> SessionMetadata? {
            let json = #"{"type":"session_meta","payload":\#(payload)}"#
            try Data(json.utf8).write(to: file)
            return try LogReaders.codexLineage(file).first
        }
        let spawned = try header(#"{"id":"child","source":{"subagent":{"thread_spawn":{"parent_thread_id":"parent"}}}}"#)
        #expect(spawned?.parentID == "parent" && spawned?.isSubagent == true)
        let orphan = try header(#"{"id":"child","source":{"subagent":"review"}}"#)
        #expect(orphan?.isSubagent == true && orphan?.parentID == nil)
        #expect(try header(#"{"id":"user-fork","thread_source":"user","forked_from_id":"parent"}"#) == nil)
    }

    @Test func devinSharedHistoryAndDesktopTotalsAreCountedOnce() async throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "sessions.db")
        let db = try SQLiteConnection(file, flags: SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE)
        try db.execute("""
            CREATE TABLE sessions(id TEXT,main_chain_id INTEGER);
            CREATE TABLE subagent_heads(session_id TEXT,agent_id TEXT,chain_node_id INTEGER);
            CREATE TABLE message_nodes(session_id TEXT,node_id INTEGER,parent_node_id INTEGER,chat_message TEXT);
            INSERT INTO sessions VALUES('main',2);
            INSERT INTO subagent_heads VALUES('main','worker',3);
            INSERT INTO message_nodes VALUES('main',1,NULL,'{"role":"user","content":"shared"}'),
              ('main',2,1,'{"role":"assistant","content":"main answer"}'),
              ('main',3,1,'{"role":"assistant","content":"child answer","metadata":{"request_id":"r","metrics":{"input_tokens":7,"output_tokens":3}}}');
            """)
        let rows = try DatabaseReaders.read(file, source: .devinCLI)
        let meta = try SessionMetadataReader.readDatabase(file, source: .devinCLI)
        let branch = meta.first { $0.isSubagent }
        let child = try #require(branch)
        #expect(rows.count == 1 && rows.first?.sessionID == child.id && child.parentID == "main")
        let source = LocalSource(kind: .devinCLI, url: file)
        #expect(try await SessionTranscript.read(source: source, sessionID: "main").messages.map(\.text) == ["shared", "main answer"])
        #expect(try await SessionTranscript.read(source: source, sessionID: child.id).messages.map(\.text) == ["child answer"])
        let ledger = try UsageLedger(url: folder.appending(path: "usage.sqlite"))
        try ledger.upsert([UsageEvent(id: "desktop", source: .devinDesktop, sessionID: "main", reportedTotal: 10)])
        try ledger.upsert(rows, fileKey: "devinCLI:fixture", stamp: "2", sessions: meta)
        #expect(try ledger.totals().tokens == 10)
        let families = try ledger.sessionFamilies(.init(), search: "worker", sort: .recent, limit: 1, offset: 0).families
        #expect(families.first?.main.metadata.id == "main" && families.first?.children.first?.metadata.id == child.id)
        #expect(try ledger.session(source: .devinCLI, id: "main")?.totals.events == 0)
    }

    @Test func ambiguousAncestryLeavesSessionsVisible() throws {
        func row(_ id: String, parent: String?) -> LedgerSession {
            .init(metadata: .init(source: .antigravity, id: id, parentID: parent, role: "subagent"), totals: .init())
        }
        let rows = [row("cycle-a", parent: "cycle-b"), row("cycle-b", parent: "cycle-a"),
                    row("orphan", parent: "absent"), row("unknown-parent", parent: nil)]
        let page = try SessionFamily.page(rows, search: "", limit: 10, offset: 0)
        #expect(page.families.map(\.main.metadata.id) == rows.map(\.metadata.id) && page.total == rows.count)
        #expect(page.families.allSatisfy { $0.main.metadata.isSubagent && $0.children.isEmpty })
    }

    @Test func sameRootAcrossSourcesAndSubagentPagination() throws {
        let folder = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: folder) }
        let ledger = try UsageLedger(url: folder.appending(path: "ledger.sqlite"))
        let path = "/example/A/Shared"
        let root = SessionMetadata(source: .codex, id: "main", project: "codex-project:p", projectName: "Shared", projectRoot: path)
        let child = SessionMetadata(source: .codex, id: "child", project: path, parentID: "main")
        let nested = SessionMetadata(source: .codex, id: "nested", title: "needle", project: path, parentID: "child")
        try ledger.syncSessions([root, child, nested], source: .codex)
        let inputs = [root, child, nested, SessionMetadata(source: .droid, id: "main", project: path),
                      SessionMetadata(source: .droid, id: "other", project: "/example/B/Shared")]
        try ledger.upsert(inputs.map { UsageEvent(id: $0.id, source: $0.source, sessionID: $0.id, project: $0.project, reportedTotal: 10) })
        let groups = try ledger.groups(.project)
        #expect(groups.count == 2 && groups.first { $0.key == path }?.totals.tokens == 40)
        let family = try #require(try ledger.sessionFamilies(.init(source: .codex), search: "", sort: .title, limit: 1, offset: 0).families.first)
        #expect(family.main.metadata.id == "main" && Set(family.children.map(\.metadata.id)) == ["child", "nested"])
        let rest = try ledger.sessionFamilies(.init(source: .codex), search: "", sort: .title, limit: 1, offset: 1)
        #expect(rest.families.isEmpty && rest.total == 1)
        #expect(try ledger.sessionFamilies(.init(), search: "needle", sort: .recent, limit: 1, offset: 0).families.first?.children.map(\.metadata.id) == ["nested"])
    }
}
