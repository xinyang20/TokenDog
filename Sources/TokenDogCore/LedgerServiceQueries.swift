import Foundation

actor LedgerQueryWorker {
  let ledger: UsageLedger
  init(_ ledger: UsageLedger) { self.ledger = ledger }
  func perform<T: Sendable>(_ body: @Sendable (UsageLedger) throws -> T) throws -> T {
    try Task.checkCancellation()
    return try body(ledger)
  }
}

extension TokenDogService {
  public func setAntigravityProPeriods(_ periods: [DateInterval]) throws {
    try ledger.setAntigravityProPeriods(periods)
  }

  /// Read the reconciled Cursor records, including corrections to already imported exports.
  public nonisolated func recentCursorOutput(at now: Date = .now) async throws -> [String: [HarnessActivity.OutputReading]] {
    try await queryWorker.perform { ledger in
      try ledger.read {
        let bounds: [SQLiteValue] = [.real(now.addingTimeInterval(-45).timeIntervalSince1970), .real(now.timeIntervalSince1970)]
        let pending = try ledger.readDB.statement("""
          SELECT DISTINCT session_id FROM events AS e INDEXED BY events_by_time
          WHERE e.event_time > ? AND e.event_time <= ? AND e.source='cursor'
            AND EXISTS (SELECT 1 FROM cursor_pending AS p WHERE p.id=e.id)
          """, bounds)
        var uncertain = Set<String>()
        while try pending.next() {
          if let id = pending.text(0) { uncertain.insert(id) }
        }
        let facts = try ledger.readDB.statement("""
          SELECT session_id,id,event_time,output FROM event_facts INDEXED BY facts_by_time
          WHERE event_time > ? AND event_time <= ? AND source='cursor'
          """, bounds)
        var result: [String: [HarnessActivity.OutputReading]] = [:]
        while try facts.next() {
          guard let session = facts.text(0), !session.hasPrefix("未关联会话/"), !uncertain.contains(session),
                let id = facts.text(1), let time = facts.real(2) else { continue }
          result[session, default: []].append(.init(id: id, date: Date(timeIntervalSince1970: time), tokens: facts.integer(3)))
        }
        return result
      }
    }
  }

