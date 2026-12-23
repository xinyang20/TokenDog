import Foundation

public enum SubscriptionPlan: String, Codable, CaseIterable, Sendable {
  case deepSeekAPI, openCodeGo, glmDomestic, glmStart, glmInternational, chatGPT, devin,
    cursorLegacy, xSubscription, factory, claude, googleAI
}

public enum SubscriptionPool: String, Codable, CaseIterable, Sendable {
  case plan, cursorModels, otherModels, grokBot, shared, prepaid, factoryStandard, factoryCore, factoryPremium
  case agyGemini, agyOther, agyArgon
}

public enum SubscriptionUsageStatus: String, Codable, Sendable {
  case observed, partial, unattributable, noObservations
}

/// Amounts observed in the local ledger. A currency without any priced observations is nil.
/// A partial token sum contains only the known records; coverage uses the same denominator.
public struct SubscriptionAmounts: Equatable, Sendable {
  public var records = 0
  public var knownTokenRecords = 0
  public var tokens: Int?
  public var knownRequests = 0
  public var unknownRequestRecords = 0
  public var requests: Int? {
    records > 0 && unknownRequestRecords == 0 ? knownRequests : nil
  }
  public var usd: Double?
  public var cny: Double?
  public var money: [MoneyBucket] = []
  public var factoryCredits: Double?
  public var input: Int?, output: Int?, cacheRead: Int?, cacheWrite: Int?, reasoning: Int?
  public var pricedTokens = 0
  public var pricedRecords = 0
  public var priceCoverage: Double? {
    guard let tokens, tokens > 0 else { return nil }
    return Double(pricedTokens) / Double(tokens)
  }

  public init() {}

  public mutating func add(_ other: Self) {
    func add<T: AdditiveArithmetic>(_ lhs: T?, _ rhs: T?) -> T? {
      lhs == nil && rhs == nil ? nil : (lhs ?? .zero) + (rhs ?? .zero)
    }
    money += other.money
    records += other.records
    knownTokenRecords += other.knownTokenRecords
    tokens = add(tokens, other.tokens)
    knownRequests += other.knownRequests
    unknownRequestRecords += other.unknownRequestRecords
    pricedRecords += other.pricedRecords
    pricedTokens += other.pricedTokens
    usd = add(usd, other.usd)
    cny = add(cny, other.cny)
    factoryCredits = add(factoryCredits, other.factoryCredits)
    input = add(input, other.input)
    output = add(output, other.output)
    cacheRead = add(cacheRead, other.cacheRead)
    cacheWrite = add(cacheWrite, other.cacheWrite)
    reasoning = add(reasoning, other.reasoning)
  }
}

public struct SubscriptionWindowUsage: Sendable {
  public let plan: SubscriptionPlan
  public let pool: SubscriptionPool
  public let interval: DateInterval
  public internal(set) var confirmed: SubscriptionAmounts
  public internal(set) var unattributed: SubscriptionAmounts
  /// Relevant local observations without a timestamp, excluded from both amounts.
  public let untimedRecords: Int
  public var crossingRecords = 0
  public var incompleteHistory = false
  public var models: [String: SubscriptionAmounts] = [:]
  public var tools: [String: SubscriptionAmounts] = [:]
  public let note: String

  public init(
    plan: SubscriptionPlan, pool: SubscriptionPool, interval: DateInterval,
    confirmed: SubscriptionAmounts, unattributed: SubscriptionAmounts, untimedRecords: Int,
    note: String
  ) {
    self.plan = plan
    self.pool = pool
    self.interval = interval
    self.confirmed = confirmed
    self.unattributed = unattributed
    self.untimedRecords = untimedRecords
    self.note = note
  }

  public var primary: SubscriptionAmounts {
    if plan == .googleAI {
      var local = confirmed
      local.add(unattributed)
      return local
    }
    return [.chatGPT, .devin, .cursorLegacy, .xSubscription, .factory, .claude].contains(plan) ? unattributed : confirmed
  }

