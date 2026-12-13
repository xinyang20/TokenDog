import Foundation

private struct Selection {
  var clauses: [String] = []
  var parameters: [SQLiteValue] = []
  var sql: String { clauses.isEmpty ? "" : " WHERE " + clauses.joined(separator: " AND ") }
  mutating func predicate(_ sql: String, _ values: SQLiteValue...) {
    clauses.append("(" + sql + ")")
    parameters += values
  }
  init(_ filter: LedgerFilter, timeColumn: String? = nil, session: (SourceKind, String)? = nil) {
    if let source = filter.source {
      let sources = filter.includesToolSources ? source.toolSources : [source]
      clauses.append("source IN (" + sources.map { _ in "?" }.joined(separator: ",") + ")")
      parameters += sources.map { .text($0.rawValue) }
    }
    if filter.hidesCodexAutoReview {
      predicate("""
        source<>'codex' OR (model_key NOT IN (
          SELECT key FROM (SELECT DISTINCT model_key AS key FROM hourly) WHERE codex_review_model(key)
        ) AND session_id NOT IN (
          SELECT id FROM sessions WHERE source='codex' AND (role='guardian_review' OR codex_review_model(model))
        ))
        """)
    }
    if let session { predicate("source=? AND session_id=?", .text(session.0.rawValue), .text(session.1)) }
    if let project = filter.project { predicate("project_key=?", .text(project)) }
    if let model = filter.model { predicate("model_key=?", .text(model)) }
    if let family = filter.modelFamily {
      predicate("model_key IN (SELECT key FROM (SELECT DISTINCT model_key AS key FROM hourly) WHERE filter_model_family(key)=?)", .text(family))
    }
    if let channel = filter.provider { predicate("channel=?", .text(LedgerVocabulary.channelCodes[channel] ?? channel)) }
    if filter.grokBotOnly { predicate("bot=1") }
    if let timeColumn, let interval = filter.interval {
      predicate(
        "\(timeColumn)>=? AND \(timeColumn)<?", .real(interval.start.timeIntervalSince1970),
        .real(interval.end.timeIntervalSince1970))
      if timeColumn == "event_time" { predicate("source<>'droid' OR observation_start>=?", .real(interval.start.timeIntervalSince1970)) }
    }
  }
}

private struct Slices {
  let sql: String
  let parameters: [SQLiteValue]
  init(_ filter: LedgerFilter, session: (SourceKind, String)? = nil) {
    var selected = Selection(filter, session: session)
    let dims = LedgerProjection.dimensions
    let metrics = LedgerProjection.metrics
    let columns = dims + "," + metrics.map(\.0).joined(separator: ",") + ",first_at,last_at"
    guard let interval = filter.interval else {
      sql = "SELECT " + columns + " FROM hourly" + selected.sql
      parameters = selected.parameters
      return
    }
    let lo = interval.start.timeIntervalSince1970
    let hi = interval.end.timeIntervalSince1970
    let fullStart = ceil(lo / 3600) * 3600
    let fullEnd = floor(hi / 3600) * 3600
    selected.predicate("source<>'droid' AND hour>=? AND hour<?", .real(fullStart), .real(fullEnd))
    var statements = ["SELECT " + columns + " FROM hourly" + selected.sql]
    var bindings = selected.parameters
    // Half-hour time zones and partial-hour user ranges must not silently
    // include a complete hour. Read only the boundary requests in SQL.
    if fullStart != lo || fullEnd != hi {
      var edge = Selection(filter, timeColumn: "event_time", session: session)
      edge.predicate("source<>'droid' AND (hour<? OR hour>=?)", .real(fullStart), .real(fullEnd))
      statements.append(
        "SELECT " + dims + ","
          + metrics.map { "coalesce(" + $0.1 + ",0) AS " + $0.0 }.joined(separator: ",")
          + ",event_time AS first_at,event_time AS last_at FROM event_facts" + edge.sql)
      bindings += edge.parameters
    }
    if filter.source == nil || filter.source == .droid {
      var droid = Selection(filter, timeColumn: "event_time", session: session)
      droid.predicate("source='droid'")
      statements.append("SELECT " + dims + "," + metrics.map { "coalesce(" + $0.1 + ",0) AS " + $0.0 }.joined(separator: ",")
        + ",observation_start AS first_at,event_time AS last_at FROM event_facts" + droid.sql)
      bindings += droid.parameters
    }
    sql = statements.joined(separator: " UNION ALL ")
    parameters = bindings
  }
}

private func sums(_ alias: String = "") -> String {
  let metrics = LedgerProjection.metrics.map { "coalesce(sum(" + alias + $0.0 + "),0)" }
  let fields = ["source","channel","price_tier","usd","cny","usd_events","cny_events","priced_tokens"].map { alias + $0 }
  return (metrics + ["monthly_amounts(strftime('%Y-%m'," + alias + "first_at,'unixepoch','localtime')," + fields.joined(separator: ",") + ")"]).joined(separator: ",")
}

private func amount(_ q: SQLiteStatement, _ start: Int32 = 0) -> LedgerTotals {
  var result = LedgerTotals()
  func n(_ i: Int32) -> Int { q.integer(start + i) ?? 0 }
  func r(_ i: Int32) -> Double { q.real(start + i) ?? 0 }
  result.events = n(0)
  result.known = n(1)
  result.tokens = n(2)
  result.input = n(3)
  result.output = n(4)
  result.cacheRead = n(5)
  result.cacheWrite = n(6)
  result.reasoning = n(7)
  result.usd = r(8)
  result.cny = r(9)
  result.usdEvents = n(10)
  result.cnyEvents = n(11)
  result.pricedTokens = n(12)
  result.pricedEvents = n(13)
  result.carriedTokens = n(14)
  result.outputTimed = r(15)
  result.outputMS = r(16)
  result.totalTimed = r(17)
  result.totalMS = r(18)
  result.speedSamples = n(19)
  result.factoryCredits = n(21) > 0 ? r(20) : nil
  if let json = q.text(start + Int32(LedgerProjection.metrics.count)) { result.money = (try? JSONDecoder().decode([MoneyBucket].self, from: Data(json.utf8))) ?? [] }
  return result
}

