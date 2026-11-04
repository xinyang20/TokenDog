import Foundation

public struct LedgerFilter: Equatable, Sendable {
  public var interval: DateInterval?
  public var source: SourceKind?
  public var project: String?
  public var model: String?
  public var provider: String?
  public var grokBotOnly: Bool
  public init(
    interval: DateInterval? = nil, source: SourceKind? = nil, project: String? = nil,
    model: String? = nil, provider: String? = nil, grokBotOnly: Bool = false
  ) {
    self.interval = interval
    self.source = source
    self.project = project
    self.model = model
    self.provider = provider
    self.grokBotOnly = grokBotOnly
  }
}

public enum LedgerBucket: Sendable { case hour, day, month }
public enum LedgerDimension: String, CaseIterable, Sendable {
  case source, project, model, provider
}

public struct LedgerTotals: Sendable {
  public var events = 0, known = 0, tokens = 0
  public var input = 0, output = 0, cacheRead = 0, cacheWrite = 0, reasoning = 0
  public var usd: Double = 0, cny: Double = 0
  public var usdEvents = 0, cnyEvents = 0, pricedTokens = 0, pricedEvents = 0, carriedTokens = 0
  public var outputTimed: Double = 0, outputMS: Double = 0, totalTimed: Double = 0,
    totalMS: Double = 0
  public var speedSamples = 0
  public var speed: Double? { outputMS > 0 ? outputTimed * 1_000 / outputMS : nil }
  public var tpm: Double? { totalMS > 0 ? totalTimed * 60_000 / totalMS : nil }
  public init() {}
}

public struct LedgerSeriesPoint: Sendable {
  public let date: Date
  public let key: String
  public let totals: LedgerTotals
}
public struct LedgerGroup: Sendable {
  public let displayName: String
  public let key: String
  public let totals: LedgerTotals
  public let sessionCount: Int
  public let lastActive: Date?
  public let mainModel: String?
  public let sources: [SourceKind]
  public let unpricedReasons: [String: Int]
}
public struct LedgerSession: Sendable {
  public let metadata: SessionMetadata
  public let totals: LedgerTotals
}
public enum LedgerPriceStatus: String, Sendable { case priced, carried, unpriced }
public struct LedgerDetail: Sendable {
  public let event: UsageEvent
  public let estimate: MoneyEstimate?
  public let priceStatus: LedgerPriceStatus
  public let unpricedReason: String?
  public let priceVersion: String
}
public struct LedgerDashboard: Sendable {
  public let totals: LedgerTotals
  public let sessionCount: Int
  public let projectCount: Int
  public let medianSpeed: Double?
  public let medianFirstTokenMS: Double?
  public let series: [LedgerSeriesPoint]
  public let projects: [LedgerGroup]
  public let models: [LedgerGroup]
  public let sources: [LedgerGroup]
  public let recentSessions: [LedgerSession]
}
public struct LedgerSourceStat: Sendable {
  public let source: SourceKind
  public let events: Int
  public let first: Date?
  public let last: Date?
}

public enum LedgerSessionSort: Sendable { case recent, tokens, cost, title }
