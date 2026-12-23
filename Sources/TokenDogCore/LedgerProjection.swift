import Foundation

enum LedgerProjection {
  static let unknownHour: Int = -9_000_000_000_000
  static let eventColumns =
    "source,id,session_id,project,model,provider,event_time,input,output,cache_read,cache_write,reasoning,reported_total,duration_ms,first_token_ms,reported_speed,context_tokens,context_window,turn_duration_ms,turn_first_token_ms,outcome,turn_output_tokens,factory_credits,observation_start,observation_end,cache_write_1h,service_mode,codex_credits"
  static let metadataColumns =
    "source,id,title,project,project_name,directory,started_at,updated_at,parent_id,role,model,git_origin,git_branch,title_updated_at,project_root"
  static let dimensions =
    "source,session_id,hour,project_key,display_name,model_key,channel,bot,price_reason,price_tier,rate_provider,quarter"
  static let metrics = [
    ("events", "1"), ("known", "total IS NOT NULL"), ("tokens", "coalesce(total,0)"),
    ("input_tokens", "coalesce(input,0)"), ("output_tokens", "coalesce(output,0)"),
    ("reads", "coalesce(cache_read,0)"),
    ("writes", "coalesce(cache_write,0)"), ("reasoning_tokens", "coalesce(reasoning,0)"),
    ("usd", "CASE WHEN currency='USD' THEN amount ELSE 0 END"),
    ("cny", "CASE WHEN currency='CNY' THEN amount ELSE 0 END"),
    ("usd_events", "coalesce(currency='USD',0)"), ("cny_events", "coalesce(currency='CNY',0)"),
    ("priced_tokens", "CASE WHEN amount IS NOT NULL THEN coalesce(total,0) ELSE 0 END"),
    ("priced_events", "amount IS NOT NULL"),
    ("carried_tokens", "CASE WHEN price_status='carried' THEN coalesce(total,0) ELSE 0 END"),
    ("timed_output", "CASE WHEN duration_ms>0 AND output IS NOT NULL THEN output ELSE 0 END"),
    ("output_ms", "CASE WHEN duration_ms>0 AND output IS NOT NULL THEN duration_ms ELSE 0 END"),
    ("timed_total", "CASE WHEN duration_ms>0 AND total IS NOT NULL THEN total ELSE 0 END"),
    ("total_ms", "CASE WHEN duration_ms>0 AND total IS NOT NULL THEN duration_ms ELSE 0 END"),
    ("speed_samples", "duration_ms>0 AND output IS NOT NULL"),
    ("fsc_sum", "coalesce(factory_credits,0)"), ("fsc_count", "factory_credits IS NOT NULL"),
    ("requests", SubscriptionAttribution.requestMeter), ("input_known", "input IS NOT NULL"),
    ("output_known", "output IS NOT NULL"), ("reads_known", "cache_read IS NOT NULL"),
    ("writes_known", "cache_write IS NOT NULL"), ("reasoning_known", "reasoning IS NOT NULL"),
  ]
  static func install(_ db: SQLiteConnection, upgrading: Bool) throws {
    if upgrading {
      try db.execute(
        """
        CREATE TABLE sessions (source TEXT NOT NULL,id TEXT NOT NULL,title TEXT,project TEXT,project_name TEXT,
            directory TEXT,started_at REAL,updated_at REAL,parent_id TEXT,role TEXT,model TEXT,git_origin TEXT,git_branch TEXT,title_updated_at REAL,
            PRIMARY KEY(source,id)) WITHOUT ROWID;
        CREATE TABLE event_facts (source TEXT NOT NULL,id TEXT NOT NULL,session_id TEXT NOT NULL,
            project TEXT,model TEXT,provider TEXT,event_time REAL,input INTEGER,output INTEGER,cache_read INTEGER,
            cache_write INTEGER,reasoning INTEGER,reported_total INTEGER,duration_ms REAL,first_token_ms REAL,reported_speed REAL,
            project_key TEXT NOT NULL,display_name TEXT NOT NULL,model_key TEXT NOT NULL,channel TEXT NOT NULL,bot INTEGER NOT NULL,
            hour INTEGER NOT NULL,total INTEGER,currency TEXT,amount REAL,price_status TEXT NOT NULL,
            price_reason TEXT NOT NULL,price_version TEXT NOT NULL,price_detail TEXT,PRIMARY KEY(source,id)) WITHOUT ROWID;
        CREATE INDEX facts_by_hour ON event_facts(hour);
        CREATE INDEX facts_by_session_hour ON event_facts(source,session_id,hour);
        CREATE INDEX facts_by_session_time ON event_facts(source,session_id,event_time,id);
        CREATE INDEX facts_timed ON event_facts(event_time DESC,id)
            WHERE reported_speed IS NOT NULL OR (duration_ms>0 AND output IS NOT NULL);
        CREATE INDEX facts_first_token ON event_facts(event_time) WHERE first_token_ms IS NOT NULL;
        CREATE INDEX raw_by_session ON events(source,session_id);
        CREATE TABLE hourly (source TEXT NOT NULL,session_id TEXT NOT NULL,hour INTEGER NOT NULL,project_key TEXT NOT NULL,
            display_name TEXT NOT NULL,model_key TEXT NOT NULL,channel TEXT NOT NULL,bot INTEGER NOT NULL,price_reason TEXT NOT NULL,
            \(metrics.map { $0.0 + " NUMERIC NOT NULL" }.joined(separator: ",")), first_at REAL,last_at REAL,
            PRIMARY KEY(source,session_id,hour,project_key,display_name,model_key,channel,bot,price_reason)) WITHOUT ROWID;
        CREATE INDEX hourly_time ON hourly(hour);
        CREATE INDEX hourly_project ON hourly(project_key,hour);
        CREATE INDEX hourly_model ON hourly(model_key,hour);
        CREATE TABLE query_settings(key TEXT PRIMARY KEY,value TEXT NOT NULL) WITHOUT ROWID;
        CREATE TABLE cursor_pending(id TEXT PRIMARY KEY) WITHOUT ROWID;
        """)
    }
    try db.execute(
      """
      CREATE TEMP TABLE dirty_hours(source TEXT NOT NULL,session_id TEXT NOT NULL,hour INTEGER NOT NULL,
          PRIMARY KEY(source,session_id,hour)) WITHOUT ROWID;
      CREATE TEMP TRIGGER facts_added AFTER INSERT ON main.event_facts BEGIN
          INSERT INTO dirty_hours VALUES(NEW.source,NEW.session_id,NEW.hour) ON CONFLICT DO NOTHING; END;
      CREATE TEMP TRIGGER facts_removed AFTER DELETE ON main.event_facts BEGIN
          INSERT INTO dirty_hours VALUES(OLD.source,OLD.session_id,OLD.hour) ON CONFLICT DO NOTHING; END;
      CREATE TEMP TRIGGER facts_changed AFTER UPDATE ON main.event_facts BEGIN
          INSERT INTO dirty_hours VALUES(OLD.source,OLD.session_id,OLD.hour) ON CONFLICT DO NOTHING;
          INSERT INTO dirty_hours VALUES(NEW.source,NEW.session_id,NEW.hour) ON CONFLICT DO NOTHING; END;
      """)
  }