private func dim(_ d: LedgerDimension) -> String {
  switch d {
  case .model: "model_key"
  case .source: "CASE source WHEN 'devinDesktop' THEN 'devinCLI' ELSE source END"
  case .provider: "channel"
  case .project: "project_key"
  }
}

extension UsageLedger {
  public func filterChoices(in interval: DateInterval?) throws -> [LedgerDimension: [LedgerChoice]] {
    try read {
      var result: [LedgerDimension: [LedgerChoice]] = [:]
      for dimension in LedgerDimension.allCases {
        let slices = Slices(.init(interval: dimension == .provider ? nil : interval))
        let field = dim(dimension)
        let label = dimension == .project ? "min(display_name)" : field
        let query = try readDB.statement("SELECT \(field),\(label),max(last_at) FROM (\(slices.sql)) GROUP BY \(field)", slices.parameters)
        var choices: [String: LedgerChoice] = [:]
        while try query.next() {
          let value = query.text(0) ?? ""
          let raw = dimension == .provider ? LedgerVocabulary.channelLabel(value) : value
          let key = dimension == .model ? FilterModel.family(raw) : raw
          let last = query.real(2).map(Date.init(timeIntervalSince1970:))
          if let old = choices[key], (old.lastActive ?? .distantPast) >= (last ?? .distantPast) { continue }
          choices[key] = LedgerChoice(key: key, displayName: dimension == .model || dimension == .provider ? key : query.text(1) ?? raw, lastActive: last)
        }
        result[dimension] = Array(choices.values)
      }
      return result
    }
  }
  public func totals(_ filter: LedgerFilter = .init()) throws -> LedgerTotals {
    try read { try readTotals(filter) }
  }
  public func periodUsage(_ filter: LedgerFilter, bucket: LedgerBucket, timeZone: TimeZone) throws -> LedgerPeriodUsage {
    try read {
      LedgerPeriodUsage(sources: try readGroups(.source, filter: filter),
                        series: try readSeries(filter, bucket: bucket, by: nil, timeZone: timeZone))
    }
  }
  private func readTotals(_ filter: LedgerFilter) throws -> LedgerTotals {
    let slices = Slices(filter)
    let q = try readDB.statement(
      "SELECT " + sums() + " FROM (" + slices.sql + ")", slices.parameters)
    _ = try q.next()
    return amount(q)
  }
  public func series(
    _ filter: LedgerFilter = .init(), bucket: LedgerBucket = .hour, by: LedgerDimension? = nil
  ) throws -> [LedgerSeriesPoint] {
    try series(filter, bucket: bucket, by: by, timeZone: .current)
  }

  func series(
    _ filter: LedgerFilter = .init(), bucket: LedgerBucket = .hour, by: LedgerDimension? = nil,
    timeZone: TimeZone
  ) throws -> [LedgerSeriesPoint] {
    try read { try readSeries(filter, bucket: bucket, by: by, timeZone: timeZone) }
  }

  private func seriesRanges(_ filter: LedgerFilter, bucket: LedgerBucket, timeZone: TimeZone) throws
    -> (whole: [[Double]], edges: [[Double]])
  {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone

    // Discover only occupied UTC hours. Compute civil boundaries once per populated
    // bucket, including the two occurrences of a local hour when clocks turn back.
    var occupied = Selection(LedgerFilter())
    occupied.predicate("hour != ?", .integer(LedgerProjection.unknownHour))
    if let range = filter.interval {
      occupied.predicate(
        "hour >= ? AND hour < ?",
        .real(floor(range.start.timeIntervalSince1970 / 3600) * 3600),
        .real(range.end.timeIntervalSince1970))
    }
    let hours = try readDB.statement(
      "SELECT DISTINCT hour FROM hourly INDEXED BY hourly_time" + occupied.sql + " ORDER BY hour",
      occupied.parameters)
    // Bind ranges to SQL as [local bucket start, first UTC hour, end UTC hour]
    // or [local bucket start, intersected UTC hour, first instant, end instant].
    var whole = [[Double]]()
    var edges = [[Double]]()
    var lastEnd = -Double.infinity
    while try hours.next() {
      guard let hour = hours.real(0) else { continue }
      var at = max(hour, filter.interval?.start.timeIntervalSince1970 ?? hour, lastEnd)
      let until = min(hour + 3600, filter.interval?.end.timeIntervalSince1970 ?? hour + 3600)
      while at < until {
        guard
          let period = bucket.period(containing: Date(timeIntervalSince1970: at), calendar: calendar),
          period.end.timeIntervalSince1970 > at
        else { throw DatabaseError.invalidLedger }
        let key = period.start.timeIntervalSince1970
        let lo = max(key, filter.interval?.start.timeIntervalSince1970 ?? key)
        let hi = min(
          period.end.timeIntervalSince1970,
          filter.interval?.end.timeIntervalSince1970 ?? period.end.timeIntervalSince1970)
        let firstWhole = ceil(lo / 3600) * 3600
        let afterWhole = floor(hi / 3600) * 3600
        if firstWhole < afterWhole { whole.append([key, firstWhole, afterWhole, lo, hi]) }
        if lo < firstWhole {
          edges.append([key, floor(lo / 3600) * 3600, lo, min(firstWhole, hi), lo, hi])
        }
        if afterWhole < hi && afterWhole >= firstWhole {
          edges.append([key, afterWhole, afterWhole, hi, lo, hi])
        }
        lastEnd = period.end.timeIntervalSince1970
        at = lastEnd
      }
    }
    return (whole, edges)
  }

