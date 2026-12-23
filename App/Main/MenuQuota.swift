import Foundation
import TokenDogCore

/// An account-local meter identity. Display names, indices, observation and reset dates can change.
struct MenuQuotaID: Codable, Hashable {
    enum Kind: String, Codable { case window, balance }

    let provider: String
    let scope: String
    let kind: Kind
    let key: [String]

    var tool: SourceKind? {
        switch provider {
        case "codex": .codex
        case "cursor": .cursor
        case "factory": .droid
        case "antigravity": .antigravity
        case "claude": .claude
        // OpenCode Go is also used by DeepSeek Harness. Its account meter cannot identify a client.
        default: nil
        }
    }

    var unavailableTitle: String {
        let providerName = QuotaCenter.title(for: provider)
        // The selection may outlive the reading. Never expose the private account scope.
        return String(localized: "\(([providerName] + key.filter { !$0.isEmpty }).joined(separator: " · "))（暂不可用）")
    }
}

struct MenuQuotaOption: Identifiable {
    let id: MenuQuotaID
    var title: String
    var tool: SourceKind? { id.tool }
    let percentText: String?
    let countdownText: String?
    let balanceText: String?
    var resetsAt: Date? = nil
    var detailLine: QuotaDisplayLine?
}

extension QuotaCenter {
    func menuQuotaOptions(at now: Date) -> [MenuQuotaOption] {
        var options = [MenuQuotaOption]()
        for provider in Self.providerKeys where isVisible(provider) {
            guard let scope = menuQuotaScope(for: provider) else { continue }
            let snapshot = displayedSnapshot(provider)
            // Older snapshots stored known meters as plain metrics without the provider's window table.
            let legacy = snapshot.flatMap { snapshot in
                snapshot.windowSamples == nil
                    ? SubscriptionWindowSample.sourceSamples(snapshot, provider: provider, scope: scope)
                    : nil
            } ?? []
            let retained = menuRetainsFailedReading(for: provider)
            for line in menuVisibleLines(for: provider, now: now) {
                if var option = menuOption(for: line, provider: provider, scope: scope,
                                           legacy: legacy, retained: retained, now: now) {
                    option.detailLine = favoriteLine(line, key: provider, scope: scope, retained: retained)
                    options.append(option)
                }
            }
        }
        // Conflicting source records have no safe selection identity across refreshes.
        let counts = Dictionary(grouping: options, by: \.id)
        let unique = options.filter { counts[$0.id]?.count == 1 }
        let windowsByTitle = Dictionary(grouping: unique.filter { $0.id.kind == .window }, by: \.title)
        return unique.map { option in
            guard option.id.kind == .window, let peers = windowsByTitle[option.title], peers.count > 1 else { return option }
            var labeled = option
            // Only repeat the native fields that actually distinguish these identically named windows.
            let keys = peers.map(\.id.key)
            let fields = (0..<(keys.map(\.count).max() ?? 0)).compactMap { index -> String? in
                let values = Set(keys.map { $0.indices.contains(index) ? $0[index] : "" })
                guard values.count > 1 else { return nil }
                let value = option.id.key.indices.contains(index) ? option.id.key[index] : ""
                guard !value.isEmpty else { return String(localized: "未提供") }
                if option.id.provider == "codex" {
                    return index == 3 ? String(localized: "\(value) 分钟") : value
                }
                switch index {
                case 0: return SubscriptionPlan(rawValue: value)?.windowTitle ?? value
                case 3: return SubscriptionCycle(rawValue: value)?.windowTitle ?? value
                case 4: return String(localized: "\(value) 分钟")
                default: return value
                }
            }
            labeled.title += "（" + fields.joined(separator: " / ") + "）"
            return labeled
        }
    }

