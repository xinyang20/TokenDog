import Foundation

public struct TranscriptMessage: Sendable, Equatable {
    public let role: String
    public let text: String
}

public struct TranscriptPage: Sendable {
    public let messages: [TranscriptMessage]
    public let hasMore: Bool
    public var total: Int? = nil
}

/// On-demand reader for the explicitly selected local source. Conversation text never enters the usage ledger.
public enum SessionTranscript {
    public static let pageSize = 30
    private enum Stop: Error { case differentSession, full }
    private struct Page {
        let offset: Int
        var countsTotal = false
        var seen = 0
        var messages: [TranscriptMessage] = []
        var more = false
        mutating func append(role: String?, text: String?) throws {
            guard let role, role == "assistant" || role == "user", let text,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            defer { seen += 1 }
            guard seen >= offset else { return }
            guard messages.count < pageSize else {
                more = true
                if countsTotal { return }
                throw Stop.full
            }
            let prefix = text.prefix(16_384)
            messages.append(.init(role: role, text: prefix.endIndex == text.endIndex ? text : String(prefix) + "…（本条已截短）"))
        }
    }

    public static func read(source: LocalSource, sessionID: String, offset: Int = 0, hidesCodexAutoReview: Bool = false, countsTotal: Bool = false) async throws -> TranscriptPage {
        guard !sessionID.isEmpty, offset >= 0, source.kind != .cursor else { throw ImportError.incompatibleFormat }
        let files = try SourceLocator.files(for: source).sorted {
            let left = $0.path.contains(sessionID), right = $1.path.contains(sessionID)
            return left != right ? left : $0.path < $1.path
        }
        for file in files {
            try Task.checkCancellation()
            var page = Page(offset: offset, countsTotal: countsTotal)
            do {
                switch source.kind {
                case .droid:
                    guard DroidFiles.id(file) == sessionID, let log = DroidFiles.transcript(file, source: source) else { continue }
                    try lines(log, kind: .droid, sessionID: sessionID, page: &page)
                case .codex:
                    if SourceLocator.codexStateVersion(file) != nil { continue }
                    try codex(file, session: sessionID, hideReview: hidesCodexAutoReview, page: &page)
                case .dsh, .devinDesktop:
                    if source.kind == .devinDesktop && file.deletingPathExtension().lastPathComponent != sessionID { continue }
                    try lines(file, kind: source.kind, sessionID: sessionID, page: &page)
                case .openCode, .zcode, .devinCLI:
                    if file.pathExtension == "json" { continue }
                    try SQLiteSourceSnapshot.read(file) { db in
                        try database(db, kind: source.kind, session: sessionID, page: &page)
                    }
                case .claude:
                    guard file.deletingPathExtension().lastPathComponent == sessionID else { continue }
                    try lines(file, kind: .claude, sessionID: sessionID, page: &page)
                case .antigravity:
                    guard file.deletingPathExtension().lastPathComponent.lowercased() == sessionID.lowercased() else { continue }
                    try AntigravityReader.messages(file) { try page.append(role: $0, text: $1) }
                case .cursor: break
                }
            } catch Stop.differentSession { continue }
            catch Stop.full {}
            if page.seen > 0 { return TranscriptPage(messages: page.messages, hasMore: page.more, total: countsTotal ? page.seen : nil) }
        }
        if source.kind == .openCode {
            var page = Page(offset: offset, countsTotal: countsTotal)
            do { try legacyOpenCode(files: files, root: source.url, session: sessionID, page: &page) }
            catch Stop.full {}
            return TranscriptPage(messages: page.messages, hasMore: page.more, total: countsTotal ? page.seen : nil)
        }
        return TranscriptPage(messages: [], hasMore: false, total: countsTotal ? 0 : nil)
    }