  private func readSeries(
    _ filter: LedgerFilter, bucket: LedgerBucket, by: LedgerDimension?,
    timeZone: TimeZone = .current
  ) throws -> [LedgerSeriesPoint] {
    let (whole, edges) = try seriesRanges(filter, bucket: bucket, timeZone: timeZone)
    guard !whole.isEmpty || !edges.isEmpty else { return [] }

    // Join preaggregated hours by their indexed range. Only a UTC hour cut by a
    // local calendar boundary or a filter endpoint needs individual event times.
    var inputs = [String]()
    var parameters = [SQLiteValue]()
    let key = "json_extract(b.value,'$[0]')"
    let band = by.map(dim) ?? "''"
    func ranges(_ ranges: [[Double]]) throws -> SQLiteValue {
      .text(String(decoding: try JSONEncoder().encode(ranges), as: UTF8.self))
    }
    if !whole.isEmpty {
      var select = Selection(filter)
      select.predicate(
        "source<>'droid' AND hour >= json_extract(b.value,'$[1]') AND hour < json_extract(b.value,'$[2]')")
      inputs.append(
        "SELECT " + key + " AS slice," + band + " AS band,source,channel,price_tier,"
          + LedgerProjection.metrics.map(\.0).joined(separator: ",")
          + ",first_at FROM json_each(?) b CROSS JOIN hourly INDEXED BY hourly_time" + select.sql)
      parameters += [try ranges(whole)] + select.parameters
    }
    if !edges.isEmpty {
      var select = Selection(filter)
      select.predicate(
        "source<>'droid' AND hour=json_extract(b.value,'$[1]') AND event_time>=json_extract(b.value,'$[2]') AND event_time<json_extract(b.value,'$[3]')"
      )
      inputs.append(
        "SELECT " + key + " AS slice," + band + " AS band,source,channel,price_tier,"
          + LedgerProjection.metrics.map { "coalesce(" + $0.1 + ",0) AS " + $0.0 }.joined(
            separator: ",")
          + ",event_time AS first_at FROM json_each(?) b CROSS JOIN event_facts INDEXED BY facts_by_hour" + select.sql)
      parameters += [try ranges(edges)] + select.parameters
    }
    if filter.source == nil || filter.source == .droid {
      let bounds = Set((whole + edges).map { [$0[0]] + Array($0.suffix(2)) })
      var droid = Selection(filter)
      droid.predicate("source='droid' AND observation_start>=json_extract(b.value,'$[1]') AND event_time>=json_extract(b.value,'$[1]') AND event_time<json_extract(b.value,'$[2]')")
      inputs.append("SELECT " + key + " AS slice," + band + " AS band,source,channel,price_tier,"
        + LedgerProjection.metrics.map { "coalesce(" + $0.1 + ",0) AS " + $0.0 }.joined(separator: ",")
        + ",event_time AS first_at FROM json_each(?) b CROSS JOIN event_facts INDEXED BY droid_facts_time" + droid.sql)
      parameters += [try ranges(Array(bounds))] + droid.parameters
    }
    let q = try readDB.statement(
      "SELECT slice,band," + sums() + " FROM (" + inputs.joined(separator: " UNION ALL ")
        + ") GROUP BY slice,band ORDER BY slice,band", parameters)
    var result: [LedgerSeriesPoint] = []
    while try q.next() {
      if let stamp = q.real(0) {
        result.append(
          LedgerSeriesPoint(
            date: Date(timeIntervalSince1970: stamp),
            key: by == .provider ? LedgerVocabulary.channelLabel(q.text(1) ?? "") : q.text(1) ?? "", totals: amount(q, 2)))
      }
    }
    return result
  }
  public func groups(_ dimension: LedgerDimension, filter: LedgerFilter = .init()) throws
    -> [LedgerGroup]
  {
    try read { try readGroups(dimension, filter: filter) }
  }

  public func sessionProjects(source: SourceKind, id: String, filter: LedgerFilter = .init()) throws
    -> [LedgerGroup]
  {
    try read { try readGroups(.project, filter: filter, session: (source, id)) }
  }

