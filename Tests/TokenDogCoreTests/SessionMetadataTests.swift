import Foundation
import SQLite3
import Testing

@testable import TokenDogCore

@Suite("会话标题、项目根和角色")
struct SessionMetadataTests {
  private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(
      at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    return url
  }

  @Test func stateMetadataUsesNamedRootAndExactTemporarySetting() throws {
    let dir = try folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let state = dir.appending(path: "state_5.sqlite")
    let snapshot = try SQLiteConnection(state, flags: SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE)
    try snapshot.execute(
      """
      CREATE TABLE projects(id TEXT,name TEXT);
      CREATE TABLE project_roots(project_id TEXT,path TEXT);
      CREATE TABLE thread_spawn_edges(child_thread_id TEXT,parent_thread_id TEXT);
      CREATE TABLE threads(id TEXT, title TEXT, name TEXT, cwd TEXT, project_id TEXT, git_origin_url TEXT,
          git_branch TEXT, model TEXT, thread_source TEXT, first_user_message TEXT, preview TEXT);
      INSERT INTO projects VALUES('p','Registered'),('nested','Nested');
      INSERT INTO project_roots VALUES('p','/unit/project'),('nested','/unit/project/lib');
      INSERT INTO thread_spawn_edges VALUES('b','a');
      INSERT INTO threads VALUES('a','Title','Fallback','/unit/project/lib/src',NULL,
          'https://example.org/owner/repo.git','main','m','user','SECRET','SECRET');
      INSERT INTO threads VALUES('b','','Fallback','/unit/temporary/task',NULL,NULL,NULL,NULL,'guardian_review','SECRET','SECRET');
      INSERT INTO threads VALUES('c',NULL,NULL,'/unit/temporary-other/task',NULL,NULL,NULL,NULL,'subagent','SECRET','SECRET');
      INSERT INTO threads VALUES('d',NULL,NULL,'/unit/project/src',NULL,NULL,NULL,NULL,'user','SECRET','SECRET');
      """)
    let cfg = """
      comment = '''
      [desktop]
      projectlessWorkspaceRoot = "/fake"
      '''
      [other]
      projectlessWorkspaceRoot = "/wrong"
      [desktop]
      projectlessWorkspaceRoot = "/unit/temporary" # public location
      """
    try cfg.write(to: dir.appending(path: "config.toml"), atomically: true, encoding: .utf8)
    let rows = try SessionMetadataReader.readDatabase(state, source: .codex)
    let a = try #require(rows.first { $0.id == "a" })
    #expect(a.title == "Title" && a.model == "m" && a.gitBranch == "main")
    #expect(a.projectName == "Nested" && a.project == "git:example.org/owner/repo")
    let b = try #require(rows.first { $0.id == "b" })
    #expect(b.title == "Fallback" && b.projectName == "Codex 临时任务")
    #expect(b.role == "guardian_review" && b.parentID == "a")
    #expect(rows.first { $0.id == "c" }?.project == "/unit/temporary-other/task")
    #expect(rows.first { $0.id == "d" }?.project == "codex-project:p")
    #expect(!String(decoding: try JSONEncoder().encode(rows), as: UTF8.self).contains("SECRET"))
  }