    private static func legacyOpenCode(files: [URL], root: URL, session: String, page: inout Page) throws {
        let selected = root.standardizedFileURL.resolvingSymlinksInPath()
        for file in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
            where file.lastPathComponent.hasPrefix("msg_") && file.pathExtension == "json" {
            try Task.checkCancellation()
            let folder = file.deletingLastPathComponent()
            guard file == selected || folder.lastPathComponent == session,
                  let message = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? LogFields,
                  message.string("sessionID") == session, let role = message.string("role"),
                  role == "assistant" || role == "user" else { continue }
            if let body = text(message["content"] ?? message["parts"]), !body.isEmpty {
                try page.append(role: role, text: body)
                continue
            }
            // Sibling part storage is available only when it is inside the selected directory.
            // Selecting a single file or storage/message never grants access to storage/part.
            let messageDir = folder.deletingLastPathComponent()
            guard messageDir.lastPathComponent == "message", let id = message.string("id"),
                  id == file.deletingPathExtension().lastPathComponent else { continue }
            let parts = messageDir.deletingLastPathComponent().appending(path: "part").appending(path: id)
            guard parts.path.hasPrefix(selected.path + "/"), parts.standardizedFileURL.path == parts.resolvingSymlinksInPath().path,
                  FileManager.default.fileExists(atPath: parts.path) else { continue }
            let entries = try FileManager.default.contentsOfDirectory(at: parts, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            var body = ""
            for part in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where part.pathExtension == "json" {
                try Task.checkCancellation()
                let flags = try part.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard flags.isRegularFile == true, flags.isSymbolicLink != true,
                      let block = try JSONSerialization.jsonObject(with: Data(contentsOf: part)) as? LogFields,
                      block.string("sessionID") == session, block.string("messageID") == id,
                      block.string("type") == "text", let fragment = block.string("text") else { continue }
                if !body.isEmpty { body += "\n" }
                body += fragment.prefix(16_385 - min(16_385, body.count))
                if body.count >= 16_385 { break }
            }
            try page.append(role: role, text: body)
        }
    }

    private static func text(_ content: Any?) -> String? {
        if let string = content as? String { return string }
        return (content as? [LogFields])?.compactMap { block -> String? in
            guard ["text", "input_text", "output_text"].contains(block.string("type") ?? "") else { return nil }
            return block.string("text")
        }.joined(separator: "\n")
    }

    private static let injectedPrefixes = ["<environment_context>", "<system-reminder>", "<user_instructions>", "<turn_aborted>"]

    private static func codexBody(_ payload: LogFields, role: String) -> String? {
        guard payload.string("channel") != "analysis" else { return nil }
        let metadata = payload.field("internal_chat_message_metadata_passthrough")
        if role == "user", let blocks = payload["content"] as? [LogFields],
           let kinds = metadata?["content_item_kinds"] as? [String] {
            guard kinds.count == blocks.count else { return nil }
            return text(zip(blocks, kinds).compactMap { block, kind in kind == "user.text" ? block : nil })
        }
        let body = payload.string("message") ?? text(payload["content"]) ?? payload.string("text")
        if role == "user", let trimmed = body?.trimmingCharacters(in: .whitespacesAndNewlines),
           injectedPrefixes.contains(where: trimmed.hasPrefix) { return nil }
        return body
    }

    private static func codex(_ file: URL, session: String, hideReview: Bool, page: inout Page) throws {
        // Older user response items can contain an expanded prompt. Prefer the chat event
        // there. Identifiable user input and assistant messages can coexist with event-only
        // messages in one turn, so reconcile exact copies one occurrence at a time.
        struct EventCopy: Hashable {
            let turn: String
            let role: String
            let text: String
        }
        func visit(_ handle: (String, LogFields, String) throws -> Void) throws {
            var matched = false
            var inheritedParent: String?
            var contextNumber = 0
            var turn = ""
            try LineStream.read(file) { data, _ in
                try Task.checkCancellation()
                guard let row = try? JSONSerialization.jsonObject(with: data) as? LogFields,
                      let type = row.string("type") else { return }
                let payload = row.field("payload") ?? row
                if type == "session_meta" {
                    // A fork's native header may precede an embedded header for its parent.
                    // Only the first header selects the file; unrelated rollouts stay outside it.
                    if matched, let parent = inheritedParent, payload.string("id") == parent { return }
                    guard payload.string("id")?.caseInsensitiveCompare(session) == .orderedSame else { throw Stop.differentSession }
                    inheritedParent = payload.string("forked_from_id") ?? inheritedParent
                    matched = true
                }
                guard matched else { return }
                if type == "turn_context" || (type == "event_msg" && payload.string("type") == "task_started") {
                    if let id = payload.string("turn_id") { turn = id }
                    else if type == "turn_context" {
                        contextNumber += 1
                        turn = "context-\(contextNumber)"
                    }
                }
                let messageTurn = payload.field("internal_chat_message_metadata_passthrough")?.string("turn_id")
                try handle(type, payload, messageTurn ?? payload.string("turn_id") ?? turn)
            }
        }
        func eventRole(_ type: String, _ payload: LogFields) -> String? {
            switch type == "event_msg" ? payload.string("type") : type {
            case "user_message", "input": "user"
            case "agent_message": "assistant"
            default: nil
            }
        }
        var copies: [EventCopy: Int] = [:]
        var userEventTurns = Set<String>()
        var reviewTurns = Set<String>()
        try visit { type, payload, turn in
            if hideReview {
                if type == "session_meta", payload.string("thread_source") == "guardian_review" || CodexReview.matches(payload.string("model")) {
                    throw Stop.differentSession
                }
                if type == "turn_context", CodexReview.matches(payload.string("model")) { reviewTurns.insert(turn) }
            }
            if type == "event_msg", let role = eventRole(type, payload), let body = codexBody(payload, role: role),
               !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                copies[EventCopy(turn: turn, role: role, text: body), default: 0] += 1
                if role == "user" { userEventTurns.insert(turn) }
            }
        }
        try visit { type, payload, turn in
            guard !reviewTurns.contains(turn) else { return }
            if let role = eventRole(type, payload) {
                try page.append(role: role, text: codexBody(payload, role: role))
            } else if type == "response_item", payload.string("type") == "message",
                      let role = payload.string("role"), ["user", "assistant"].contains(role),
                      let body = codexBody(payload, role: role) {
                let copy = EventCopy(turn: turn, role: role, text: body)
                if let count = copies[copy], count > 0 {
                    copies[copy] = count == 1 ? nil : count - 1
                    return
                }
                if role == "user", userEventTurns.contains(turn),
                   payload.field("internal_chat_message_metadata_passthrough")?["content_item_kinds"] == nil { return }
                try page.append(role: role, text: body)
            }
        }
    }