  // Historical provider IDs are kept in the facts; the hourly channel is only a display label.
  // Run this query when the model page requests tariffs, outside the dashboard's startup path.
  public func modelRateRoutes(_ filter: LedgerFilter) throws -> [String: [ModelRateRoute]] {
    try read {
      let selection = Selection(filter, timeColumn: "event_time")
      let q = try readDB.statement(
        "SELECT model_key,source,provider,max(event_time) FROM event_facts" + selection.sql
          + " GROUP BY model_key,source,provider ORDER BY model_key,source,provider", selection.parameters)
      var result: [String: [ModelRateRoute]] = [:]
      while try q.next() {
        guard let key = q.text(0), let source = q.text(1).flatMap(SourceKind.init(rawValue:)) else { continue }
        result[key, default: []].append(ModelRateRoute(source: source, provider: q.text(2), lastActive: q.real(3).map(Date.init(timeIntervalSince1970:))))
      }
      return result
    }
  }
  private func readGroups(_ dimension: LedgerDimension, filter: LedgerFilter, session: (SourceKind, String)? = nil) throws
    -> [LedgerGroup]
  {
    let slices = Slices(filter, session: session)
    let field = dimension == .source ? "tool_key" : dim(dimension)
    let display = dimension == .project ? "min(display_name)" : field
    // Each group reads its winning model below. Compute the ranking once for
    // the entire selection, including the deterministic tie break.
    let q = try readDB.statement(
      """
      WITH data AS (SELECT *,\(dim(.source)) AS tool_key FROM (\(slices.sql))), model_weights AS (
          SELECT \(field) AS grp,model_key AS candidate,SUM(tokens) AS weight FROM data GROUP BY grp,candidate
      ), ranked AS MATERIALIZED (
          SELECT grp,candidate,row_number() OVER(PARTITION BY grp ORDER BY weight DESC,candidate) AS rank FROM model_weights
      )
      SELECT \(field) AS grp,\(display),count(DISTINCT source||':'||session_id),max(last_at),
             group_concat(DISTINCT tool_key),(SELECT candidate FROM ranked WHERE ranked.grp=data.\(field) AND rank=1),
             \(sums()) FROM data GROUP BY grp ORDER BY sum(tokens) DESC,grp
      """, slices.parameters)
    var reasons: [String: [String: Int]] = [:]
    if dimension == .model {
      let r = try readDB.statement(
        "SELECT model_key,price_reason,sum(tokens) FROM (" + slices.sql
          + ") WHERE price_reason!='' GROUP BY model_key,price_reason", slices.parameters)
      while try r.next() {
        if let reason = r.text(1) {
          reasons[r.text(0) ?? "", default: [:]][LedgerVocabulary.reasonLabel(reason)] = r.integer(2) ?? 0
        }
      }
    }
    var result: [LedgerGroup] = []
    while try q.next() {
      let key = q.text(0) ?? ""
      let sources = (q.text(4) ?? "").split(separator: ",").compactMap {
        SourceKind(rawValue: String($0))
      }.sorted { $0.rawValue < $1.rawValue }
      let label =
        q.text(1).flatMap { $0.isEmpty ? nil : $0 } ?? (dimension == .model ? "模型未知" : "未归属")
      result.append(
        LedgerGroup(
          displayName: dimension == .provider ? LedgerVocabulary.channelLabel(label) : label, key: dimension == .provider ? LedgerVocabulary.channelLabel(key) : key, totals: amount(q, 6), sessionCount: q.integer(2) ?? 0,
          lastActive: q.real(3).map(Date.init(timeIntervalSince1970:)), mainModel: q.text(5),
          sources: sources, unpricedReasons: reasons[key] ?? [:]))
    }
    return result
  }

  public func sessions(
    _ filter: LedgerFilter = .init(), search: String = "", sort: LedgerSessionSort = .recent,
    limit: Int = 50, offset: Int = 0, groupByDay: Bool = false
  ) throws -> [LedgerSession] {
    try read { try readSessions(filter, search: search, sort: sort, limit: limit, offset: offset, groupByDay: groupByDay) }
  }
  public func sessionFamilies(_ filter: LedgerFilter, search: String, sort: LedgerSessionSort,
                              limit: Int, offset: Int, groupByDay: Bool = false) throws -> SessionFamilyPage {
    try read {
      let all = try readSessions(filter, search: "", sort: sort, limit: nil, offset: 0, groupByDay: groupByDay)
      // A parent may have no metered requests in the selected period. Keep its
      // metadata as a disclosure header without importing usage from outside the filter.
      var present = Dictionary(grouping: all, by: { $0.metadata.source }).mapValues { Set($0.map { $0.metadata.id }) }
      let visibleParent = filter.hidesCodexAutoReview ? " AND (source<>'codex' OR (coalesce(role,'')<>'guardian_review' AND NOT codex_review_model(model)))" : ""
      let parentQuery = try readDB.prepare("SELECT \(LedgerProjection.metadataColumns) FROM sessions WHERE source=? AND id=?" + visibleParent)
      var withParents = [LedgerSession]()
      for row in all {
        withParents.append(row)
        var child = row.metadata
        while child.isSubagent, let parent = child.parentID,
              present[child.source, default: []].insert(parent).inserted {
          try parentQuery.bind([.text(child.source.rawValue), .text(parent)])
          let meta = try parentQuery.next() ? try LedgerProjection.metadata(parentQuery) : nil
          try parentQuery.reset()
          guard let meta else { break }
          withParents.append(LedgerSession(metadata: meta, totals: LedgerTotals()))
          child = meta
        }
      }
      return try SessionFamily.page(withParents, search: search, limit: max(0, min(limit, 500)), offset: max(0, offset))
    }
  }