  static func flush(_ db: SQLiteConnection) throws {
    let scope = "(source,session_id,hour) IN (SELECT source,session_id,hour FROM dirty_hours)"
    try db.execute(
      """
      DELETE FROM hourly WHERE \(scope);
      INSERT INTO hourly(\(dimensions),\(metrics.map(\.0).joined(separator: ",")),first_at,last_at)
      SELECT \(dimensions),\(metrics.map { "coalesce(sum(" + $0.1 + "),0)" }.joined(separator: ",")),
            min(event_time),max(event_time) FROM event_facts INDEXED BY facts_by_session_hour WHERE \(scope) GROUP BY \(dimensions);
      DELETE FROM dirty_hours;
      """)
  }

  static func raw(_ q: SQLiteStatement) throws -> UsageEvent {
    guard let source = q.text(0).flatMap(SourceKind.init(rawValue:)), let id = q.text(1),
      let session = q.text(2)
    else {
      throw DatabaseError.invalidLedger
    }
    var event = UsageEvent(
      id: id, source: source, sessionID: session, project: q.text(3), model: q.text(4),
      provider: q.text(5),
      timestamp: q.real(6).map(Date.init(timeIntervalSince1970:)), input: q.integer(7),
      output: q.integer(8),
      cacheRead: q.integer(9), cacheWrite: q.integer(10), reasoning: q.integer(11),
      reportedTotal: q.integer(12),
      durationMS: q.real(13), firstTokenMS: q.real(14), reportedSpeed: q.real(15),
      contextTokens: q.integer(16), contextWindow: q.integer(17), turnDurationMS: q.integer(18), turnFirstTokenMS: q.integer(19),
      turnOutputTokens: q.integer(21), outcome: q.text(20).flatMap(RequestOutcome.init(rawValue:)))
    event.factoryCredits = q.real(22)
    event.observationStart = q.real(23).map(Date.init(timeIntervalSince1970:))
    event.observationEnd = q.real(24).map(Date.init(timeIntervalSince1970:))
    event.cacheWrite1h = q.integer(25)
    event.serviceMode = q.text(26)
    event.inferredCodexCredits = q.integer(27).map { $0 == 1 }
    return event
  }