  @Test func onlyExplicitTemporaryRootIsRead() throws {
    let dir = try folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "config.toml")
    let bait = #"{ "projectlessWorkspaceRoot":"/unsafe", "private":"PRIVATE_MARKER" }"#
    try bait.write(
      to: dir.appending(path: ".codex-global-state.json"), atomically: true, encoding: .utf8)
    #expect(try CodexProjectlessConfig.root(in: url) == nil)
    try "desktop.projectlessWorkspaceRoot = '/outside/any/pattern'".write(
      to: url, atomically: true, encoding: .utf8)
    #expect(try CodexProjectlessConfig.root(in: url) == "/outside/any/pattern")
    try "[desktop]\nprojectlessWorkspaceRoot = 'relative'".write(
      to: url, atomically: true, encoding: .utf8)
    #expect(try CodexProjectlessConfig.root(in: url) == nil)
    var resolver = ProjectResolver()
    #expect(
      resolver.resolve(directory: "/some/Documents/Codex/2026-11-05/task").key
        == "/some/Documents/Codex/2026-11-05/task")
  }

  @Test func originCanonicalizationDoesNotPersistCredentials() {
    let canonical = "git.example.org/Display/Repo"
    #expect(
      ProjectResolver.normalizedOrigin(
        "https://private:credential@GIT.EXAMPLE.ORG/Display/Repo.git?token=secret") == canonical)
    #expect(ProjectResolver.normalizedOrigin("git@GIT.EXAMPLE.ORG:Display/Repo.git") == canonical)
    #expect(
      ProjectResolver.normalizedOrigin("ssh://git@git.example.org:22/Display/Repo.git") == canonical
    )
    #expect(
      ProjectResolver.normalizedOrigin("ssh://git@git.example.org:2222/Display/Repo.git")
        == "git.example.org:2222/Display/Repo")
  }

  @Test func dshLatestTitleAndNoMessageFallback() throws {
    let dir = try folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let log = dir.appending(path: "session.v4.jsonl")
    let lines = [
      #"{"type":"session","id":"s","cwd":"/unit/p","createdAt":1000}"#,
      #"{"type":"session/title","data":{"title":"new"},"time":2000}"#,
      #"{"type":"session/title","data":{"title":"old"},"time":1500}"#,
      #"{"type":"user/message","data":{"title":"PRIVATE","text":"PRIVATE"},"time":3000}"#,
    ]
    try lines.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)
    let result = try LogReaders.readWithMetadata(log, source: .dsh)
    #expect(result.sessions.count == 1 && result.sessions.first?.title == "new")
    #expect(result.sessions.first?.titleUpdatedAt == Date(timeIntervalSince1970: 2))
    #expect(result.sessions.first?.updatedAt == Date(timeIntervalSince1970: 3))
  }

  @Test func zcodeAndOpenCodeParentRelationshipsRespectSourceType() throws {
    let dir = try folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "session.sqlite")
    let db = try SQLiteConnection(url, flags: SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE)
    try db.execute(
      """
      CREATE TABLE session(id TEXT, title TEXT, directory TEXT, parent_id TEXT, task_type TEXT);
      INSERT INTO session VALUES('child','worker','/p','parent','subagent_child'),('fork','fork','/p','parent','fork'),
          ('workflow','workflow','/p','parent','workflow_child');
      """)
    let zcode = try SessionMetadataReader.readDatabase(url, source: .zcode)
    #expect(zcode.filter { $0.parentID == "parent" }.count == 2)
    let openCode = try SessionMetadataReader.readDatabase(url, source: .openCode)
    #expect(openCode.filter { $0.parentID == "parent" }.count == 3)
  }

  @Test func legacyOpenCodeSessionImportsOnlyDeclaredMetadata() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let dir = root.appending(path: "storage/session/project")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let session = dir.appending(path: "ses_old.json")
    let fixture =
      #"{"id":"ses_old","title":"Legacy title","directory":"/unit/project","parentID":"p","time":{"created":2000,"updated":3000},"summary":{"diff":"PRIVATE"}}"#
    try fixture.write(to: session, atomically: true, encoding: .utf8)
    #expect(
      try SourceLocator.files(for: .init(kind: .openCode, url: root)).map(\.lastPathComponent) == [
        "ses_old.json"
      ])
    let result = try SessionMetadataReader.readLegacyOpenCode(session)
    #expect(result.title == "Legacy title" && result.parentID == "p")
    #expect(result.updatedAt == Date(timeIntervalSince1970: 3))
    #expect(!String(decoding: try JSONEncoder().encode(result), as: UTF8.self).contains("PRIVATE"))
  }

  @Test func targetedConfigChangeMovesAlreadyImportedEventsWithoutRereadingRollout() async throws {
    let dir = try folder()
    defer { try? FileManager.default.removeItem(at: dir) }
    let state = dir.appending(path: "state_7.sqlite")
    let db = try SQLiteConnection(state, flags: SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE)
    try db.execute(
      """
      CREATE TABLE threads(id TEXT,title TEXT,cwd TEXT,model TEXT);
      INSERT INTO threads VALUES('s','A title','/unit/temporary/gen','known-model');
      """)
    let sessions = dir.appending(path: "sessions")
    try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: false)
    let log = sessions.appending(path: "rollout-one.jsonl")
    let content = [
      #"{"type":"session_meta","payload":{"id":"s","cwd":"/unit/temporary/gen"}}"#,
      #"{"type":"event_msg","timestamp":"2026-01-02T00:00:00Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":10,"output_tokens":1,"total_tokens":11}}}}"#,
    ]
    try content.joined(separator: "\n").write(to: log, atomically: true, encoding: .utf8)
    let source = LocalSource(kind: .codex, url: dir)
    let service = try TokenDogService(databaseURL: dir.appending(path: "usage.sqlite"))
    let initial = try await service.refresh(source)
    #expect(initial.filesRead == 2 && initial.filesFailed == 0)
    let cfg = dir.appending(path: "config.toml")
    try "[desktop]\nprojectlessWorkspaceRoot='/unit/temporary'\n".write(
      to: cfg, atomically: true, encoding: .utf8)
    let update = try await service.refresh(source, changedFiles: [cfg])
    #expect(update.filesRead == 1 && update.filesSkipped == 0 && update.missingPreviouslySeen == 0)
    let session = try #require(try await service.session(source: .codex, id: "s"))
    #expect(
      session.metadata.project == "codex:projectless" && session.metadata.model == "known-model")
    #expect(session.totals.tokens == 11)
  }
}