  public var status: SubscriptionUsageStatus {
    guard confirmed.records > 0 else {
      return unattributed.records > 0 ? .unattributable : .noObservations
    }
    return unattributed.records > 0 || untimedRecords > 0
      || confirmed.knownTokenRecords < confirmed.records
      ? .partial : .observed
  }
}

extension TokenDogService {
  public nonisolated func subscriptionUsage(
    plan: SubscriptionPlan, pool: SubscriptionPool = .plan, interval: DateInterval
  ) async throws -> SubscriptionWindowUsage {
    try await queryWorker.perform { try $0.subscriptionUsage(plan: plan, pool: pool, interval: interval) }
  }

  public nonisolated func subscriptionUsage(
    plan: SubscriptionPlan, pool: SubscriptionPool, intervals: [DateInterval], creditExclusions: [DateInterval] = []
  ) async throws -> [SubscriptionWindowUsage] {
    try await queryWorker.perform { try $0.subscriptionUsage(plan: plan, pool: pool, intervals: intervals, creditExclusions: creditExclusions) }
  }
}

extension UsageLedger {
  public func subscriptionUsage(
    plan: SubscriptionPlan, pool: SubscriptionPool = .plan, interval: DateInterval
  ) throws -> SubscriptionWindowUsage {
    try subscriptionUsage(plan: plan, pool: pool, intervals: [interval])[0]
  }

