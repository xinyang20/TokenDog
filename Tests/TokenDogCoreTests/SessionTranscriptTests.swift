import Foundation
import SQLite3
import Testing
@testable import TokenDogCore

@Suite struct SessionTranscriptTests {
    @Test func codexReturnsOnlyVisibleSelectedSessionAndPaginates() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let sessions = dir.appending(path: "sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for id in ["chosen", "unrelated"] {
            var rows = [#"{"type":"session_meta","payload":{"id":"ID"}}"#.replacingOccurrences(of: "ID", with: id)]
            for n in 0..<32 {
                rows.append(#"{"type":"event_msg","payload":{"type":"user_message","message":"MSG"}}"#.replacingOccurrences(of: "MSG", with: id + String(n)))
                rows.append(#"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"duplicate"}]}}"#)
                rows.append(#"{"type":"response_item","payload":{"type":"message","role":"developer","content":[{"type":"text","text":"hidden"}]}}"#)
            }
            rows.append(#"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"answer"}]}}"#)
            try Data(rows.joined(separator: "\n").utf8).write(to: sessions.appending(path: "rollout-" + id + ".jsonl"))
        }
        let source = LocalSource(kind: .codex, url: dir)
        let first = try await SessionTranscript.read(source: source, sessionID: "chosen")
        let last = try await SessionTranscript.read(source: source, sessionID: "chosen", offset: 30)
        #expect(first.messages.map(\.text) == (0..<30).map { "chosen" + String($0) })
        #expect(first.hasMore && !last.hasMore)
        #expect(last.messages.map(\.text) == ["chosen30", "chosen31", "answer"])
        let missing = try await SessionTranscript.read(source: source, sessionID: "absent")
        #expect(missing.messages.isEmpty)
    }

    @Test func desktopFragmentsAndDSHMessagesStayInOrder() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let desktop = dir.appending(path: "chat.ndjson")
        try Data("""
            {"notification":{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"hello"}}}
            {"notification":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"good "}}}
            {"notification":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"morning"}}}
            """.utf8).write(to: desktop)
        let chunks = try await SessionTranscript.read(source: .init(kind: .devinDesktop, url: desktop), sessionID: "chat")
        #expect(chunks.messages.map(\.text) == ["hello", "good morning"])
        let dsh = dir.appending(path: "session.jsonl")
        try Data("""
            {"type":"session","id":"chat"}
            {"type":"user/message","data":{"content":[{"type":"text","text":"question"}]}}
            {"type":"assistant/attempt","data":{"message":{"content":[{"type":"text","text":"duplicate"}]}}}
            {"type":"assistant/message","data":{"message":{"content":[{"type":"text","text":"reply"},{"type":"tool-call","text":"hidden"}]}}}
            """.utf8).write(to: dsh)
        let turns = try await SessionTranscript.read(source: .init(kind: .dsh, url: dsh), sessionID: "chat")
        #expect(turns.messages.map(\.text) == ["question", "reply"])
    }

    @Test func legacyPartsStayInsideSelectedRootAndMessage() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let messages = root.appending(path: "storage/message/ses_a")
        let parts = root.appending(path: "storage/part/msg_1")
        for dir in [messages, parts] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: root) }
        let file = messages.appending(path: "msg_1.json")
        try Data(#"{"id":"msg_1","sessionID":"ses_a","role":"assistant"}"#.utf8).write(to: file)
        try Data(#"{"sessionID":"ses_a","messageID":"msg_1","type":"text","text":"visible"}"#.utf8)
            .write(to: parts.appending(path: "part_1.json"))
        try Data(#"{"sessionID":"ses_b","messageID":"msg_1","type":"text","text":"unrelated"}"#.utf8)
            .write(to: parts.appending(path: "part_2.json"))
        try FileManager.default.createSymbolicLink(at: parts.appending(path: "part_3.json"),
                                                  withDestinationURL: parts.appending(path: "part_1.json"))
        let page = try await SessionTranscript.read(source: .init(kind: .openCode, url: root), sessionID: "ses_a")
        #expect(page.messages.map(\.text) == ["visible"])
        for narrower in [messages, file] {
            let narrow = try await SessionTranscript.read(source: .init(kind: .openCode, url: narrower), sessionID: "ses_a")
            #expect(narrow.messages.isEmpty)
        }
    }

    @Test func devinCLIExtractsOnlyChatText() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "sessions.db")
        let db = try SQLiteConnection(file, flags: SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE)
        try db.execute("""
            CREATE TABLE message_nodes(session_id TEXT, chat_message TEXT);
            INSERT INTO message_nodes VALUES('s','{"role":"user","content":"question"}'),
             ('s','{"role":"assistant","content":[{"type":"text","text":"reply"}]}'),
             ('s','{"role":"tool","content":"secret"}'), ('other','{"role":"user","content":"private"}');
            """)
        let result = try await SessionTranscript.read(source: .init(kind: .devinCLI, url: file), sessionID: "s")
        #expect(result.messages.map(\.text) == ["question", "reply"])
    }

    @Test func readsBothDatabaseLayoutsWithoutMixingSessionOrReasoning() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "opencode.db")
        let db = try SQLiteConnection(file, flags: SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE)
        try db.execute("""
            CREATE TABLE session_message(id TEXT,session_id TEXT,time_created INTEGER,type TEXT,data TEXT);
            CREATE TABLE message(id TEXT,session_id TEXT,time_created INTEGER,data TEXT);
            CREATE TABLE part(message_id TEXT,session_id TEXT,sequence INTEGER,data TEXT);
            INSERT INTO message VALUES('one','s',1,'{"role":"user"}'),('two','s',2,'{"role":"assistant"}');
            INSERT INTO part VALUES('one','s',1,'{"type":"text","text":"question"}'),('one','s',2,'{"type":"reasoning","text":"hidden"}'),
             ('two','s',1,'{"type":"text","text":"old duplicate"}'),('one','other',1,'{"type":"text","text":"unrelated"}');
            INSERT INTO session_message VALUES('two','s',2,'assistant','{"content":[{"type":"text","text":"answer"},{"type":"reasoning","text":"hidden"}]}');
            """)
        let result = try await SessionTranscript.read(source: .init(kind: .openCode, url: file), sessionID: "s")
        #expect(result.messages.map(\.text) == ["question", "answer"])
    }
}