  public func session(source: SourceKind, id: String, filter: LedgerFilter = .init()) throws
    -> LedgerSession?
  {
    try read {
      if let row = try readSessions(filter, search: "", sort: .recent, limit: 1, offset: 0, identity: (source, id)).first {
        return row
      }
      let q = try readDB.statement("SELECT \(LedgerProjection.metadataColumns) FROM sessions WHERE source=? AND id=? AND EXISTS (SELECT 1 FROM sessions child WHERE child.source=? AND child.parent_id=?)",
        [.text(source.rawValue), .text(id), .text(source.rawValue), .text(id)])
      return try q.next() ? LedgerSession(metadata: try LedgerProjection.metadata(q), totals: LedgerTotals()) : nil
    }
  }
  // Return only header keys. Expanded groups use the ordinary bounded sessions query.
  public func sessionProjectOrder(_ filter: LedgerFilter, search: String, sort: LedgerSessionSort) throws -> [String] {
    try read {
      let slices = Slices(filter)
      let searchClause = search.isEmpty ? "" : "HAVING instr(lower(coalesce(s.title,'')),lower(?))>0 OR max(instr(lower(d.display_name),lower(?)))>0"
      let searchParams: [SQLiteValue] = search.isEmpty ? [] : [.text(search), .text(search)]
      let sql: String
      if sort == .recent && search.isEmpty {
        // The best session per project has the latest metadata or activity timestamp.
        sql = """
          SELECT d.project_key FROM (\(slices.sql)) d LEFT JOIN sessions s
            ON s.source=d.source AND s.id=d.session_id GROUP BY d.project_key
          ORDER BY max(max(coalesce(d.last_at,s.updated_at),coalesce(s.updated_at,d.last_at))) DESC,d.project_key
          """
      } else {
        sql = """
        WITH d AS (\(slices.sql)), ranked AS (
          SELECT d.project_key AS project,
                 row_number() OVER (ORDER BY \(sessionOrder(sort)) \(sort == .title ? "ASC" : "DESC"),d.source,d.session_id,d.project_key) AS ordinal
          FROM d LEFT JOIN sessions s ON s.source=d.source AND s.id=d.session_id
          GROUP BY d.project_key,d.source,d.session_id \(searchClause)
        )
        SELECT project FROM ranked GROUP BY project ORDER BY min(ordinal)
        """
      }
      let query = try readDB.statement(sql, slices.parameters + searchParams)
      var result: [String] = []
      while try query.next() { if let key = query.text(0) { result.append(key) } }
      return result
    }
  }

  private func sessionOrder(_ sort: LedgerSessionSort) -> String {
    switch sort {
      case .recent: return "CASE WHEN s.updated_at IS NULL THEN max(d.last_at) WHEN max(d.last_at) IS NULL THEN s.updated_at ELSE max(s.updated_at,max(d.last_at)) END"
      case .tokens: return "sum(d.tokens)"
      case .cost, .costCNY:
        let rate = "(SELECT json_extract(payload,'$.rate') FROM monthly_fx WHERE month <= strftime('%Y-%m',d.first_at,'unixepoch','localtime') ORDER BY month DESC LIMIT 1)"
        return sort == .costCNY ? "sum(d.cny + coalesce(d.usd * " + rate + ",0))" : "sum(d.usd + coalesce(d.cny / " + rate + ",0))"
      case .title: return "coalesce(s.title,'') COLLATE NOCASE"
    }
  }
  private func readSessions(
    _ filter: LedgerFilter, search: String, sort: LedgerSessionSort, limit: Int?, offset: Int,
    identity: (SourceKind, String)? = nil, groupByDay: Bool = false
  ) throws -> [LedgerSession] {
    let slices = Slices(filter, session: identity)
    let searchClause: String
    var params = slices.parameters
    if search.isEmpty {
      searchClause = ""
    } else {
      // Find a folder by any matching project, but keep every project in its displayed totals.
      searchClause = "HAVING instr(lower(coalesce(s.title,'')),lower(?))>0 OR max(instr(lower(d.display_name),lower(?)))>0"
      params += [.text(search), .text(search)]
    }
    let direction = sort == .title ? "ASC" : "DESC"
    let sortExpression = sessionOrder(sort)
    // Sorting by recent activity already keeps each natural day together. For other
    // sort modes rank the days by their best session, before applying pagination.
    let groupColumn: String
    let groupOrder: String
    if groupByDay && sort != .recent {
      let day = "date(" + sessionOrder(.recent) + ",'unixepoch','localtime')"
      groupColumn = "first_value(" + sortExpression + ") OVER (PARTITION BY " + day + " ORDER BY "
        + sortExpression + " " + direction + ",d.source,d.session_id) AS best," + day + " AS group_day"
      groupOrder = "best " + direction + ",group_day DESC,"
    } else { groupColumn = "0 AS best"; groupOrder = "" }
    let q = try readDB.statement(
      """
      WITH d AS NOT MATERIALIZED (\(slices.sql)), page AS MATERIALIZED (
        SELECT d.source,d.session_id,\(sortExpression) AS ordering,\(groupColumn)
        FROM d LEFT JOIN sessions s ON s.source=d.source AND s.id=d.session_id
        GROUP BY d.source,d.session_id \(searchClause)
        ORDER BY \(groupOrder)ordering \(direction),d.source,d.session_id LIMIT ? OFFSET ?
      )
      SELECT d.source,d.session_id,s.title,coalesce(nullif(min(d.project_key),''),s.project),min(d.display_name),s.directory,
             CASE WHEN s.started_at IS NULL THEN min(d.first_at) WHEN min(d.first_at) IS NULL THEN s.started_at
                  ELSE min(s.started_at,min(d.first_at)) END,
             CASE WHEN s.updated_at IS NULL THEN max(d.last_at) WHEN max(d.last_at) IS NULL THEN s.updated_at
                  ELSE max(s.updated_at,max(d.last_at)) END AS last,
             s.parent_id,s.role,coalesce(s.model,nullif(min(d.model_key),'')),s.git_origin,s.git_branch,s.title_updated_at,s.project_root,
             \(sums("d.")) FROM page JOIN d ON d.source=page.source AND d.session_id=page.session_id LEFT JOIN sessions s ON s.source=d.source AND s.id=d.session_id
      GROUP BY d.source,d.session_id ORDER BY \(groupOrder)page.ordering \(direction),d.source,d.session_id
      """, params + [.integer(limit.map { max(0, min($0, 500)) } ?? -1), .integer(max(0, offset))])
    var result: [LedgerSession] = []
    while try q.next() {
      result.append(
        LedgerSession(metadata: try LedgerProjection.metadata(q), totals: amount(q, 15)))
    }
    return result
  }