  static func metadata(_ q: SQLiteStatement) throws -> SessionMetadata {
    guard let source = q.text(0).flatMap(SourceKind.init(rawValue:)), let id = q.text(1) else {
      throw DatabaseError.invalidLedger
    }
    return SessionMetadata(
      source: source, id: id, title: q.text(2), project: q.text(3), projectName: q.text(4),
      directory: q.text(5),
      startedAt: q.real(6).map(Date.init(timeIntervalSince1970:)),
      updatedAt: q.real(7).map(Date.init(timeIntervalSince1970:)),
      parentID: q.text(8), role: q.text(9), model: q.text(10), gitOrigin: q.text(11),
      gitBranch: q.text(12), titleUpdatedAt: q.real(13).map(Date.init(timeIntervalSince1970:)), projectRoot: q.text(14))
  }
  static func bindings(_ e: UsageEvent) -> [SQLiteValue] {
    [
      .text(e.source.rawValue), .text(e.id), .text(e.sessionID), .text(e.project), .text(e.model),
      .text(e.provider),
      .real(e.timestamp?.timeIntervalSince1970), .integer(e.input), .integer(e.output),
      .integer(e.cacheRead), .integer(e.cacheWrite),
      .integer(e.reasoning), .integer(e.reportedTotal), .real(e.durationMS), .real(e.firstTokenMS),
      .real(e.reportedSpeed), .integer(e.contextTokens), .integer(e.contextWindow), .integer(e.turnDurationMS), .integer(e.turnFirstTokenMS), .text(e.outcome?.rawValue), .integer(e.turnOutputTokens),
      .real(e.factoryCredits), .real(e.observationStart?.timeIntervalSince1970), .real(e.observationEnd?.timeIntervalSince1970),
      .integer(e.cacheWrite1h), .text(e.serviceMode), .integer(e.inferredCodexCredits.map { $0 ? 1 : 0 }),
    ]
  }
  static func metadataBindings(_ m: SessionMetadata) -> [SQLiteValue] {
    [
      .text(m.source.rawValue), .text(m.id), .text(m.title), .text(m.project), .text(m.projectName),
      .text(m.directory),
      .real(m.startedAt?.timeIntervalSince1970), .real(m.updatedAt?.timeIntervalSince1970),
      .text(m.parentID), .text(m.role), .text(m.model), .text(m.gitOrigin), .text(m.gitBranch),
      .real(m.titleUpdatedAt?.timeIntervalSince1970), .text(m.projectRoot),
    ]
  }
  static func setting<T: Decodable>(_ db: SQLiteConnection, _ key: String, _ type: T.Type) throws
    -> T?
  {
    let q = try db.statement("SELECT value FROM query_settings WHERE key=?", [.text(key)])
    guard try q.next(), let s = q.text(0) else { return nil }
    return try JSONDecoder().decode(type, from: Data(s.utf8))
  }
  static func save<T: Encodable>(_ db: SQLiteConnection, _ key: String, _ value: T) throws {
    let text = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    try db.run("INSERT OR REPLACE INTO query_settings VALUES(?,?)", [.text(key), .text(text)])
  }
}

struct CursorQueryConfig: Codable, Equatable {
  var projects: [String: String] = [:]
  var userPath: String?
  var indexStamp: String?
  var csv: URL?
  var coverage: DateInterval?
}

/// Derived rows carry the complete unit prices used at ingestion. A detail page
/// does not reprice old events merely because a preference or catalog changed.
struct StoredPriceTerms: Codable, Hashable {
  let cacheWriteDefault: CacheWriteDefault?
  let url: URL, from: Date, input: Decimal, output: Decimal
  let read: Decimal?, write: Decimal?
  // Absent unless set, so terms stored before these fields keep their identity.
  let baseContext: Bool?
  let speedDefault: Bool?
  let unrecordedWrite: Bool?
  init(_ price: MoneyEstimate) {
    baseContext = price.usesBaseContext ? true : nil
    speedDefault = price.speedDefault ? true : nil
    unrecordedWrite = price.unrecordedWrite ? true : nil
    cacheWriteDefault = price.cacheWriteDefault
    url = price.sourceURL
    from = price.effectiveFrom
    input = price.inputPerMillion
    output = price.outputPerMillion
    read = price.cacheReadPerMillion
    write = price.cacheWritePerMillion
  }
}

final class FactWriter {
  private let db: SQLiteConnection
  private let insert: SQLiteStatement
  private let lookup: SQLiteStatement
  private var known: [SourceKind: [String: SessionMetadata]] = [:]
  private var projectResolver = ProjectResolver()
  private let aliases: [String: String]
  private let agyProPeriods: [DateInterval]
  let pricing: FactPricing