    private func menuOption(for line: QuotaDisplayLine, provider: String, scope: String,
                            legacy: [SubscriptionWindowSample], retained: Bool, now: Date) -> MenuQuotaOption? {
        let name = QuotaProvider(rawValue: provider)?.label ?? provider.capitalized
        let title = name + " · " + QuotaLabel.display(line.label)
        let prefix = retained ? String(localized: "旧 ") : ""
        let key: [String]
        let reportedPercent: Double?
        switch line.reading {
        case .credits:
            return MenuQuotaOption(id: .init(provider: provider, scope: scope, kind: .balance, key: ["credits"]),
                                   title: "Codex Credits", percentText: nil, countdownText: nil,
                                   balanceText: prefix + line.value + " Credits")
        case .codex(let window):
            key = [window.provider ?? "", window.limitID, window.slot, window.windowMinutes.map(String.init) ?? ""]
            reportedPercent = window.usedPercent
        case .window(let window):
            guard window.scope.isEmpty || window.scope == scope else { return nil }
            key = Self.menuWindowKey(window)
            reportedPercent = window.percentUsed
        case .metric(let metric):
            if let balanceField = Self.menuBalanceField(provider: provider, metric: metric) {
                let amount = metric.value.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(2...8)))
                return MenuQuotaOption(id: .init(provider: provider, scope: scope, kind: .balance,
                                                 key: [balanceField, metric.unit]), title: title + "（" + metric.unit + "）",
                                       percentText: nil, countdownText: nil,
                                       balanceText: String(localized: "\(prefix)余额 \(amount) \(metric.unit)"))
            }
            guard metric.unit == "%",
                  let window = legacy.first(where: { $0.label == metric.label && $0.resetsAt == metric.reset
                      && $0.percentUsed == metric.value }) else { return nil }
            key = Self.menuWindowKey(window)
            reportedPercent = window.percentUsed
        case nil: return nil
        }

        let expired = line.reset.map { $0 <= now } ?? false
        let display = NumberDisplay.shared
        let percent = reportedPercent.map {
            guard !expired else { return String(localized: "已重置") }
            let value = display.quotaPercent($0).formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(0...2)))
            return prefix + (display.showsRemaining ? String(localized: "余 ") : String(localized: "用 ")) + value + "%"
        }
        let countdown = line.reset.map { String(localized: "\(prefix)重置 \(QuotaClock.remaining(until: $0, now: now))") }
        return MenuQuotaOption(id: .init(provider: provider, scope: scope, kind: .window, key: key),
                               title: title, percentText: percent,
                               countdownText: expired ? String(localized: "已重置") : countdown, balanceText: nil, resetsAt: line.reset)
    }

    private static func menuWindowKey(_ sample: SubscriptionWindowSample) -> [String] {
        var key = [sample.plan.rawValue, sample.pool.rawValue, sample.windowKey, sample.cycle.rawValue]
        if sample.cycle == .reported, let duration = sample.durationMinutes { key.append(String(duration)) }
        return key
    }

    private static func menuBalanceField(provider: String, metric: QuotaMetric) -> String? {
        guard metric.value.isFinite, metric.value >= 0, !metric.unit.isEmpty else { return nil }
        switch (provider, metric.label) {
        case ("googleCredits", "Google AI credits") where metric.unit == "credits": return "remaining_credits"
        case ("deepSeek", "总余额"): return "total_balance"
        case ("deepSeek", "赠送余额"): return "granted_balance"
        case ("deepSeek", "充值余额"): return "topped_up_balance"
        case ("devin", "额外余额") where metric.unit == "USD": return "overage_balance"
        case ("factory", "Extra Usage 余额") where metric.unit == "USD": return "extraUsageBalanceCents"
        default: return nil
        }
    }
}

extension QuotaCenter {
    func firstTrackedPercentID(at now: Date) -> MenuQuotaID? {
        let available = menuQuotaOptions(at: now).filter { $0.percentText != nil }.map(\.id)
        return trackedMenuQuotas?.first(where: available.contains) ?? available.first
    }
}