  public func requestStatistics(_ filter: LedgerFilter) throws -> RequestStatistics {
    try read {
      let selection = Selection(filter, timeColumn: "event_time")
      let query = try readDB.statement("""
        SELECT count(*), count(context_tokens), avg(context_tokens), count(occupancy), max(occupancy), sum(reads), sum(prompt)
        FROM (SELECT context_tokens, CASE WHEN context_window>0 THEN 1.0*context_tokens/context_window END AS occupancy,
                     coalesce(cache_read,0) AS reads, coalesce(input,0)+coalesce(cache_read,0)+coalesce(cache_write,0) AS prompt
              FROM event_facts
        """ + selection.sql + ")", selection.parameters)
      _ = try query.next()
      return RequestStatistics(records: query.integer(0) ?? 0, contextSamples: query.integer(1) ?? 0,
                               averageContext: query.real(2), windowSamples: query.integer(3) ?? 0, peakWindowRatio: query.real(4),
                               cacheRead: query.integer(5) ?? 0, promptTokens: query.integer(6) ?? 0)
    }
  }

  public func detailCount(source: SourceKind? = nil, sessionID: String? = nil, filter: LedgerFilter = .init()) throws -> Int {
    try read {
      var selection = Selection(filter, timeColumn: "event_time")
      if let source { selection.predicate("source=?", .text(source.rawValue)) }
      if let sessionID { selection.predicate("session_id=?", .text(sessionID)) }
      let q = try readDB.statement("SELECT count(*) FROM event_facts" + selection.sql, selection.parameters)
      _ = try q.next()
      return q.integer(0) ?? 0
    }
  }

  public func details(
    source: SourceKind? = nil, sessionID: String? = nil, filter: LedgerFilter = .init(), sort: LedgerDetailSort = .recent,
    limit: Int = 100, offset: Int = 0
  ) throws -> [LedgerDetail] {
    try read {
      var selection = Selection(filter, timeColumn: "event_time")
      if let source { selection.predicate("source=?", .text(source.rawValue)) }
      if let sessionID { selection.predicate("session_id=?", .text(sessionID)) }
      // The newest-first list reads straight from its index. Any other order ranks the whole
      // selection by the displayed value, and falls back to newest first between equal values.
      let index = source != nil && sessionID != nil ? "facts_by_session_time" : sort == .recent ? "facts_by_time" : nil
      let ranking = sort == .recent ? "" : "(\(sort.key.sql)) IS NULL,(\(sort.key.sql)) \(sort.ascending ? "ASC" : "DESC"),"
      let q = try readDB.statement(
        "SELECT " + LedgerProjection.eventColumns
          + ",currency,price_status,price_reason,price_version,(SELECT payload FROM price_terms WHERE term_id=event_facts.price_ref),price_exact FROM event_facts"
          + (index.map { " INDEXED BY " + $0 } ?? "")
          + selection.sql + " ORDER BY " + ranking + "event_time DESC,source,id DESC LIMIT ? OFFSET ?",
        selection.parameters + [.integer(max(0, min(limit, 500))), .integer(max(0, offset))])
      let price = Int32(LedgerProjection.eventColumns.split(separator: ",").count)
      var result: [LedgerDetail] = []
      while try q.next() {
        let event = try LedgerProjection.raw(q)
        let status = q.text(price + 1).flatMap(LedgerPriceStatus.init(rawValue:)) ?? .unpriced
        var estimate: MoneyEstimate?
        if let stored = q.text(price + 4), let currency = q.text(price) {
          guard let exact = q.text(price + 5), let amount = Decimal(string: exact, locale: Locale(identifier: "en_US_POSIX")) else { throw DatabaseError.invalidLedger }
          let s = try JSONDecoder().decode(StoredPriceTerms.self, from: Data(stored.utf8))
          estimate = MoneyEstimate(
            amount: amount, currency: currency, sourceURL: s.url, effectiveFrom: s.from,
            inputPerMillion: s.input, outputPerMillion: s.output, cacheReadPerMillion: s.read,
            cacheWritePerMillion: s.write,
            isCarriedForward: status == .carried, cacheWriteDefault: s.cacheWriteDefault,
            usesBaseContext: s.baseContext == true, speedDefault: s.speedDefault == true, unrecordedWrite: s.unrecordedWrite == true)
        }
        result.append(
          LedgerDetail(
            event: event, estimate: estimate, priceStatus: status,
            unpricedReason: q.text(price + 2).flatMap { $0.isEmpty ? nil : LedgerVocabulary.reasonLabel($0) },
            priceVersion: q.text(price + 3) ?? ""))
      }
      return result
    }
  }