    private static func lines(_ file: URL, kind: SourceKind, sessionID: String, page: inout Page) throws {
        var matched = kind == .devinDesktop
        var chunkRole: String?
        var chunks = ""
        var chunkID: String?
        func flush(_ page: inout Page) throws {
            try page.append(role: chunkRole, text: chunks)
            chunkRole = nil
            chunks = ""
            chunkID = nil
        }
        try LineStream.read(file) { data, _ in
            try Task.checkCancellation()
            guard let row = try? JSONSerialization.jsonObject(with: data) as? LogFields else { return }
            let type = row.string("type")
            if kind == .droid {
                if type == "session_start" {
                    if let id = row.string("id"), id != sessionID { throw Stop.differentSession }
                    matched = true
                } else if matched, type == "message", let message = row.field("message") {
                    try page.append(role: message.string("role"), text: text(message["content"]))
                }
            } else if kind == .claude {
                // Each content block of one API message is a separate line; tool results and
                // sidechain (subagent) turns are not part of the visible conversation.
                guard ["user", "assistant"].contains(type ?? ""), row["isSidechain"] as? Bool != true,
                      row["isMeta"] as? Bool != true, row["toolUseResult"] == nil,
                      let message = row.field("message"), let role = message.string("role"),
                      let fragment = text(message["content"]), !fragment.isEmpty else { return }
                let id = message.string("id") ?? row.string("uuid")
                if role != chunkRole || id == nil || id != chunkID { try flush(&page) }
                chunkRole = role
                chunkID = id
                if !chunks.isEmpty { chunks += "\n" }
                if chunks.count < 16_385 { chunks += fragment.prefix(16_385 - chunks.count) }
            } else if kind == .dsh {
                if type == "session" {
                    guard row.string("id") == sessionID else { throw Stop.differentSession }
                    matched = true
                } else if !matched { throw Stop.differentSession }
                guard let body = row.field("data") else { return }
                if type == "user/message" { try page.append(role: "user", text: text(body["content"])) }
                if type == "assistant/message" { try page.append(role: "assistant", text: text(body.field("message")?["content"])) }
            } else if let update = row.field("notification") {
                let role = ["user_message_chunk": "user", "agent_message_chunk": "assistant"][update.string("sessionUpdate") ?? ""]
                if role != chunkRole { try flush(&page) }
                guard let role, let block = update.field("content"), block.string("type") == "text",
                      let fragment = block.string("text") else { return }
                chunkRole = role
                if chunks.count < 16_385 { chunks += fragment.prefix(16_385 - chunks.count) }
            }
        }
        try flush(&page)
    }

