import Foundation

extension UsageLedger {
  /// User-confirmed intervals belong to this ledger. Raw source events stay intact for reimport.
  public func setAntigravityProPeriods(_ periods: [DateInterval]) throws {
    try lock.withLock {
      try db.transaction {
        let previous = try LedgerProjection.setting(db, "confirmedAgyProPeriods", [DateInterval].self) ?? []
        guard previous != periods else { return }
        try LedgerProjection.save(db, "confirmedAgyProPeriods", periods)
        let writer = try FactWriter(db)
        try streamRows("WHERE source='antigravity'", []) { try writer.write($0) }
        try LedgerProjection.flush(db)
      }
    }
  }

  func rebuildAllFacts() throws {
    try db.execute("DELETE FROM event_facts")
    let writer = try FactWriter(db)
    try streamRows("WHERE source NOT IN ('cursor','devinCLI','devinDesktop')", []) {
      try writer.write($0)
    }
    try rebuildDevin(writer: writer)
    try rebuildCursor(writer: writer)
    try LedgerProjection.flush(db)
    try writer.pricing.catalog.save(to: db)
  }

  func streamRows(
    _ clause: String, _ values: [SQLiteValue], bySession: Bool = false,
    action: (UsageEvent) throws -> Void
  ) throws {
    let index = bySession ? " INDEXED BY raw_by_session " : " "
    let q = try db.statement(
      "SELECT " + LedgerProjection.eventColumns + " FROM events" + index + clause, values)
    while try q.next() {
      try Task.checkCancellation()
      try action(LedgerProjection.raw(q))
    }
  }

  func updateCodexLineage(_ sessions: [SessionMetadata], fileKey: String, stamp: String) throws {
    try lock.withLock {
      try db.transaction {
        _ = try mergeMetadata(sessions)
        try db.run("UPDATE scan_progress SET stamp=? WHERE file_key=? AND source='codex'", [.text(stamp), .text(fileKey)])
      }
    }
  }

  func mergeMetadata(_ rows: [SessionMetadata]) throws -> [SourceKind: Set<String>] {
    guard !rows.isEmpty else { return [:] }
    let get = try db.prepare(
      "SELECT \(LedgerProjection.metadataColumns) FROM sessions WHERE source=? AND id=?")
    let save = try db.prepare(
      "INSERT OR REPLACE INTO sessions(\(LedgerProjection.metadataColumns)) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)"
    )
    var changes: [SourceKind: Set<String>] = [:]
    for incoming in rows {
      try Task.checkCancellation()
      guard !incoming.id.isEmpty else { throw DatabaseError.invalidLedger }
      try get.bind([.text(incoming.source.rawValue), .text(incoming.id)])
      let old = try get.next() ? try LedgerProjection.metadata(get) : nil
      try get.reset()
      let preserveTitle =
        incoming.source == .dsh
        && (incoming.titleUpdatedAt ?? .distantPast) < (old?.titleUpdatedAt ?? .distantPast)
      let userThread = incoming.source == .codex && incoming.role == "user"
      let parent = userThread ? incoming.parentID : incoming.parentID ?? old?.parentID
      let role = incoming.role == "subagent" && old?.isSubagent == true
        ? old?.role ?? incoming.role : incoming.role ?? old?.role
      let row = SessionMetadata(
        source: incoming.source, id: incoming.id,
        title: (preserveTitle ? old?.title : incoming.title) ?? old?.title,
        project: incoming.project ?? old?.project,
        projectName: incoming.projectName ?? old?.projectName,
        directory: incoming.directory ?? old?.directory,
        startedAt: [incoming.startedAt, old?.startedAt].compactMap { $0 }.min(),
        updatedAt: [incoming.updatedAt, old?.updatedAt].compactMap { $0 }.max(),
        parentID: parent, role: role,
        model: incoming.source == .droid ? incoming.model : incoming.model ?? old?.model,
        gitOrigin: incoming.gitOrigin ?? old?.gitOrigin,
        gitBranch: incoming.gitBranch ?? old?.gitBranch,
        titleUpdatedAt: [incoming.titleUpdatedAt, old?.titleUpdatedAt].compactMap { $0 }.max(),
        projectRoot: incoming.project == nil ? old?.projectRoot : incoming.projectRoot)
      guard row != old else { continue }
      try save.bind(LedgerProjection.metadataBindings(row))
      _ = try save.next()
      try save.reset()
      if old?.model != row.model || old?.project != row.project
        || old?.projectName != row.projectName || old?.projectRoot != row.projectRoot
      {
        changes[row.source, default: []].insert(row.id)
      }
    }
    return changes
  }

