import Foundation

public enum SubscriptionPlan: String, Codable, CaseIterable, Sendable {
  case deepSeekAPI, openCodeGo, glmDomestic, glmStart, glmInternational, chatGPT, devin,
    cursorLegacy, xSubscription, factory
}

public enum SubscriptionPool: String, Codable, CaseIterable, Sendable {
  case plan, cursorModels, otherModels, grokBot, shared, prepaid, factoryStandard, factoryCore, factoryPremium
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
  public var factoryCredits: Double?
  public var pricedTokens = 0
  public var pricedRecords = 0
  public var priceCoverage: Double? {
    guard let tokens, tokens > 0 else { return nil }
    return Double(pricedTokens) / Double(tokens)
  }

  public init() {}
}

public struct SubscriptionWindowUsage: Sendable {
  public let plan: SubscriptionPlan
  public let pool: SubscriptionPool
  public let interval: DateInterval
  public let confirmed: SubscriptionAmounts
  public let unattributed: SubscriptionAmounts
  /// Relevant local observations without a timestamp, excluded from both amounts.
  public let untimedRecords: Int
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
    try await queryWorker.perform {
      try $0.subscriptionUsage(plan: plan, pool: pool, interval: interval)
    }
  }
}

extension UsageLedger {
  public func subscriptionUsage(
    plan: SubscriptionPlan, pool: SubscriptionPool = .plan, interval: DateInterval
  ) throws -> SubscriptionWindowUsage {
    let rule = try SubscriptionAttribution(plan: plan, pool: pool)
    let start = interval.start.timeIntervalSince1970
    let end = interval.end.timeIntervalSince1970
    guard let lo = Int(exactly: floor(start / 3600) * 3600),
      let hi = Int(exactly: floor(end / 3600) * 3600)
    else { throw ImportError.incompatibleFormat }

    return try read {
      let rows = try readDB.statement(
        """
        SELECT (\(rule.confirmed)) AS attributed,count(*),count(total),sum(total),
               sum(\(SubscriptionAttribution.requestMeter)),
               sum(CASE WHEN currency='USD' THEN amount END),
               sum(CASE WHEN currency='CNY' THEN amount END),
               sum(CASE WHEN amount IS NOT NULL THEN total END),count(amount),sum(factory_credits)
        FROM event_facts INDEXED BY facts_by_hour
        WHERE hour BETWEEN ? AND ? AND event_time>=? AND event_time<? AND (source<>\'droid\' OR observation_start>=?3) AND (\(rule.eligible))
        GROUP BY attributed
        """, [.integer(lo), .integer(hi), .real(start), .real(end)])
      var confirmed = SubscriptionAmounts()
      var unattributed = SubscriptionAmounts()
      while try rows.next() {
        var amounts = SubscriptionAmounts()
        amounts.records = rows.integer(1) ?? 0
        amounts.knownTokenRecords = rows.integer(2) ?? 0
        amounts.tokens = rows.integer(3)
        amounts.knownRequests = rows.integer(4) ?? 0
        amounts.unknownRequestRecords = amounts.records - amounts.knownRequests
        amounts.usd = rows.real(5)
        amounts.cny = rows.real(6)
        amounts.pricedTokens = rows.integer(7) ?? 0
        amounts.pricedRecords = rows.integer(8) ?? 0
        amounts.factoryCredits = rows.real(9)
        if rows.integer(0) == 1 { confirmed = amounts } else { unattributed = amounts }
      }

      let undated = try readDB.statement(
        "SELECT count(*) FROM event_facts INDEXED BY facts_by_hour WHERE hour=? AND (\(rule.eligible))",
        [.integer(LedgerProjection.unknownHour)])
      _ = try undated.next()
      var omitted = undated.integer(0) ?? 0
      if plan == .factory {
        let crossing = try readDB.statement("""
          SELECT count(*) FROM event_facts WHERE (\(rule.eligible)) AND event_time>=?1 AND observation_start<?2
            AND (observation_start<?1 OR event_time>=?2)
          """, [.real(start), .real(end)])
        if try crossing.next() { omitted += crossing.integer(0) ?? 0 }
      }
      return SubscriptionWindowUsage(
        plan: plan, pool: pool, interval: interval,
        confirmed: confirmed, unattributed: unattributed, untimedRecords: omitted,
        note: rule.note)
    }
  }
}