    private static func database(_ db: SQLiteConnection, kind: SourceKind, session: String, page: inout Page) throws {
        if kind == .devinCLI {
            let columns = try db.columns(in: "message_nodes")
            guard columns.isSuperset(of: ["session_id", "chat_message"]) else { throw ImportError.incompatibleFormat }
            let branches = try DevinBranches.supported(db)
            let owner = branches ? "coalesce(owned.branch,m.session_id)" : "m.session_id"
            let query = try db.statement("""
                \(branches ? DevinBranches.ownership : "")
                SELECT json_extract(chat_message,'$.role'), json_extract(chat_message,'$.content'),
                       json_type(chat_message,'$.content'), nullif(json_extract(chat_message,'$.message_id'),'')
                FROM message_nodes m \(branches ? DevinBranches.join : "") WHERE \(owner)=? AND json_valid(chat_message)
                  AND json_extract(chat_message,'$.role') IN ('user','assistant') ORDER BY m.rowid
                """, [.text(session)])
            try collect(query, page: &page, messageIDColumn: 3)
            return
        }
        var selects: [String] = []
        let current = try db.columns(in: "session_message")
        if current.isSuperset(of: ["id", "session_id", "type", "data"]) {
            let time = current.contains("time_created") ? "time_created" : "rowid"
            selects.append("""
                SELECT id, \(time) AS stamp, type AS role,
                       coalesce(json_extract(data,'$.text'), json_extract(data,'$.content')) AS body,
                       coalesce(json_type(data,'$.text'), json_type(data,'$.content')) AS shape
                FROM session_message WHERE session_id=?1 AND type IN ('assistant','user') AND json_valid(data)
                """)
        }
        let messages = try db.columns(in: "message"), parts = try db.columns(in: "part")
        if messages.isSuperset(of: ["id", "session_id", "data"]) && parts.isSuperset(of: ["message_id", "session_id", "data"]) {
            let time = messages.contains("time_created") ? "m.time_created" : "m.rowid"
            let order = parts.contains("sequence") ? "p.sequence,p.rowid" : "p.rowid"
            let exclude = selects.isEmpty ? "" : "AND NOT EXISTS (SELECT 1 FROM modern WHERE id=m.id AND body IS NOT NULL)"
            selects.append("""
                SELECT m.id, \(time) AS stamp, json_extract(m.data,'$.role') AS role,
                       (SELECT group_concat(body,char(10)) FROM
                           (SELECT json_extract(p.data,'$.text') AS body FROM part p
                            WHERE p.session_id=?1 AND p.message_id=m.id AND json_valid(p.data)
                              AND json_extract(p.data,'$.type')='text' ORDER BY \(order))) AS body, 'text' AS shape
                FROM message m WHERE m.session_id=?1 AND json_valid(m.data)
                  AND json_extract(m.data,'$.role') IN ('assistant','user') \(exclude)
                """)
        }
        guard let first = selects.first else { return }
        let extra = selects.dropFirst().map { " UNION ALL " + $0 }.joined()
        let query = try db.statement("WITH modern AS (" + first + "), turns AS (SELECT * FROM modern" + extra +
                                     ") SELECT role,body,shape FROM turns WHERE body IS NOT NULL ORDER BY stamp,id", [.text(session)])
        try collect(query, page: &page)
    }

    private static func collect(_ query: SQLiteStatement, page: inout Page, messageIDColumn: Int32? = nil) throws {
        var seenIDs = Set<String>()
        while try query.next() {
            try Task.checkCancellation()
            guard let body = query.text(1) else { continue }
            let value = query.text(2) == "array" ? text(try? JSONSerialization.jsonObject(with: Data(body.utf8))) : body
            guard ["text", "array"].contains(query.text(2)), let value,
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            // Devin copies nodes during history rewrites. message_id identifies the turn
            // across those copies; rowid, text and billing request ID do not.
            if let id = messageIDColumn.flatMap(query.text), !seenIDs.insert(id).inserted { continue }
            try page.append(role: query.text(0), text: value)
        }
    }
}
