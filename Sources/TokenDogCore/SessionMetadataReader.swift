import Foundation

public enum SessionMetadataReader {
  static func readLegacyOpenCode(_ url: URL) throws -> SessionMetadata {
    struct LegacySession: Decodable {
      struct Time: Decodable {
        let created: Double?
        let updated: Double?
      }
      let id: String
      let title: String?
      let directory: String?
      let parentID: String?
      let time: Time?
    }
    let row = try JSONDecoder().decode(
      LegacySession.self, from: Data(contentsOf: url, options: .mappedIfSafe))
    guard !row.id.isEmpty else { throw DatabaseError.incompatibleSource }
    var resolver = ProjectResolver()
    let identity = resolver.resolve(directory: row.directory)
    return SessionMetadata(
      source: .openCode, id: row.id, title: clean(row.title), project: identity.key,
      projectName: identity.name,
      directory: row.directory, startedAt: time(row.time?.created, milliseconds: true),
      updatedAt: time(row.time?.updated, milliseconds: true),
      parentID: row.parentID, gitOrigin: identity.origin)
  }
  /// Static table/column names come only from the allowlists below, never from source values.
  public static func readDatabase(_ url: URL, source: SourceKind) throws -> [SessionMetadata] {
    let root =
      source == .codex
      ? try CodexProjectlessConfig.root(
        in: url.deletingLastPathComponent().appending(path: "config.toml")) : nil
    return try SQLiteSourceSnapshot.read(url) { db in
      try read(db, source: source, temporaryRoot: root)
    }
  }

  static func read(_ db: SQLiteConnection, source: SourceKind, temporaryRoot: String? = nil) throws
    -> [SessionMetadata]
  {
    if source == .codex { return try codex(db, temporaryRoot: temporaryRoot) }
    var resolver = ProjectResolver()
    switch source {
    case .openCode:
      // Prefer newer migrated rows; v1 and v2 can coexist during migration.
      var byID = [String: SessionMetadata]()
      for table in ["session", "session_v2"] {
        for row in try sessions(db, source: source, table: table, resolver: &resolver) {
          byID[row.id] = row
        }
      }
      return Array(byID.values)
    case .devinCLI:
      let parents = try sessions(db, source: source, table: "sessions", resolver: &resolver)
      return try parents + DevinBranches.metadata(db, parents: parents)
    case .zcode:
      return try sessions(db, source: source, table: "session", resolver: &resolver)
    default:
      return []
    }
  }

  private static func codex(_ db: SQLiteConnection, temporaryRoot: String?) throws
    -> [SessionMetadata]
  {
    let columns = try db.columns(in: "threads")
    guard columns.contains("id") else { throw DatabaseError.incompatibleSource }
    var roots: [ProjectResolver.Root] = []
    let pc = try db.columns(in: "projects")
    let rc = try db.columns(in: "project_roots")
    if pc.isSuperset(of: ["id", "name"]), rc.isSuperset(of: ["project_id", "path"]) {
      let query = try db.prepare(
        "SELECT p.id, p.name, r.path FROM project_roots r JOIN projects p ON p.id=r.project_id")
      while try query.next() {
        guard let id = query.text(0), let path = query.text(2), path.hasPrefix("/") else {
          continue
        }
        roots.append(
          .init(
            id: id, name: clean(query.text(1)),
            path: URL(fileURLWithPath: path).standardizedFileURL.path))
      }
    }
    var parents: [String: String] = [:]
    if try db.columns(in: "thread_spawn_edges").isSuperset(of: [
      "parent_thread_id", "child_thread_id",
    ]) {
      let query = try db.prepare(
        """
        SELECT child_thread_id, MIN(parent_thread_id) FROM thread_spawn_edges
        WHERE parent_thread_id != child_thread_id GROUP BY child_thread_id HAVING count(DISTINCT parent_thread_id)=1
        """)
      while try query.next() {
        if let child = query.text(0), let parent = query.text(1) { parents[child] = parent }
      }
    }
    let fields = [
      "id", "title", "name", "cwd", "created_at_ms", "created_at", "updated_at_ms", "updated_at",
      "attached_thread_parent_id", "thread_source", "agent_role", "model", "git_origin_url",
      "git_branch",
    ]
    let query = try db.prepare("SELECT \(selection(fields, columns)) FROM threads")
    var resolver = ProjectResolver(roots: roots, temporaryRoot: temporaryRoot)
    var rows: [SessionMetadata] = []
    while try query.next() {
      try Task.checkCancellation()
      guard let id = clean(query.text(0)) else { continue }
      let cwd = clean(query.text(3))
      let location = resolver.resolve(directory: cwd, recordedOrigin: query.text(12))
      rows.append(
        SessionMetadata(
          source: .codex, id: id, title: clean(query.text(1)) ?? clean(query.text(2)),
          project: location.key, projectName: location.name, directory: cwd,
          startedAt: time(query.real(4), milliseconds: true)
            ?? time(query.real(5), milliseconds: false),
          updatedAt: time(query.real(6), milliseconds: true)
            ?? time(query.real(7), milliseconds: false),
          parentID: parents[id] ?? (query.text(9) == "user" ? nil : clean(query.text(8))),
          role: clean(query.text(9)) ?? clean(query.text(10)),
          model: clean(query.text(11)), gitOrigin: location.origin, gitBranch: clean(query.text(13)), projectRoot: location.registeredPath
        ))
    }
    return rows
  }

  private static func sessions(
    _ db: SQLiteConnection, source: SourceKind, table: String, resolver: inout ProjectResolver
  ) throws -> [SessionMetadata] {
    let columns = try db.columns(in: table)
    guard columns.contains("id") else { return [] }
    let devin = source == .devinCLI
    let fields = [
      "id", "title", devin ? "working_directory" : "directory",
      devin ? "created_at" : "time_created", devin ? "last_activity_at" : "time_updated",
      "parent_id", "task_type",
    ]
    let query = try db.prepare("SELECT \(selection(fields,columns)) FROM \(table)")
    var rows: [SessionMetadata] = []
    while try query.next() {
      try Task.checkCancellation()
      guard let id = clean(query.text(0)) else { continue }
      let cwd = clean(query.text(2))
      let location = resolver.resolve(directory: cwd)
      let role = clean(query.text(6))
      let hasParent =
        source == .openCode || devin
        || (source == .zcode && ["subagent_child", "workflow_child"].contains(role))
      rows.append(
        SessionMetadata(
          source: source, id: id, title: clean(query.text(1)), project: location.key,
          projectName: location.name, directory: cwd,
          startedAt: time(query.real(3), milliseconds: !devin),
          updatedAt: time(query.real(4), milliseconds: !devin),
          parentID: hasParent ? clean(query.text(5)) : nil,
          role: source == .zcode && hasParent ? role : nil, gitOrigin: location.origin))
    }
    return rows
  }

  private static func selection(_ names: [String], _ columns: Set<String>) -> String {
    names.map { columns.contains($0) ? $0 : "NULL" }.joined(separator: ",")
  }
  private static func clean(_ value: String?) -> String? {
    value?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? value : nil
  }
  private static func time(_ value: Double?, milliseconds: Bool) -> Date? {
    guard let value, value.isFinite, value > 0 else { return nil }
    return Date(timeIntervalSince1970: milliseconds ? value / 1000 : value)
  }
}