  public func subscriptionUsage(plan: SubscriptionPlan, pool: SubscriptionPool,
                                intervals: [DateInterval], creditExclusions: [DateInterval] = []) throws -> [SubscriptionWindowUsage] {
    guard !intervals.isEmpty else { return [] }
    let rule = try SubscriptionAttribution(plan: plan, pool: pool)
    // Split before the hourly fast path, preserving the original period for aggregation.
    let excluded = plan == .chatGPT ? creditExclusions.sorted { $0.start < $1.start } : []
    var pieces: [[Double]] = []
    for (index, interval) in intervals.enumerated() {
      var lo = interval.start.timeIntervalSince1970
      let hi = interval.end.timeIntervalSince1970
      func include(until end: Double) {
        guard end > lo else { return }
        pieces.append([Double(index), lo, end, floor(lo / 3600) * 3600, floor(end / 3600) * 3600])
      }
      for gap in excluded where gap.end > interval.start && gap.start < interval.end {
        include(until: gap.start.timeIntervalSince1970)
        lo = max(lo, gap.end.timeIntervalSince1970)
      }
      include(until: hi)
    }
    let payload = try JSONEncoder().encode(pieces)
    let bounds = "WITH bounds AS (SELECT CAST(value->>0 AS INTEGER) AS idx,value->>1 AS lo,value->>2 AS hi,value->>3 AS first_hour,value->>4 AS last_hour FROM json_each(?)) "
    return try read {
      let bindings: [SQLiteValue] = [.text(String(decoding: payload, as: UTF8.self))]
      let first = try readDB.statement("SELECT min(first_at) FROM hourly WHERE (\(rule.eligible))")
      _ = try first.next()
      let firstTime = first.real(0)
      let undated = try readDB.statement("SELECT count(*) FROM event_facts INDEXED BY facts_by_hour WHERE hour=? AND (\(rule.eligible))",
                                        [.integer(LedgerProjection.unknownHour)])
      _ = try undated.next()
      let omitted = undated.integer(0) ?? 0
      var results = intervals.map { interval in
        var usage = SubscriptionWindowUsage(plan: plan, pool: pool, interval: interval, confirmed: .init(),
                                            unattributed: .init(), untimedRecords: omitted, note: rule.note)
        usage.incompleteHistory = firstTime.map { interval.start.timeIntervalSince1970 < $0 } ?? true
        return usage
      }
      // Whole UTC hours are materialized in the ledger. The two partial edges and
      // Factory's bounded observations must still be tested against exact dates.
      let metrics = LedgerProjection.metrics
      let dimensions = "idx,(\(rule.confirmed)) AS attributed,source,model_key,channel,price_tier,"
      var inputs = [String]()
      if plan != .factory {
        inputs.append("SELECT " + dimensions + metrics.map(\.0).joined(separator: ",") +
            ",first_at FROM bounds CROSS JOIN hourly INDEXED BY hourly_time WHERE hour>=lo AND hour+3600<=hi AND hour<hi AND (\(rule.eligible))")
      }
      let factValues = metrics.map { "coalesce(" + $0.1 + ",0) AS " + $0.0 }.joined(separator: ",")
      let exact = plan == .factory ? "observation_start>=lo" : "(hour<lo OR hour+3600>hi)"
      if plan == .factory {
        inputs.append("SELECT " + dimensions + factValues + ",event_time AS first_at FROM bounds CROSS JOIN event_facts INDEXED BY droid_facts_time WHERE source='droid' AND event_time>=lo AND event_time<hi AND " + exact + " AND (\(rule.eligible))")
      } else {
        inputs.append("SELECT " + dimensions + factValues + ",event_time AS first_at FROM bounds CROSS JOIN event_facts INDEXED BY facts_by_hour WHERE hour IN (first_hour,last_hour) AND event_time>=lo AND event_time<hi AND " + exact + " AND (\(rule.eligible))")
      }
      let rows = try readDB.statement(bounds + """
        SELECT idx,attributed,source,model_key,sum(events),sum(known),CASE WHEN sum(known)>0 THEN sum(tokens) END,
          sum(requests),CASE WHEN sum(usd_events)>0 THEN sum(usd) END,CASE WHEN sum(cny_events)>0 THEN sum(cny) END,
          sum(priced_tokens),sum(priced_events),CASE WHEN sum(fsc_count)>0 THEN sum(fsc_sum) END,
          CASE WHEN sum(input_known)>0 THEN sum(input_tokens) END,CASE WHEN sum(output_known)>0 THEN sum(output_tokens) END,
          CASE WHEN sum(reads_known)>0 THEN sum(reads) END,CASE WHEN sum(writes_known)>0 THEN sum(writes) END,
          CASE WHEN sum(reasoning_known)>0 THEN sum(reasoning_tokens) END,
          monthly_amounts(strftime('%Y-%m',first_at,'unixepoch','localtime'),source,channel,price_tier,usd,cny,usd_events,cny_events,priced_tokens)
        FROM (\(inputs.joined(separator: " UNION ALL "))) GROUP BY idx,attributed,source,model_key
        """, bindings)
      while try rows.next() {
        guard let i = rows.integer(0), let tool = rows.text(2), let model = rows.text(3) else { continue }
        var amounts = SubscriptionAmounts()
        amounts.records = rows.integer(4) ?? 0
        amounts.knownTokenRecords = rows.integer(5) ?? 0
        amounts.tokens = rows.integer(6)
        amounts.knownRequests = rows.integer(7) ?? 0
        amounts.unknownRequestRecords = amounts.records - amounts.knownRequests
        amounts.usd = rows.real(8)
        amounts.cny = rows.real(9)
        amounts.pricedTokens = rows.integer(10) ?? 0
        amounts.pricedRecords = rows.integer(11) ?? 0
        amounts.factoryCredits = rows.real(12)
        amounts.input = rows.integer(13)
        amounts.output = rows.integer(14)
        amounts.cacheRead = rows.integer(15)
        amounts.cacheWrite = rows.integer(16)
        amounts.reasoning = rows.integer(17)
        if let json = rows.text(18) { amounts.money = try JSONDecoder().decode([MoneyBucket].self, from: Data(json.utf8)) }
        if rows.integer(1) == 1 { results[i].confirmed.add(amounts) } else { results[i].unattributed.add(amounts) }
        results[i].models[model, default: .init()].add(amounts)
        results[i].tools[SourceKind(rawValue: tool)?.tool.rawValue ?? tool, default: .init()].add(amounts)
      }
      if plan == .factory {
        let crossing = try readDB.statement(bounds + """
          SELECT idx,count(*) FROM bounds CROSS JOIN event_facts
          WHERE (\(rule.eligible)) AND event_time>=lo AND observation_start<hi AND (observation_start<lo OR event_time>=hi)
          GROUP BY idx
          """, bindings)
        while try crossing.next() {
          if let i = crossing.integer(0) { results[i].crossingRecords = crossing.integer(1) ?? 0 }
        }
      }
      return results
    }
  }
}

