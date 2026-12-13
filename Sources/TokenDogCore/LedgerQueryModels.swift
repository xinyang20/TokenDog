import Foundation

public struct LedgerFilter: Equatable, Sendable {
  public var interval: DateInterval?
  public var source: SourceKind?
  public var hidesCodexAutoReview = false
  public var includesToolSources: Bool
  public var project: String?
  public var model: String?
  public var modelFamily: String?
  public var provider: String?
  public var grokBotOnly: Bool
  public init(
    interval: DateInterval? = nil, source: SourceKind? = nil, project: String? = nil,
    model: String? = nil, modelFamily: String? = nil, provider: String? = nil, grokBotOnly: Bool = false, includesToolSources: Bool = false
  ) {
    self.interval = interval
    self.source = source
    self.includesToolSources = includesToolSources
    self.project = project
    self.model = model
    self.modelFamily = modelFamily
    self.provider = provider
    self.grokBotOnly = grokBotOnly
  }
}

public enum LedgerBucket: Sendable {
  case hour, day, month

  public func period(containing date: Date, calendar: Calendar) -> DateInterval? {
    let component: Calendar.Component = switch self {
    case .hour: .hour
    case .day: .day
    case .month: .month
    }
    guard let period = calendar.dateInterval(of: component, for: date) else { return nil }
    // A half-hour clock change can split a civil hour. The axis and ledger use the same boundaries.
    guard self == .hour,
      let transition = calendar.timeZone.nextDaylightSavingTimeTransition(after: period.start),
      transition < period.end, transition > period.start
    else { return period }
    return date < transition
      ? DateInterval(start: period.start, end: transition)
      : DateInterval(start: transition, end: period.end)
  }
}
public enum LedgerDimension: String, CaseIterable, Sendable {
  case source, project, model, provider
}

public struct LedgerTotals: Equatable, Sendable {
  public var events = 0, known = 0, tokens = 0
  public var input = 0, output = 0, cacheRead = 0, cacheWrite = 0, reasoning = 0
  public var usd: Double = 0, cny: Double = 0
  public var usdEvents = 0, cnyEvents = 0, pricedTokens = 0, pricedEvents = 0, carriedTokens = 0
  public var outputTimed: Double = 0, outputMS: Double = 0, totalTimed: Double = 0,
    totalMS: Double = 0
  public var speedSamples = 0
  public var money: [MoneyBucket] = []
  public var factoryCredits: Double?
  public var speed: Double? { outputMS > 0 ? outputTimed * 1_000 / outputMS : nil }
  public var tpm: Double? { totalMS > 0 ? totalTimed * 60_000 / totalMS : nil }
  public init() {}
}

public struct LedgerSeriesPoint: Sendable {
  public let date: Date
  public let key: String
  public let totals: LedgerTotals
}

public struct LedgerPeriodUsage: Sendable {
  public let sources: [LedgerGroup]
  public let series: [LedgerSeriesPoint]
}

public struct ModelRateRoute: Decodable, Sendable {
  public let source: SourceKind
  public let provider: String?
  public let lastActive: Date?
}
public struct LedgerGroup: Equatable, Sendable {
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
public struct RequestStatistics: Sendable {
  public let records: Int
  public let contextSamples: Int
  public let averageContext: Double?
  public let windowSamples: Int
  public let peakWindowRatio: Double?
  public let cacheRead: Int
  /// Uncached input plus both cache lanes, the denominator of the cache hit rate.
  public let promptTokens: Int
  public var cacheHitRatio: Double? { promptTokens > 0 ? Double(cacheRead) / Double(promptTokens) : nil }
}

/// A value shown for a request that can order the request list. Requests without the value sort last.
public enum LedgerDetailSortKey: String, CaseIterable, Sendable {
  case time, tool, model, tokens, prompt, output, reasoning, context, window, occupancy, cacheHit, cacheRead, cacheWrite,
    firstToken, duration, speed, cost, outcome
}

public struct LedgerDetailSort: Equatable, Sendable {
  public var key: LedgerDetailSortKey
  public var ascending: Bool
  public init(_ key: LedgerDetailSortKey = .time, ascending: Bool = false) {
    self.key = key
    self.ascending = ascending
  }
  public static let recent = Self()
}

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
public struct LedgerOutcomeCounts: Equatable, Sendable {
  public var completed = 0, failed = 0, cancelled = 0
  public var reported: Int { completed + failed + cancelled }
  public init(completed: Int = 0, failed: Int = 0, cancelled: Int = 0) {
    (self.completed, self.failed, self.cancelled) = (completed, failed, cancelled)
  }
}
public struct LedgerSourceStat: Sendable {
  public let source: SourceKind
  public let events: Int
  public let first: Date?
  public let last: Date?
}

public enum LedgerSessionSort: Sendable { case recent, tokens, cost, costCNY, title }