  public nonisolated func totals(_ filter: LedgerFilter = .init()) async throws -> LedgerTotals {
    try await queryWorker.perform { try $0.totals(filter) }
  }
  public nonisolated func periodUsage(_ filter: LedgerFilter, bucket: LedgerBucket, timeZone: TimeZone) async throws -> LedgerPeriodUsage {
    try await queryWorker.perform { try $0.periodUsage(filter, bucket: bucket, timeZone: timeZone) }
  }
  public nonisolated func dashboard(_ filter: LedgerFilter = .init(), bucket: LedgerBucket = .day)
    async throws -> LedgerDashboard
  { try await queryWorker.perform { try $0.dashboard(filter, bucket: bucket) } }
  public nonisolated func groups(_ dimension: LedgerDimension, filter: LedgerFilter = .init())
    async throws -> [LedgerGroup]
  { try await queryWorker.perform { try $0.groups(dimension, filter: filter) } }
  public nonisolated func outcomes(_ filter: LedgerFilter = .init()) async throws -> LedgerOutcomeCounts {
    try await queryWorker.perform { try $0.outcomes(filter) }
  }
  public nonisolated func publicPriceTargets() async throws -> PublicPriceTargets {
    try await queryWorker.perform { try $0.publicPriceTargets() }
  }
  public nonisolated func series(
    _ filter: LedgerFilter = .init(), bucket: LedgerBucket = .hour, by: LedgerDimension? = nil
  ) async throws -> [LedgerSeriesPoint] {
    try await queryWorker.perform { try $0.series(filter, bucket: bucket, by: by) }
  }
  public nonisolated func sessionProjectOrder(_ filter: LedgerFilter, search: String, sort: LedgerSessionSort) async throws -> [String] {
    try await queryWorker.perform { try $0.sessionProjectOrder(filter, search: search, sort: sort) }
  }
  public nonisolated func sessions(
    _ filter: LedgerFilter = .init(), search: String = "", sort: LedgerSessionSort = .recent,
    limit: Int = 50, offset: Int = 0, groupByDay: Bool = false
  ) async throws -> [LedgerSession] {
    try await queryWorker.perform {
      try $0.sessions(filter, search: search, sort: sort, limit: limit, offset: offset, groupByDay: groupByDay)
    }
  }
  public nonisolated func sessionFamilies(_ filter: LedgerFilter, search: String, sort: LedgerSessionSort,
                                           limit: Int, offset: Int, groupByDay: Bool = false) async throws -> SessionFamilyPage {
    try await queryWorker.perform {
      try $0.sessionFamilies(filter, search: search, sort: sort, limit: limit, offset: offset, groupByDay: groupByDay)
    }
  }
  public nonisolated func session(source: SourceKind, id: String, filter: LedgerFilter = .init())
    async throws -> LedgerSession?
  { try await queryWorker.perform { try $0.session(source: source, id: id, filter: filter) } }
  public nonisolated func sessionProjects(source: SourceKind, id: String, filter: LedgerFilter = .init())
    async throws -> [LedgerGroup]
  { try await queryWorker.perform { try $0.sessionProjects(source: source, id: id, filter: filter) } }
  public nonisolated func requestStatistics(_ filter: LedgerFilter) async throws -> RequestStatistics {
    try await queryWorker.perform { try $0.requestStatistics(filter) }
  }
  public nonisolated func detailCount(source: SourceKind? = nil, sessionID: String? = nil, filter: LedgerFilter = .init()) async throws -> Int {
    try await queryWorker.perform { try $0.detailCount(source: source, sessionID: sessionID, filter: filter) }
  }
  public nonisolated func details(
    source: SourceKind? = nil, sessionID: String? = nil, filter: LedgerFilter = .init(), sort: LedgerDetailSort = .recent,
    limit: Int = 100, offset: Int = 0
  ) async throws -> [LedgerDetail] {
    try await queryWorker.perform {
      try $0.details(
        source: source, sessionID: sessionID, filter: filter, sort: sort, limit: limit, offset: offset)
    }
  }
  public nonisolated func sourceStats() async throws -> [LedgerSourceStat] {
    try await queryWorker.perform { try $0.sourceStats() }
  }

  public nonisolated func modelRateRoutes(_ filter: LedgerFilter) async throws -> [String: [ModelRateRoute]] {
    try await queryWorker.perform { try $0.modelRateRoutes(filter) }
  }
  public nonisolated func latestTimed() async throws -> (Date, Double, SourceKind)? {
    try await queryWorker.perform { try $0.latestTimed() }
  }
  public func setProjectAliases(_ aliases: [String: String]) throws {
    try ledger.setProjectAliases(aliases)
  }
  public func syncSessions(_ rows: [SessionMetadata], source: SourceKind) throws {
    try ledger.syncSessions(rows, source: source)
  }
  public func configureCursor(
    userDirectory: URL? = nil, preferredCSV: URL? = nil, coverage: DateInterval? = nil
  ) throws {
    try ledger.configureCursor(
      userDirectory: userDirectory, preferredCSV: preferredCSV, coverage: coverage)
  }
  public func repriceChanged(progress: @Sendable (Int, Int) -> Void = { _, _ in }) throws { try ledger.repriceChanged(progress: progress) }
  public func reprice() throws { try ledger.reprice() }
}

extension TokenDogService {
  public nonisolated func cursorPending(limit: Int, offset: Int) async throws -> [UsageEvent] {
    try await queryWorker.perform { try $0.cursorPending(limit: limit, offset: offset) }
  }
  public nonisolated func auditCodexState(_ database: URL) async throws -> [CodexThreadAudit] {
    let totals = try await queryWorker.perform { try $0.codexDetailTotals() }
    return try await Task.detached(priority: .utility) {
      try CodexStateAudit.compare(stateDatabase: database, totals: totals)
    }.value
  }
}