  init(_ db: SQLiteConnection) throws {
    self.db = db
    aliases = (try LedgerProjection.setting(db, "aliases", [String: String].self)) ?? [:]
    agyProPeriods = try LedgerProjection.setting(db, "confirmedAgyProPeriods", [DateInterval].self) ?? []
    pricing = try FactPricing(db, catalog: PriceBook.updates.snapshot())
    insert = try db.prepare(
      """
      INSERT INTO event_facts(\(LedgerProjection.eventColumns),project_key,display_name,model_key,channel,bot,
         hour,total,currency,amount,price_status,price_reason,price_version,price_ref,price_exact,price_tier)
      VALUES(\(Array(repeating:"?",count:LedgerProjection.eventColumns.split(separator:",").count + 15).joined(separator:","))) ON CONFLICT(source,id) DO UPDATE SET
      \((LedgerProjection.eventColumns.components(separatedBy:",").dropFirst(2) +
               ["project_key","display_name","model_key","channel","bot","hour","total","currency","amount","price_status","price_reason","price_version","price_ref","price_exact","price_tier"])
                .map{"\($0)=excluded.\($0)"}.joined(separator:","))
      """)
    lookup = try db.prepare(
      "SELECT \(LedgerProjection.metadataColumns) FROM sessions WHERE source=? AND id=?")
  }

  private func session(_ e: UsageEvent) throws -> SessionMetadata {
    if let saved = known[e.source]?[e.sessionID] { return saved }
    try lookup.bind([.text(e.source.rawValue), .text(e.sessionID)])
    let meta: SessionMetadata
    if try lookup.next() {
      meta = try LedgerProjection.metadata(lookup)
    } else {
      meta = SessionMetadata(source: e.source, id: e.sessionID)
      try db.run(
        "INSERT INTO sessions(source,id) VALUES(?,?)",
        [.text(e.source.rawValue), .text(e.sessionID)])
    }
    try lookup.reset()
    known[e.source, default: [:]][e.sessionID] = meta
    return meta
  }

  func write(_ e: UsageEvent, bot: Bool = false) throws {
    try Task.checkCancellation()
    let m = try session(e)
    var project = m.projectRoot ?? m.project ?? e.project
    if m.project == nil, let folder = project {
      project = projectResolver.resolve(directory: folder).key ?? folder
    }
    let override = project.flatMap { aliases[$0] } ?? m.project.flatMap { aliases[$0] } ?? e.project.flatMap { aliases[$0] }
    let key = override.map { "alias:" + $0 } ?? project ?? ""
    let display =
      override ?? m.projectName ?? project.map { ($0 as NSString).lastPathComponent } ?? ""
    let fallback = e.source == .codex ? m.model : nil
    let model = e.model ?? fallback
    let usesAgyPro = e.source == .antigravity && e.provider == nil && e.timestamp.map { time in
      agyProPeriods.contains { $0.start <= time && time < $0.end }
    } == true
    var normalized = UsageEvent(
      id: e.id, source: e.source, sessionID: e.sessionID, project: e.project, model: model,
      provider: usesAgyPro ? "google-ai-pro" : e.provider,
      timestamp: e.timestamp, input: e.input, output: e.outputIncludingReasoning, cacheRead: e.cacheRead,
      cacheWrite: e.cacheWrite, reasoning: e.reasoning,
      reportedTotal: e.reportedTotal, durationMS: e.durationMS, firstTokenMS: e.firstTokenMS,
      reportedSpeed: e.reportedSpeed, contextTokens: e.contextTokens, contextWindow: e.contextWindow,
      turnDurationMS: e.turnDurationMS, turnFirstTokenMS: e.turnFirstTokenMS, turnOutputTokens: e.turnOutputTokens, outcome: e.outcome)
    normalized.factoryCredits = e.factoryCredits
    normalized.observationStart = e.observationStart
    normalized.observationEnd = e.observationEnd
    normalized.cacheWrite1h = e.cacheWrite1h
    normalized.serviceMode = e.serviceMode
    normalized.inferredCodexCredits = e.inferredCodexCredits
    let hour =
      e.timestamp.flatMap { Int(exactly: floor($0.timeIntervalSince1970 / 3600) * 3600) }
      ?? LedgerProjection.unknownHour
    let values =
      LedgerProjection.bindings(normalized) + [
        .text(key), .text(display), .text(model.map(PriceBook.canonicalModel) ?? ""),
        .text(normalized.billingChannelCode), .integer(bot ? 1 : 0),
        .integer(hour), .integer(e.total),
      ] + (try pricing.bindings(for: normalized))
    try insert.bind(values)
    _ = try insert.next()
    try insert.reset()
  }
}