  public func sourceStats() throws -> [LedgerSourceStat] {
    try read {
      let q = try readDB.prepare(
        "SELECT source,sum(events),min(first_at),max(last_at) FROM hourly GROUP BY source ORDER BY source"
      )
      var result: [LedgerSourceStat] = []
      while try q.next() {
        if let kind = q.text(0).flatMap(SourceKind.init(rawValue:)) {
          result.append(
            LedgerSourceStat(
              source: kind, events: q.integer(1) ?? 0,
              first: q.real(2).map(Date.init(timeIntervalSince1970:)),
              last: q.real(3).map(Date.init(timeIntervalSince1970:))))
        }
      }
      return result
    }
  }
  public func latestTimed() throws -> (Date, Double, SourceKind)? {
    try read {
      let q = try readDB.prepare(
        """
        SELECT event_time,coalesce(reported_speed,output*1000.0/duration_ms),source FROM event_facts
        WHERE event_time<=unixepoch('now') AND (reported_speed IS NOT NULL OR (duration_ms>0 AND output IS NOT NULL))
        ORDER BY event_time DESC,id LIMIT 1
        """)
      guard try q.next(), let t = q.real(0), let v = q.real(1),
        let kind = q.text(2).flatMap(SourceKind.init(rawValue:))
      else { return nil }
      return (Date(timeIntervalSince1970: t), v, kind)
    }
  }
  public func outcomes(_ filter: LedgerFilter = .init()) throws -> LedgerOutcomeCounts {
    try read {
      var selection = Selection(filter, timeColumn: "event_time")
      selection.predicate("outcome IS NOT NULL")
      let q = try readDB.statement(
        "SELECT outcome,count(*) FROM event_facts" + selection.sql + " GROUP BY outcome", selection.parameters)
      var counts = LedgerOutcomeCounts()
      while try q.next() {
        let n = q.integer(1) ?? 0
        switch q.text(0).flatMap(RequestOutcome.init(rawValue:)) {
        case .completed: counts.completed += n
        case .failed: counts.failed += n
        case .cancelled: counts.cancelled += n
        case nil: break
        }
      }
      return counts
    }
  }
  public func dashboard(_ filter: LedgerFilter = .init(), bucket: LedgerBucket = .day) throws
    -> LedgerDashboard
  {
    try read {
      let slices = Slices(filter)
      let counts = try readDB.statement(
        "SELECT count(DISTINCT source||':'||session_id),count(DISTINCT nullif(project_key,'')) FROM ("
          + slices.sql + ")", slices.parameters)
      _ = try counts.next()
      func median(_ measurement: String, where valid: String) throws -> Double? {
        var selection = Selection(filter, timeColumn: "event_time")
        selection.predicate(valid)
        let q = try readDB.statement(
          """
          WITH sorted AS (SELECT \(measurement) AS val,row_number() OVER (ORDER BY \(measurement)) AS n,count(*) OVER() AS total
          FROM event_facts \(selection.sql)) SELECT avg(val) FROM sorted WHERE n IN ((total+1)/2,(total+2)/2)
          """, selection.parameters)
        _ = try q.next()
        return q.real(0)
      }
      return LedgerDashboard(
        totals: try readTotals(filter), sessionCount: counts.integer(0) ?? 0,
        projectCount: counts.integer(1) ?? 0,
        medianSpeed: try median(
          "coalesce(reported_speed,output*1000.0/duration_ms)",
          where: "reported_speed IS NOT NULL OR (duration_ms>0 AND output IS NOT NULL)"),
        medianFirstTokenMS: try median("first_token_ms", where: "first_token_ms IS NOT NULL"),
        series: try readSeries(filter, bucket: bucket, by: nil),
        projects: try readGroups(.project, filter: filter),
        models: try readGroups(.model, filter: filter),
        sources: try readGroups(.source, filter: filter),
        recentSessions: try readSessions(filter, search: "", sort: .recent, limit: 8, offset: 0))
    }
  }
}

extension LedgerDetailSortKey {
  // These expressions repeat UsageEvent's derived values over the stored columns, so the order
  // of the list agrees with the numbers in its rows.
  private static let promptLength = """
    CASE WHEN input IS NULL OR input<0 OR coalesce(cache_read,0)<0 OR coalesce(cache_write,0)<0 THEN NULL
         WHEN source='droid' AND reported_total IS NULL THEN NULL
         WHEN reported_total IS NOT NULL AND output>=0 AND reported_total>=output THEN
           CASE WHEN reported_total-output>=input+coalesce(cache_read,0)+coalesce(cache_write,0)
                 AND (cache_read IS NULL OR cache_write IS NULL
                      OR reported_total-output=input+coalesce(cache_read,0)+coalesce(cache_write,0))
                THEN reported_total-output END
         WHEN cache_read IS NOT NULL AND cache_write IS NOT NULL THEN input+cache_read+cache_write END
    """

  var sql: String {
    switch self {
    case .time: "event_time"
    case .tool:
      "CASE source " + SourceKind.allCases.map { "WHEN '\($0.rawValue)' THEN '\($0.label)'" }.joined(separator: " ") + " END COLLATE NOCASE"
    case .model: "nullif(model,'') COLLATE NOCASE"
    case .tokens: "total"
    case .prompt: Self.promptLength
    case .output: "output"
    case .reasoning: "reasoning"
    case .context: "context_tokens"
    case .window: "context_window"
    case .occupancy: "CASE WHEN context_window>0 THEN 1.0*context_tokens/context_window END"
    case .cacheHit:
      "CASE WHEN cache_read>=0 AND (\(Self.promptLength))>0 AND cache_read<=(\(Self.promptLength)) THEN 1.0*cache_read/(\(Self.promptLength)) END"
    case .cacheRead: "cache_read"
    case .cacheWrite: "cache_write"
    case .firstToken: "coalesce(first_token_ms,turn_first_token_ms)"
    case .duration: "coalesce(duration_ms,turn_duration_ms)"
    case .speed:
      """
      coalesce(CASE WHEN reported_speed>=0 AND reported_speed<9e999 THEN reported_speed END,
               CASE WHEN output>=0 AND duration_ms>0 AND duration_ms<9e999 THEN output*1000.0/duration_ms END,
               CASE WHEN turn_output_tokens>=0 AND turn_duration_ms>0 THEN turn_output_tokens*1000.0/turn_duration_ms END)
      """
    case .cost:
      // Amounts in yuan rank by the month's rate. Without a rate a nominal one keeps them comparable.
      """
      CASE WHEN currency='CNY' THEN amount/coalesce((SELECT json_extract(payload,'$.rate') FROM monthly_fx
        WHERE month<=strftime('%Y-%m',event_time,'unixepoch','localtime') ORDER BY month DESC LIMIT 1),7.0) ELSE amount END
      """
    case .outcome: "outcome"
    }
  }
}

