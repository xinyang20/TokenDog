import Foundation

enum CursorQuotaDecoder {
  static func decode(
    _ bodies: [CursorQuotaEndpoint: Data], at now: Date, issues: inout [CursorQuotaIssue]
  ) throws -> QuotaSnapshot {
    var rows = [CursorQuotaEndpoint: LogFields]()
    for (endpoint, data) in bodies {
      guard let object = try? JSONSerialization.jsonObject(with: data) as? LogFields,
        object["code"] == nil, object["error"] == nil
      else {
        issues.append(.incompatible)
        continue
      }
      rows[endpoint] = object
    }
    let usage = rows[.usage]
    let planResponse = rows[.plan]
    let sand = rows[.sand]
    let info = planResponse?.field("planInfo")
    let cadence = info?.string("includedUsagePeriod")?.uppercased()
    let weekly = cadence == "INCLUDED_USAGE_PERIOD_WEEKLY"
    let monthly = cadence == "INCLUDED_USAGE_PERIOD_MONTHLY"
    let merged = boolean(planResponse?["isMerged"])
    let unifiedSand = boolean(sand?["isUnified"])
    let membership = usage?.string("membershipType")?.lowercased()
    let activeIDE = boolean(usage?["enabled"]) != false
    let sandPooled = boolean(sand?["usesPooledEnterpriseAllowance"]) == true
    let noSand = boolean(sand?["includedLimitZero"]) == true
      || boolean(sand?["hasNonZeroIncludedLimit"]) == false
    let trialEnd = QuotaDecoder.reset(sand?["sandTrialExpiresAt"])
    let paidSand = boolean(sand?["hasNonZeroIncludedLimit"]) == true && !noSand
    let trial = !paidSand && (trialEnd.map { now < $0 } ?? false)
    let sandExcluded = sandPooled || (!trial && noSand)
    // An explicit withdrawal supersedes the old collection even if another endpoint
    // has failed. Unobserved pools stay unknown until a subsequent successful read.
    func emptyAfterWithdrawal(plan: String?) throws -> QuotaSnapshot {
      guard !activeIDE || sandExcluded else { throw issues.first ?? CursorQuotaIssue.unavailable }
      if issues.isEmpty && (activeIDE || !sandExcluded) { issues.append(.unavailable) }
      return QuotaSnapshot(observedAt: now, metrics: [], plan: plan, windowSamples: [])
    }
    let flagsConflict = merged != nil && unifiedSand != nil && merged != unifiedSand
    let legacyConflictsWithUnified = (weekly || membership?.hasPrefix("unified_") == true)
      && (merged == false || unifiedSand == false)
    if flagsConflict || legacyConflictsWithUnified {
      issues.append(.incompatible)
      if !activeIDE || sandExcluded { return try emptyAfterWithdrawal(plan: nil) }
      throw CursorQuotaIssue.incompatible
    }
    let unified: Bool
    if merged == true || unifiedSand == true || weekly || membership?.hasPrefix("unified_") == true
    {
      unified = true
    } else if merged == false || unifiedSand == false || monthly || info?.string("planName") != nil
    {
      unified = false
    } else {
      // Neither an invoice-cycle reset nor the user's historical bars proves plan generation.
      if !activeIDE || sandExcluded { return try emptyAfterWithdrawal(plan: nil) }
      throw issues.first ?? CursorQuotaIssue.incompatible
    }
    let plan: SubscriptionPlan = unified ? .xSubscription : .cursorLegacy
    let meter = activeIDE ? usage?.field("planUsage") : nil
    let limit = QuotaDecoder.number(meter?["limit"])
    let remaining = QuotaDecoder.number(meter?["remaining"])
    let aggregate =
      percent(meter?["totalPercentUsed"])
      ?? {
        guard let limit, limit > 0, let remaining, (0...limit).contains(remaining) else {
          return nil
        }
        return (1 - remaining / limit) * 100
      }()
    let sandPercent = !sandExcluded && (trialEnd == nil || paidSand || trial)
      ? percent(sand?["usagePercent"]) : nil
    if sand != nil && !sandPooled && !noSand && sandPercent == nil
      && (boolean(sand?["hasNonZeroIncludedLimit"]) == true
        || boolean(sand?["hasAvailableUsage"]) == true || unifiedSand == true)
    {
      issues.append(.incompatible)
    }
    let invoiceStart =
      QuotaDecoder.reset(usage?["billingCycleStart"])
      ?? QuotaDecoder.reset(info?["billingCycleStart"])
    let invoiceEnd =
      QuotaDecoder.reset(usage?["billingCycleEnd"]) ?? QuotaDecoder.reset(info?["billingCycleEnd"])
    let includedReset = QuotaDecoder.reset(info?["includedUsageResetsAt"])
    let sandStart = QuotaDecoder.reset(sand?["currentPeriodStart"])
    let sandReset = QuotaDecoder.reset(sand?["nextResetTimestampUtc"])
    var samples = [SubscriptionWindowSample]()
    func add(
      _ pool: SubscriptionPool, _ label: String, _ value: Double?, cycle: SubscriptionCycle,
      start: Date?, end: Date?
    ) {
      guard let value else { return }
      samples.append(
        SubscriptionWindowSample(
          plan: plan, pool: pool, scope: "", windowKey: pool.rawValue, label: label,
          cycle: cycle, observedAt: now, startsAt: start, resetsAt: end, percentUsed: value,
          origin: .provider))
    }
    if unified {
      // For an explicitly unified Sand week, the invoice-cycle total can still be
      // zero or describe a different period. Never attach its dates to the Sand value.
      let fromSand = !monthly && unifiedSand == true && !trial ? sandPercent : nil
      let shared = fromSand ?? percent(meter?["totalPercentUsed"])
      let cycle: SubscriptionCycle = monthly ? .monthly : .weekly
      let end: Date?
      let start: Date?
      if fromSand != nil {
        end = sandReset ?? includedReset
        start = sandStart
        if let includedReset, let sandReset, includedReset != sandReset { issues.append(.incompatible) }
      } else {
        end = includedReset ?? (monthly ? invoiceEnd : nil)
        start = monthly && end == invoiceEnd ? invoiceStart : nil
      }
      add(
        .shared, monthly ? "共享月池" : "共享周池", shared, cycle: cycle,
        start: start, end: end)
    } else {
      let end = includedReset ?? invoiceEnd
      let start = end == invoiceEnd ? invoiceStart : nil
      add(
        .cursorModels, "Cursor Models（月）", percent(meter?["autoPercentUsed"]), cycle: .monthly,
        start: start, end: end)
      add(
        .otherModels, "Other Models（月）", percent(meter?["apiPercentUsed"]), cycle: .monthly,
        start: start, end: end)
      if samples.isEmpty {
        add(.plan, "套餐总用量", aggregate, cycle: .monthly, start: start, end: end)
      }
      add(
        .grokBot, trial ? "Grok Bot（试用）" : "Grok Bot（周）", sandPercent,
        cycle: trial ? .reported : .weekly,
        start: sandStart, end: trial ? nil : sandReset)
    }
    if activeIDE && usage != nil && meter == nil { issues.append(.incompatible) }
    if !unified && meter != nil && samples.allSatisfy({ $0.pool == .grokBot }) {
      issues.append(.incompatible)
    }
    let planName = unified ? "The X Subscription" : "旧版 Cursor"
    if samples.isEmpty { return try emptyAfterWithdrawal(plan: planName) }
    let metrics = samples.compactMap { sample -> QuotaMetric? in
      guard let pct = sample.percentUsed else { return nil }
      return QuotaMetric(sample.label, pct, "%", sample.resetsAt)
    }
    var snapshot = QuotaSnapshot(
      observedAt: now, metrics: metrics, plan: planName,
      windowSamples: samples)
    let billing = QuotaBillingHint(
      planName: (info?.string("planName")?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 },
      periodStart: invoiceStart, periodEnd: invoiceEnd)
    snapshot.billing = billing.isEmpty ? nil : billing
    return snapshot
  }

  private static func boolean(_ raw: Any?) -> Bool? {
    guard let n = raw as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
    return n.boolValue
  }

  private static func percent(_ raw: Any?) -> Double? {
    guard let value = QuotaDecoder.number(raw), value >= 0 else { return nil }
    return min(value, 100)
  }
}