  func refreshFacts(
    _ events: [UsageEvent], changedMetadata: [SourceKind: Set<String>], replaced: SourceKind?
  ) throws {
    let writer = try FactWriter(db)
    var devin = Set<String>()
    var cursor = replaced == .cursor
    for event in events {
      switch event.source {
      case .cursor: cursor = true
      case .devinCLI, .devinDesktop: devin.insert(event.sessionID)
      default:
        if changedMetadata[event.source]?.contains(event.sessionID) != true {
          try writer.write(event)
        }
      }
    }
    for (kind, ids) in changedMetadata {
      if kind == .cursor {
        cursor = true
        continue
      }
      if kind == .devinCLI || kind == .devinDesktop {
        devin.formUnion(ids)
        continue
      }
      for id in ids {
        try streamRows(
          "WHERE source=? AND session_id=?", [.text(kind.rawValue), .text(id)], bySession: true
        ) { try writer.write($0) }
      }
    }
    if !devin.isEmpty { try rebuildDevin(sessions: devin, writer: writer) }
    if cursor { try rebuildCursor(writer: writer) }
    try LedgerProjection.flush(db)
  }

  func rebuildDevin(sessions: Set<String>? = nil, writer provided: FactWriter? = nil) throws {
    let writer = try provided ?? FactWriter(db)
    let ids: Set<String>
    if let sessions {
      ids = sessions
    } else {
      let q = try db.prepare(
        "SELECT DISTINCT session_id FROM events WHERE source IN ('devinCLI','devinDesktop')")
      var found = Set<String>()
      while try q.next() { if let id = q.text(0) { found.insert(id) } }
      ids = found
    }
    let remove = try db.prepare(
      "DELETE FROM event_facts WHERE source IN ('devinCLI','devinDesktop') AND session_id=?")
    let choice = try db.prepare(
      """
      SELECT source, max(coalesce(reported_total,CASE WHEN input IS NOT NULL AND output IS NOT NULL
          THEN input+output+coalesce(cache_read,0)+coalesce(cache_write,0) END)) FROM events INDEXED BY raw_by_session
      WHERE source IN ('devinCLI','devinDesktop') AND session_id=? GROUP BY source
      """)
    // Desktop totals cover the entire physical session, including its CLI branches.
    let branches = try db.prepare("SELECT id,parent_id FROM sessions WHERE source='devinCLI' AND role='subagent' AND id GLOB 'devin-branch:*' AND parent_id IS NOT NULL")
    var ownerByBranch = [String: String](), branchesByOwner = [String: [String]]()
    while try branches.next() {
      if let child = branches.text(0), let owner = branches.text(1) {
        ownerByBranch[child] = owner
        branchesByOwner[owner, default: []].append(child)
      }
    }
    for owner in Set(ids.map { ownerByBranch[$0] ?? $0 }) {
      let family = [owner] + (branchesByOwner[owner] ?? [])
      var hasCLI = false, cliPositive = false, desktopPositive = false
      for id in family {
        try remove.bind(.text(id), at: 1)
        _ = try remove.next()
        try remove.reset()
        try choice.bind(.text(id), at: 1)
        while try choice.next() {
          let positive = (choice.integer(1) ?? 0) > 0
          if choice.text(0) == SourceKind.devinCLI.rawValue {
            hasCLI = true
            cliPositive = cliPositive || positive
          } else {
            desktopPositive = desktopPositive || positive
          }
        }
        try choice.reset()
      }
      let kind: SourceKind = cliPositive || (hasCLI && !desktopPositive) ? .devinCLI : .devinDesktop
      for id in kind == .devinCLI ? family : [owner] {
        try streamRows(
          "WHERE source=? AND session_id=?", [.text(kind.rawValue), .text(id)], bySession: true
        ) { try writer.write($0) }
      }
    }
  }