extension UsageLedger {
  public func cursorPendingCount() throws -> Int {
    try read {
      let q = try readDB.prepare("SELECT count(*) FROM cursor_pending")
      _ = try q.next()
      return q.integer(0) ?? 0
    }
  }

  public func cursorPending(limit: Int, offset: Int) throws -> [UsageEvent] {
    try read {
      let q = try readDB.statement(
        "SELECT " + LedgerProjection.eventColumns
          + " FROM events WHERE source='cursor' AND id IN (SELECT id FROM cursor_pending) ORDER BY event_time DESC,id LIMIT ? OFFSET ?",
        [.integer(max(0, min(limit, 500))), .integer(max(0, offset))])
      var rows: [UsageEvent] = []
      while try q.next() { rows.append(try LedgerProjection.raw(q)) }
      return rows
    }
  }

  func codexDetailTotals() throws -> [String: CodexStateAudit.Details] {
    try read {
      let q = try readDB.prepare(
        "SELECT session_id,sum(events),sum(events-known),sum(tokens) FROM hourly WHERE source='codex' GROUP BY session_id"
      )
      var result: [String: CodexStateAudit.Details] = [:]
      while try q.next() {
        if let id = q.text(0) {
          result[id] = CodexStateAudit.Details(
            count: q.integer(1) ?? 0, unknown: q.integer(2) ?? 0, tokens: Decimal(q.integer(3) ?? 0)
          )
        }
      }
      return result
    }
  }
}

extension UsageLedger {
  func visibleEventsForDiagnostics() throws -> [UsageEvent] {
    try read {
      let q = try readDB.prepare(
        "SELECT " + LedgerProjection.eventColumns
          + " FROM event_facts ORDER BY event_time,source,id")
      var results: [UsageEvent] = []
      while try q.next() {
        try Task.checkCancellation()
        results.append(try LedgerProjection.raw(q))
      }
      return results
    }
  }
}

public struct SourceModelUsage: Sendable, Identifiable {
    public let source: SourceKind
    public let model: String
    public let routes: [ModelRateRoute]
    public let totals: LedgerTotals
    public var id: String { source.rawValue + "/" + model }
}

extension UsageLedger {
    public func sourceModels(_ filter: LedgerFilter) throws -> [SourceModelUsage] {
        try read {
            let slices = Slices(filter)
            let q = try readDB.statement("""
                WITH data AS MATERIALIZED (SELECT *,\(dim(.source)) AS tool_key FROM (\(slices.sql))), route_dates AS (
                  SELECT tool_key,model_key,source,rate_provider,max(last_at) AS latest FROM data GROUP BY tool_key,model_key,source,rate_provider
                ), routes AS (
                  SELECT tool_key,model_key,json_group_array(json_object('source',source,'provider',nullif(rate_provider,''),'lastActive',latest)) AS payload
                  FROM route_dates GROUP BY tool_key,model_key)
                SELECT tool_key,model_key,payload,\(sums()) FROM data JOIN routes USING(tool_key,model_key) GROUP BY tool_key,model_key
                """, slices.parameters)
            var result: [SourceModelUsage] = []
            while try q.next() {
                guard let source = q.text(0).flatMap(SourceKind.init(rawValue:)) else { continue }
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .secondsSince1970
                let routes = try decoder.decode([ModelRateRoute].self, from: Data((q.text(2) ?? "[]").utf8)).sorted {
                    ($0.source.rawValue, $0.provider ?? "") < ($1.source.rawValue, $1.provider ?? "")
                }
                result.append(SourceModelUsage(source: source, model: q.text(1) ?? "", routes: routes, totals: amount(q, 3)))
            }
            return result
        }
    }
}

extension TokenDogService {
    public nonisolated func filterChoices(in interval: DateInterval?) async throws -> [LedgerDimension: [LedgerChoice]] {
        try await queryWorker.perform { try $0.filterChoices(in: interval) }
    }
    public nonisolated func sourceModels(_ filter: LedgerFilter) async throws -> [SourceModelUsage] {
        try await queryWorker.perform { try $0.sourceModels(filter) }
    }
}

public struct PublicPriceTargets: Sendable, Equatable {
    /// Recorded models whose valuation lacks a rate.
    public let unpriced: Set<String>
    /// Recorded models valued from a public feed, whose public rate can be refreshed.
    public let publicPriced: Set<String>
    public var all: Set<String> { unpriced.union(publicPriced) }
}

extension UsageLedger {
  func publicPriceTargets() throws -> PublicPriceTargets {
    try read {
      let q = try readDB.prepare("""
        SELECT model_key,max(price_reason IN ('missing_rate','missing_read_rate','missing_write_rate')),
               max(price_tier LIKE 'public\\_%' ESCAPE '\\')
        FROM hourly WHERE model_key<>'' GROUP BY model_key
        """)
      var unpriced = Set<String>(), publicPriced = Set<String>()
      while try q.next() {
        guard let model = q.text(0) else { continue }
        if q.integer(1) == 1 { unpriced.insert(model) }
        if q.integer(2) == 1 { publicPriced.insert(model) }
      }
      return PublicPriceTargets(unpriced: unpriced, publicPriced: publicPriced)
    }
  }
}