/// Query fragments are closed over enums and static literals. Missing evidence stays in a separate group.
/// Candidates for different pools may overlap and must never be added together.
struct SubscriptionAttribution {
  let confirmed: String
  let eligible: String
  let note: String

  init(plan: SubscriptionPlan, pool: SubscriptionPool) throws {
    if plan == .cursorLegacy || plan == .xSubscription {
      confirmed = "0"
      let candidate: String
      switch (plan, pool) {
      case (_, .plan), (.xSubscription, .prepaid): candidate = "1"
      case (.cursorLegacy, .grokBot): candidate = "bot=1"
      case (.cursorLegacy, .cursorModels): candidate = "bot=0 AND NOT (\(Self.thirdParty))"
      case (.cursorLegacy, .otherModels): candidate = "bot=0 AND NOT (\(Self.firstParty))"
      case (.xSubscription, .shared): candidate = "(bot=1 OR NOT (\(Self.thirdParty)))"
      default: throw ImportError.incompatibleFormat
      }
      eligible = "source='cursor' AND (\(candidate))"
      switch pool {
      case .plan:
        note = String(localized: "Cursor 本地记录可显示同期活动，未标明套餐代际及扣款去向。", bundle: .module)
      case .grokBot:
        note = String(localized: "仅列有 Grok Bot 活动证据的会话。记录未区分周额度与额外消费。", bundle: .module)
      case .cursorModels, .otherModels:
        note = String(localized: "同期候选活动按已知模型类别筛选。Auto、未知路由可出现在两个池，无法确定是否消耗月额度或按量付费。", bundle: .module)
      case .shared:
        note = String(localized: "仅列本地可见的 Grok Bot 和可能使用第一方模型的活动。账本未区分共享周额度与超额预付。", bundle: .module)
      case .factoryStandard, .factoryCore, .factoryPremium, .agyGemini, .agyOther, .agyArgon: throw ImportError.incompatibleFormat
      case .prepaid:
        note = String(localized: "第三方模型和超额的第一方活动都可能使用预付余额。账本未记录每次扣款或余额变化。", bundle: .module)
      }
      return
    }

    if plan == .factory {
      guard [.factoryStandard, .factoryCore, .factoryPremium, .plan].contains(pool) else { throw ImportError.incompatibleFormat }
      confirmed = "0"
      eligible = "source='droid' AND model_key != '' AND model_key NOT GLOB 'custom:*'"
      note = String(localized: "仅统计完整落入窗口、模型已知且非 custom: 的本地观测。自接 API 和无法区分模型的记录仅计入本地账本。具体扣款池以 Factory 为准。", bundle: .module)
      return
    }
    if plan == .googleAI {
      // Web windows have no local request log. Only agy windows select a local model group.
      let model = "CASE WHEN model_key GLOB 'google/gemini-*' OR model_key GLOB 'models/gemini-*' THEN substr(model_key, instr(model_key,'/') + 1) ELSE model_key END"
      let argon = "(\(model) = 'gemini-4-argon' OR \(model) GLOB 'gemini-4-argon-*')"
      confirmed = "channel='google_ai_pro'"
      switch pool {
      case .agyGemini: eligible = "source='antigravity' AND \(model) GLOB 'gemini-*' AND NOT \(argon)"
      case .agyArgon: eligible = "source='antigravity' AND \(argon)"
      case .agyOther: eligible = "source='antigravity' AND (model_key GLOB 'claude-*' OR model_key GLOB 'anthropic/claude-*' OR model_key GLOB 'gpt-*')"
      case .plan: eligible = "0"
      default: throw ImportError.incompatibleFormat
      }
      note = pool == .plan ? String(localized: "账户额度", bundle: .module)
        : String(localized: "Antigravity 同期本地用量按模型组统计，实际扣款以账户记录为准。", bundle: .module)
      return
    }
    guard pool == .plan else { throw ImportError.incompatibleFormat }
    let channel: String
    let tools: String
    switch plan {
    case .chatGPT:
      confirmed = "0"
      eligible = "source='codex' AND (channel='openai_unconfirmed' OR channel='unknown')"
      note = String(localized: "已排除推定使用 Credits 的记录和时段。其余同期候选用量仍可能包含 OpenAI API 请求。", bundle: .module)
      return
    case .claude:
      confirmed = "0"
      eligible = "source='claude' AND channel='claude_unconfirmed'"
      note = String(localized: "Claude Code 本地记录未区分 Claude 订阅与 API key 结算，仅显示同期候选用量。经第三方推理服务的记录不计入。", bundle: .module)
      return
    case .devin:
      confirmed = "0"
      eligible = "source IN ('devinCLI','devinDesktop')"
      note = String(localized: "Devin 本地活动未标明组织、订阅内额度或额外消费。同一会话仅计一次。", bundle: .module)
      return
    case .deepSeekAPI:
      (channel, tools) = ("deepseek_api", "'dsh','openCode'")
    case .openCodeGo:
      (channel, tools) = ("opencode_go", "'openCode','dsh','zcode'")
    case .glmDomestic:
      (channel, tools) = ("glm_cn_coding", "'zcode','openCode'")
    case .glmStart:
      (channel, tools) = ("glm_cn_start", "'zcode'")
    case .glmInternational:
      (channel, tools) = ("glm_global_coding", "'openCode'")
    case .cursorLegacy, .xSubscription, .factory, .googleAI:
      throw ImportError.incompatibleFormat
    }
    confirmed = "channel='\(channel)'"
    eligible = "source IN (\(tools)) AND (\(confirmed) OR channel='unknown')"
    note = String(localized: "本机记录明确使用 \(LedgerVocabulary.channelLabel(channel))，未核对具体账户。未报告渠道的同期记录另列。金额是 API 等价估算。", bundle: .module)
  }