  func rebuildCursor(writer provided: FactWriter? = nil) throws {
    let writer = try provided ?? FactWriter(db)
    let config =
      try LedgerProjection.setting(db, "cursor", CursorQueryConfig.self) ?? CursorQueryConfig()
    var raw: [UsageEvent] = []
    try streamRows("WHERE source='cursor'", []) { raw.append($0) }
    let result = CursorReader.reconcile(
      raw, projects: config.projects, preferredCSV: config.csv, coverage: config.coverage)
    try db.execute("DELETE FROM event_facts WHERE source='cursor'; DELETE FROM cursor_pending;")
    let bots = CursorActivity.grokBotSessions(in: result.events)
    for event in result.events { try writer.write(event, bot: bots.contains(event.sessionID)) }
    let add = try db.prepare("INSERT OR IGNORE INTO cursor_pending VALUES(?)")
    for event in result.pending {
      try add.bind(.text(event.id), at: 1)
      _ = try add.next()
      try add.reset()
    }
  }

  public func syncSessions(_ rows: [SessionMetadata], source: SourceKind) throws {
    guard rows.allSatisfy({ $0.source == source }) else { throw DatabaseError.invalidLedger }
    try lock.withLock {
      try db.transaction {
        let changes = try mergeMetadata(rows)
        if !changes.isEmpty { try refreshFacts([], changedMetadata: changes, replaced: nil) }
      }
    }
  }

  public func configureCursor(userDirectory: URL?, preferredCSV: URL?, coverage: DateInterval?)
    throws
  {
    let path = userDirectory?.standardizedFileURL.path
    let stamp = try userDirectory.map(cursorIndexStamp)
    let previous = try read {
      try LedgerProjection.setting(readDB, "cursor", CursorQueryConfig.self) ?? CursorQueryConfig()
    }
    let sameIndex = previous.userPath == path && previous.indexStamp == stamp
    let projects =
      sameIndex
      ? previous.projects
      : try userDirectory.map { try CursorWorkspaceIndex.load(userDirectory: $0) } ?? [:]
    let config = CursorQueryConfig(
      projects: projects, userPath: path, indexStamp: stamp, csv: preferredCSV, coverage: coverage)
    guard config != previous else { return }
    try lock.withLock {
      try db.transaction {
        guard
          config
            != (try LedgerProjection.setting(db, "cursor", CursorQueryConfig.self)
              ?? CursorQueryConfig())
        else { return }
        try LedgerProjection.save(db, "cursor", config)
        try rebuildCursor()
        try LedgerProjection.flush(db)
      }
    }
  }

  /// No content from these files is read to check freshness. When the selected
  /// index did not change, restoring UI preferences doesn't reopen a large DB.
  private func cursorIndexStamp(_ url: URL) throws -> String {
    let root = url.resolvingSymlinksInPath().standardizedFileURL
    let fm = FileManager.default
    var files = ["globalStorage/state.vscdb", "globalStorage/state.vscdb-wal"]
    let workspaces = root.appending(path: "workspaceStorage")
    if fm.fileExists(atPath: workspaces.path),
      workspaces.resolvingSymlinksInPath().path.hasPrefix(root.path + "/")
    {
      files += try fm.contentsOfDirectory(atPath: workspaces.path).sorted().map {
        "workspaceStorage/" + $0 + "/workspace.json"
      }
    }
    return try files.map { relative in
      let file = root.appending(path: relative)
      guard file.resolvingSymlinksInPath().path.hasPrefix(root.path + "/"),
        fm.fileExists(atPath: file.path)
      else { return "-" }
      let attrs = try fm.attributesOfItem(atPath: file.path)
      return
        "\(relative):\(attrs[.systemFileNumber] ?? "")/\(attrs[.size] ?? "")/\((attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
    }.joined(separator: "|")
  }

