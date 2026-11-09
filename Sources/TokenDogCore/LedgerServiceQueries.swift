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
  public nonisolated func totals(_ filter: LedgerFilter = .init()) async throws -> LedgerTotals {
    try await queryWorker.perform { try $0.totals(filter) }
  }
  public nonisolated func dashboard(_ filter: LedgerFilter = .init(), bucket: LedgerBucket = .day)
    async throws -> LedgerDashboard
  { try await queryWorker.perform { try $0.dashboard(filter, bucket: bucket) } }
  public nonisolated func groups(_ dimension: LedgerDimension, filter: LedgerFilter = .init())
    async throws -> [LedgerGroup]
  { try await queryWorker.perform { try $0.groups(dimension, filter: filter) } }
  public nonisolated func series(
    _ filter: LedgerFilter = .init(), bucket: LedgerBucket = .hour, by: LedgerDimension? = nil
  ) async throws -> [LedgerSeriesPoint] {
    try await queryWorker.perform { try $0.series(filter, bucket: bucket, by: by) }
  }
  public nonisolated func sessions(
    _ filter: LedgerFilter = .init(), search: String = "", sort: LedgerSessionSort = .recent,
    limit: Int = 50, offset: Int = 0
  ) async throws -> [LedgerSession] {
    try await queryWorker.perform {
      try $0.sessions(filter, search: search, sort: sort, limit: limit, offset: offset)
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
  public nonisolated func details(
    source: SourceKind? = nil, sessionID: String? = nil, filter: LedgerFilter = .init(), limit: Int = 100,
    offset: Int = 0
  ) async throws -> [LedgerDetail] {
    try await queryWorker.perform {
      try $0.details(
        source: source, sessionID: sessionID, filter: filter, limit: limit, offset: offset)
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
