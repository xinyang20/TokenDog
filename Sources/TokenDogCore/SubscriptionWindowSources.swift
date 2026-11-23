import Foundation

extension SubscriptionPlan {
    static func glm(provider: QuotaProvider, reportedPlan: String?) -> Self {
        if provider == .glmGlobal { return .glmInternational }
        let name = reportedPlan?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["start plan", "bigmodel-start-plan", "account:bigmodel-start-plan"].contains(name ?? "") ? .glmStart : .glmDomestic
    }
}

public extension SubscriptionWindowSample {
    /// Balance, prepaid credit and overall aggregates have no subscription cycle.
    static func sourceSamples(_ snapshot: QuotaSnapshot, provider: String, scope: String) -> [Self] {
        let basePlan: SubscriptionPlan
        switch provider {
        case "cursor.auto":
            return (snapshot.windowSamples ?? []).filter { [.cursorLegacy, .xSubscription].contains($0.plan) }
                .map { $0.scopedForHistory(scope, origin: .provider) }
        case "factory":
            return (snapshot.windowSamples ?? []).filter { $0.plan == .factory }
                .map { $0.scopedForHistory(scope, origin: $0.origin) }
        case "geminiWeb", "antigravity":
            return (snapshot.windowSamples ?? []).filter { $0.plan == .googleAI }
                .map { $0.scopedForHistory(scope, origin: $0.origin) }
        case "claude":
            return (snapshot.windowSamples ?? []).filter { $0.plan == .claude }
                .map { $0.scopedForHistory(scope, origin: .provider) }
        case "go": basePlan = .openCodeGo
        case "devin": basePlan = .devin
        case "glmCN": basePlan = .glm(provider: .glmCN, reportedPlan: snapshot.plan)
        case "glmGlobal": basePlan = .glmInternational
        case "cursor":
            if let windows = snapshot.windowSamples {
                return windows.filter { [.cursorLegacy, .xSubscription].contains($0.plan) }
                    .map { $0.scopedForHistory(scope, origin: .manual) }
            }
            // Pre-window snapshots only store the original plan and metric labels.
            if snapshot.plan == "The X Subscription" { basePlan = .xSubscription }
            else if snapshot.plan == "旧版 Cursor" { basePlan = .cursorLegacy }
            else { return [] }
        default: return []
        }
        let origin:SubscriptionObservationOrigin = provider == "cursor" ? .manual : .provider
        // Provider-supplied window keys are authoritative, even when two named meters
        // share a display label. Older archives have no details and use the labels below.
        if [.glmDomestic, .glmStart, .glmInternational, .openCodeGo, .devin].contains(basePlan),
           let details = snapshot.windowSamples {
            return details.filter { $0.plan == basePlan }.map { $0.scopedForHistory(scope, origin: origin) }
        }
        var rows = [Self]()
        for m in snapshot.metrics where m.unit == "%" {
            let cycle: SubscriptionCycle, key: String, pool: SubscriptionPool
            switch (basePlan,m.label) {
            case (.cursorLegacy,"Cursor Models（月）"): cycle = .monthly; pool = .cursorModels; key = pool.rawValue
            case (.cursorLegacy,"Other Models（月）"): cycle = .monthly; pool = .otherModels; key = pool.rawValue
            case (.cursorLegacy,"Grok Bot（周）"): cycle = .weekly; pool = .grokBot; key = pool.rawValue
            case (.xSubscription,"共享周池"): cycle = .weekly; pool = .shared; key = pool.rawValue
            case (.openCodeGo,"5 小时"), (.glmDomestic,"5 小时"), (.glmStart,"5 小时"), (.glmInternational,"5 小时"):
                cycle = .fiveHours; pool = .plan; key = "fiveHours"
            case (.devin,"本日"): cycle = .daily; pool = .plan; key = "daily"
            case (.openCodeGo,"本周"),(.openCodeGo,"每周"),(.devin,"本周"),(.glmDomestic,"本周"),(.glmStart,"本周"),(.glmInternational,"本周"):
                cycle = .weekly; pool = .plan; key = "weekly"
            case (.openCodeGo,"本月"),(.openCodeGo,"每月"): cycle = .monthly; pool = .plan; key = "monthly"
            default: continue
            }
            rows.append(Self(plan:basePlan,pool:pool,scope:scope,windowKey:key,label:m.label,cycle:cycle,
                observedAt:snapshot.observedAt,resetsAt:m.reset,percentUsed:m.value,origin:origin))
        }
        for detail in snapshot.windowSamples ?? [] where detail.plan == basePlan {
            rows.removeAll { $0.windowKey == detail.windowKey && $0.pool == detail.pool }
            rows.append(detail.scopedForHistory(scope,origin:origin))
        }
        return rows
    }

    static func codex(_ window: CodexQuotaWindow, scope: String) -> Self? {
        guard window.provider?.lowercased() == "openai", let percent = window.usedPercent else { return nil }
        let minutes = window.windowMinutes
        let cycle:SubscriptionCycle = minutes == 300 ? .fiveHours : minutes == 10080 ? .weekly :
            minutes == 1440 ? .daily : minutes == nil ? .unknown : .reported
        return Self(plan:.chatGPT,pool:.plan,scope:scope,windowKey:"\(window.limitID)/\(window.slot)",
            label:window.displayName,cycle:cycle,
            observedAt:window.observedAt,resetsAt:window.resetsAt,durationMinutes:minutes,
            percentUsed:percent,origin:.localLog)
    }
}