  public func setProjectAliases(_ aliases: [String: String]) throws {
    try lock.withLock {
      try db.transaction {
        let old = try LedgerProjection.setting(db, "aliases", [String: String].self) ?? [:]
        guard aliases != old else { return }
        let changed = Set(old.keys).union(aliases.keys).filter { old[$0] != aliases[$0] }
        try LedgerProjection.save(db, "aliases", aliases)
        // A display/edit affects project groups only. A rename must not
        // recalculate prices, reread transcripts or merge equal basenames.
        try db.execute(
          "CREATE TEMP TABLE IF NOT EXISTS alias_changes(key TEXT PRIMARY KEY) WITHOUT ROWID; DELETE FROM alias_changes"
        )
        let keys = Set(changed).union(changed.compactMap { old[$0] }.map { "alias:" + $0 })
        for key in keys { try db.run("INSERT INTO alias_changes VALUES(?)", [.text(key)]) }
        let select = try db.prepare(
          """
          SELECT DISTINCT f.source,f.session_id,f.project,s.project,s.project_name,s.project_root
          FROM event_facts f LEFT JOIN sessions s ON f.source=s.source AND f.session_id=s.id
          WHERE f.project_key IN (SELECT key FROM alias_changes) OR f.project IN (SELECT key FROM alias_changes)
                 OR s.project IN (SELECT key FROM alias_changes) OR s.project_root IN (SELECT key FROM alias_changes)
          """)
        struct Edit {
          let source: String
          let session: String
          let raw: String?
          let key: String
          let display: String
        }
        var edits: [Edit] = []
        var resolver = ProjectResolver()
        while try select.next() {
          try Task.checkCancellation()
          guard let source = select.text(0), let session = select.text(1) else { continue }
          let raw = select.text(2)
          var canonical = select.text(5) ?? select.text(3)
          if canonical == nil, let raw {
            canonical = resolver.resolve(directory: raw).key ?? raw
          }
          let alias = canonical.flatMap { aliases[$0] } ?? select.text(3).flatMap { aliases[$0] } ?? raw.flatMap { aliases[$0] }
          let key = alias.map { "alias:" + $0 } ?? canonical ?? ""
          let display =
            alias ?? select.text(4) ?? canonical.map { ($0 as NSString).lastPathComponent } ?? ""
          edits.append(Edit(source: source, session: session, raw: raw, key: key, display: display))
        }
        let update = try db.prepare(
          "UPDATE event_facts INDEXED BY facts_by_session_hour SET project_key=?,display_name=? WHERE source=? AND session_id=? AND project IS ? AND (project_key<>? OR display_name<>?)"
        )
        for e in edits {
          try update.bind([
            .text(e.key), .text(e.display), .text(e.source), .text(e.session), .text(e.raw),
            .text(e.key), .text(e.display),
          ])
          _ = try update.next()
          try update.reset()
        }
        try LedgerProjection.flush(db)
      }
    }
  }

  // Older path-only sources grouped repositories by their folder, while other
  // harnesses already used the Git origin. Re-key aggregates without repricing.
  func migrateProjectPaths() throws {
    let paths = try db.prepare("SELECT DISTINCT project_key FROM hourly WHERE project_key GLOB '/*'")
    var resolver = ProjectResolver()
    let aliases = try LedgerProjection.setting(db, "aliases", [String:String].self) ?? [:]
    var edits = [(String, String, String)]()
    while try paths.next() {
      guard let path = paths.text(0) else { continue }
      let project = resolver.resolve(directory: path)
      guard let canonical = project.key, canonical != path else { continue }
      let alias = aliases[canonical] ?? aliases[path]
      edits.append((path, alias.map { "alias:" + $0 } ?? canonical, alias ?? project.name ?? path))
    }
    for (old, key, display) in edits {
      try db.run("UPDATE event_facts SET project_key=?,display_name=? WHERE project_key=?", [.text(key), .text(display), .text(old)])
    }
    if !edits.isEmpty { try LedgerProjection.flush(db) }
  }

  public func reprice() throws {
    try lock.withLock { try db.transaction { try rebuildAllFacts() } }
  }
}
