import Foundation
import Testing

@testable import TokenDogCore

struct SourceScopeTests {
    private let fm = FileManager.default

    private func folder() throws -> URL {
        let url = fm.temporaryDirectory.appending(path: "tokendog-scope-" + UUID().uuidString)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    private func put(_ root: URL, _ path: String, _ text: String = "") throws -> URL {
        let url = root.appending(path: path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url.resolvingSymlinksInPath().standardizedFileURL
    }

    private func rollout(_ session: String) -> String {
        """
        {"type":"session_meta","payload":{"id":"\(session)","cwd":"/synthetic"}}
        {"type":"event_msg","timestamp":"2026-01-02T00:00:00Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":10,"output_tokens":1,"total_tokens":11}}}}
        """
    }

    @Test func incompleteRolloutRetriesAfterAppendAndRespectsScope() async throws {
        let dir = try folder()
        defer { try? fm.removeItem(at: dir) }
        let root = dir.appending(path: ".codex")
        let file = try put(root, "sessions/rollout-partial.jsonl", "{")
        let source = LocalSource(kind: .codex, url: root)
        let service = try TokenDogService(databaseURL: dir.appending(path: "ledger.sqlite"))
        let first = try await service.refresh(source)
        #expect(first.filesFailed == 1)
        let writer = try FileHandle(forWritingTo: file)
        defer { try? writer.close() }
        try writer.seekToEnd()
        try writer.write(contentsOf: Data(rollout("repair").dropFirst().utf8))
        let changes = await service.changedCodexRollouts(in: root)
        #expect(changes == [file])
        let retry = try await service.refresh(source, changedFiles: changes)
        #expect(retry.filesRead == 1 && retry.filesFailed == 0)
        #expect(try await service.totals().tokens == 11)
        #expect(await service.changedCodexRollouts(in: root).isEmpty)
        try await service.clear(source: .codex)
        try writer.write(contentsOf: Data("\n".utf8))
        #expect(await service.changedCodexRollouts(in: root).isEmpty)
    }

    @Test func codexFileEventsCannotImportOutsideRegisteredTrees() async throws {
        let dir = try folder()
        defer { try? fm.removeItem(at: dir) }
        let home = dir.appending(path: ".codex")
        let current = try put(home, "sessions/2026/rollout-a.jsonl", rollout("a"))
        let archive = try put(home, "archived_sessions/rollout-b.jsonl", rollout("b"))
        let excluded = [
            try put(home, "tmp/rollout-private.jsonl", rollout("private")),
            try put(home, "plugins/fixture/state_9.sqlite"),
            try put(home, "sessions/.private/rollout-hidden.jsonl", rollout("hidden")),
            try put(home, "sessions/LocalTool.app/Contents/rollout-package.jsonl", rollout("package")),
        ]
        let external = try put(dir, "outside/rollout-c.jsonl", rollout("external"))
        let link = home.appending(path: "sessions/symlink")
        try fm.createSymbolicLink(at: link, withDestinationURL: external.deletingLastPathComponent())
        let linked = link.appending(path: external.lastPathComponent)
        let source = LocalSource(kind: .codex, url: home)
        let catalog = Set(try SourceLocator.files(for: source))
        #expect(catalog == Set([current, archive]), "discovered: \(catalog.map(\.lastPathComponent))")
        let notifications = Set([current, archive, linked] + excluded)
        #expect(Set(try SourceLocator.changedFiles(notifications, for: source) ?? []) == Set([current, archive]))
        for path in excluded + [linked] { #expect(!SourceLocator.shouldObserve(path, for: source)) }
        let service = try TokenDogService(databaseURL: dir.appending(path: "ledger.sqlite"))
        _ = try await service.refresh(source)
        let incremental = try await service.refresh(source, changedFiles: Set(excluded + [linked]))
        #expect(incremental.filesRead == 0 && incremental.filesFailed == 0)
        #expect(try await service.totals().tokens == 22)
    }

    @Test func selectedStateAndSessionSubtreeKeepTheirFileScope() throws {
        let dir = try folder()
        defer { try? fm.removeItem(at: dir) }
        let home = dir.appending(path: ".codex")
        let old = try put(home, "state_2.sqlite")
        let newest = try put(home, "state_10.sqlite")
        let config = try put(home, "config.toml")
        let sibling = try put(home, "sessions/rollout-session.jsonl")
        let other = try put(home, "archived_sessions/rollout-other.jsonl")
        let full = LocalSource(kind: .codex, url: home)
        #expect(!SourceLocator.shouldObserve(old, for: full))
        #expect(Set(try SourceLocator.changedFiles([config, old, newest], for: full) ?? []) == Set([newest]))
        let state = LocalSource(kind: .codex, url: old)
        let wal = URL(fileURLWithPath: old.path + "-wal")
        #expect(SourceLocator.shouldObserve(wal, for: state) && SourceLocator.shouldObserve(config, for: state))
        #expect(Set(try SourceLocator.changedFiles([wal, config, sibling], for: state) ?? []) == Set([old]))
        #expect(try SourceLocator.files(for: state) == [old])
        let tree = LocalSource(kind: .codex, url: sibling.deletingLastPathComponent())
        #expect(try SourceLocator.files(for: tree) == [sibling])
        #expect(Set(try SourceLocator.changedFiles([sibling, other], for: tree) ?? []) == Set([sibling]))
        let log = LocalSource(kind: .codex, url: sibling)
        #expect(!SourceLocator.shouldObserve(config, for: log))
        #expect(!SourceLocator.shouldObserve(URL(fileURLWithPath: sibling.path + "-wal"), for: log))
        #expect(Set(try SourceLocator.changedFiles([sibling, newest], for: log) ?? []) == Set([sibling]))
        try fm.removeItem(at: config)
        let external = try put(dir, "outside/preferences.toml", "[desktop]\nprojectlessWorkspaceRoot='/private'\n")
        try fm.createSymbolicLink(at: config, withDestinationURL: external)
        #expect(try CodexProjectlessConfig.root(in: config) == nil)
    }

    @Test func openCodeUsesOnlyRootDatabaseAndLegacySessionTrees() throws {
        let dir = try folder()
        defer { try? fm.removeItem(at: dir) }
        let root = dir.appending(path: "opencode")
        let db = try put(root, "opencode-current.db")
        let message = try put(root, "storage/message/ses_sample/msg_good.json")
        let metadata = try put(root, "storage/session/project/ses_good.json")
        let excluded = [
            try put(root, "plugins/private.db"),
            try put(root, "plugins/msg_private.json"),
            try put(root, "storage/message/ses_sample/private.db"),
            try put(root, "credentials.db"),
        ]
        let source = LocalSource(kind: .openCode, url: root)
        let full = Set(try SourceLocator.files(for: source))
        #expect(full == Set([db, message, metadata]))
        let wal = URL(fileURLWithPath: db.path + "-wal")
        #expect(
            Set(try SourceLocator.changedFiles(Set(excluded + [wal, message, metadata]), for: source) ?? []) == full)
        for item in excluded { #expect(!SourceLocator.shouldObserve(item, for: source)) }
        let specific = LocalSource(kind: .openCode, url: message.deletingLastPathComponent())
        #expect(try SourceLocator.files(for: specific) == [message])
        #expect(Set(try SourceLocator.changedFiles([message, metadata], for: specific) ?? []) == Set([message]))
        let custom = LocalSource(kind: .openCode, url: excluded[3])
        #expect(try SourceLocator.files(for: custom) == [excluded[3]])
        #expect(
            try SourceLocator.changedFiles([URL(fileURLWithPath: excluded[3].path + "-shm"), db], for: custom) == [
                excluded[3]
            ])
    }
}