/// Query fragments are closed over enums and static literals. Missing evidence stays in a separate group.
/// Candidates for different pools may overlap and must never be added together.
private struct SubscriptionAttribution {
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
        note = "Cursor 本地记录可显示同期活动，未标明套餐代际及扣款去向。"
      case .grokBot:
        note = "仅列有 Grok Bot 活动证据的会话。记录未区分周额度与额外消费。"
      case .cursorModels, .otherModels:
        note = "同期候选活动按已知模型类别筛选。Auto、未知路由可出现在两个池，无法确定是否消耗月额度或按量付费。"
      case .shared:
        note = "仅列本地可见的 Grok Bot 和可能使用第一方模型的活动。账本未区分共享周额度与超额预付。"
      case .factoryStandard, .factoryCore, .factoryPremium: throw ImportError.incompatibleFormat
      case .prepaid:
        note = "第三方模型和超额的第一方活动都可能使用预付余额。账本未记录每次扣款或余额变化。"
      }
      return
    }

    if plan == .factory {
      guard [.factoryStandard, .factoryCore, .factoryPremium, .plan].contains(pool) else { throw ImportError.incompatibleFormat }
      confirmed = "0"
      eligible = "source='droid' AND model_key NOT GLOB 'custom:*'"
      note = "custom: 模型使用自接 API。其余本地观测仅在完整落入窗口时列为候选，具体扣款池待确认。"
      return
    }
    guard pool == .plan else { throw ImportError.incompatibleFormat }
    let channel: String
    let tools: String
    switch plan {
    case .chatGPT:
      confirmed = "0"
      eligible = "source='codex' AND (channel='OpenAI（付费渠道待确认）' OR channel='渠道未知')"
      note = "Codex 本地记录未区分 ChatGPT 订阅与 OpenAI API 结算，仅显示同期候选用量。"
      return
    case .devin:
      confirmed = "0"
      eligible = "source IN ('devinCLI','devinDesktop')"
      note = "Devin 本地活动未标明组织、订阅内额度或额外消费。同期用量以 CLI 优先，同一会话仅计一次。"
      return
    case .deepSeekAPI:
      (channel, tools) = ("DeepSeek API", "'dsh','openCode'")
    case .openCodeGo:
      (channel, tools) = ("OpenCode Go", "'openCode','dsh'")
    case .glmDomestic:
      (channel, tools) = ("GLM 国内 Coding Plan", "'zcode','openCode'")
    case .glmStart:
      (channel, tools) = ("GLM 国内 Start Plan", "'zcode'")
    case .glmInternational:
      (channel, tools) = ("GLM 国际 Coding Plan", "'openCode'")
    case .cursorLegacy, .xSubscription, .factory:
      throw ImportError.incompatibleFormat
    }
    confirmed = "channel='\(channel)'"
    eligible = "source IN (\(tools)) AND (\(confirmed) OR channel='渠道未知')"
    note = "本机记录明确使用 \(channel)，未核对具体账户。未报告渠道的同期记录另列。金额是 API 等价估算。"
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
    WHEN source='dsh' AND instr(id,session_id || '|step|')=1 THEN 1
    WHEN source='codex' AND instr(id,session_id || '|response|')=1 THEN 1
    WHEN source='devinCLI' AND instr(id,printf('%d:%s:request:',length(CAST(session_id AS BLOB)),session_id))=1 THEN 1
    WHEN source='cursor' AND (id GLOB 'cache:*:cmVxdWVzdD*:*' OR id GLOB 'csv:*:cmVxdWVzdD*:*') THEN 1
    ELSE 0 END
    """
}