  // Exact first-party model families from the legacy pool table. Unknown routes, including Auto,
  // remain possible for either pool. A model never proves a charge against a particular pool.
  private static let firstParty = [
    "grok-4.7", "grok-4.6", "grok-4.5", "composer-2.5",
  ].map { "(model_key='\($0)' OR model_key GLOB '\($0)-*')" }.joined(separator: " OR ")
  private static let thirdParty = [
    "gpt-*", "claude-*", "anthropic/claude-*", "gemini-*", "google/gemini-*",
    "deepseek-*", "glm-*", "o[134]", "o[134]-*",
  ].map { "model_key GLOB '\($0)'" }.joined(separator: " OR ")

  // Count measured requests/attempts only. Assistant messages, cumulative deltas and session
  // summaries without request-level evidence cannot supply a request count.
  static let requestMeter = """
    CASE
    WHEN source='zcode' THEN 1
    WHEN source='claude' AND event_facts.id NOT GLOB 'stats:*' THEN 1
    WHEN source='dsh' AND instr(event_facts.id,session_id || '|step|')=1 THEN 1
    WHEN source='codex' AND instr(event_facts.id,session_id || '|response|')=1 THEN 1
    WHEN source='devinCLI' AND instr(event_facts.id,printf('%d:%s:request:',length(CAST(session_id AS BLOB)),session_id))=1 THEN 1
    WHEN source='cursor' AND (event_facts.id GLOB 'cache:*:cmVxdWVzdD*:*' OR event_facts.id GLOB 'csv:*:cmVxdWVzdD*:*') THEN 1
    ELSE 0 END
    """
}
