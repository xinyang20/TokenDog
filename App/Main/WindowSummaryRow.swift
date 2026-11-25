import SwiftUI
import TokenDogCore

struct WindowSummaryRow: View {
    let row: SubscriptionWindowRecord
    let account: String?
    let usage: SubscriptionWindowUsage?
    let failed: Bool
    let showsWindowUsage: Bool

    /// When only a future reset is known, report activity since the first in-window
    /// reading instead of assuming a start date. Never use a corrected or expired reading.
    static func activityPeriod(_ row: SubscriptionWindowRecord) -> DateInterval? {
        if let interval = row.interval { return interval }
        guard !row.isOutsideWindow, !row.isSupersededForecast,
              row.start == nil, row.first.startsAt == nil, row.latest.startsAt == nil,
              let end = row.end, row.first.observedAt < end else { return nil }
        return DateInterval(start: row.first.observedAt, end: end)
    }

    var body: some View {
        let interval = Self.activityPeriod(row)
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text([QuotaLabel.display(row.label), account].compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.heading)
                Spacer()
                if let pct = row.latest.percentUsed {
                    Text(String(localized: "已用 \(pct.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(0...2))))%"))
                        .font(Theme.heading.monospacedDigit()).foregroundStyle(Theme.accent)
                }
            }
            Text(row.plan == .factory ? row.latest.origin.label + " · " + periodText : periodText).font(Theme.small).foregroundStyle(Theme.muted)
            if !officialAmounts.isEmpty {
                Text(officialAmounts.joined(separator: "   ·   ")).font(Theme.label.monospacedDigit())
            }

            if showsWindowUsage {
                if row.boundarySource == .firstObservation {
                    Text(String(localized: "部分周期 · 仅统计 \(windowDate(row.first.observedAt)) 首次读取后的活动。"))
                        .font(Theme.small).foregroundStyle(Theme.muted)
                }
                if interval == nil {
                    Text("周期边界不完整，同期金额未知。").font(Theme.small).foregroundStyle(Theme.muted)
                } else if let usage {
                    if usage.confirmed.records > 0 {
                        amounts(String(localized: "同渠道同期活动"), usage.confirmed)
                    }
                    if usage.unattributed.records > 0 {
                        amounts(String(localized: "同期活动 · 渠道待确认"), usage.unattributed)
                    }
                    if usage.confirmed.records + usage.unattributed.records == 0 {
                        Text("本地没有此周期的用量记录。").font(Theme.small).foregroundStyle(Theme.muted)
                    }
                    let value = usage.primary
                    Text(String(localized: "输入 \(count(value.input)) · 输出 \(count(value.output)) · 缓存读 \(count(value.cacheRead)) · 缓存写 \(count(value.cacheWrite)) · 其中推理 \(count(value.reasoning))")).font(Theme.small)
                    Text(String(localized: "请求 \(count(value.requests)) · 可定价 token \(value.pricedTokens.formatted(.number.locale(AppLanguage.locale))) · 未定价 \(String(value.records - value.pricedRecords)) 条 · 覆盖率 \((value.priceCoverage?.formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...1))) ?? "—"))")).font(Theme.small)
                    if usage.incompleteHistory { Text("本地记录不完整").font(Theme.small) }
                    DisclosureGroup("按模型和工具查看") {
                        VStack(alignment: .leading) {
                            ForEach(usage.models.keys.sorted(), id: \.self) { name in
                                if let amount = usage.models[name] { amounts(name, amount) }
                            }
                            ForEach(usage.tools.keys.sorted(), id: \.self) { name in
                                if let amount = usage.tools[name] { amounts(SourceKind(rawValue: name)?.label ?? name, amount) }
                            }
                            Text("缺时间 \(usage.untimedRecords) 条 · 跨窗口 \(usage.crossingRecords) 条")
                            Text(usage.note)
                        }.font(Theme.small)
                    }
                } else {
                    Text(failed ? String(localized: "同期用量读取失败") : String(localized: "同期用量暂无数据")).font(Theme.small)
                }
            }
            Text(row.boundarySource.label + (row.endedEarly ? String(localized: " · 提前结束") : "") + (row.truncatedAtObservation ? String(localized: " · 边界按读数截断") : "")).font(Theme.small)
            Text(String(localized: "\(row.observationCount) 次读数 · \(windowDate(row.first.observedAt)) — \(windowDate(row.latest.observedAt)) · \(row.latest.origin.label)")).font(Theme.small)
        }
        .padding(.horizontal, 13).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.layer.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
        .help(String(localized: "最近读取 \(windowDate(row.latest.observedAt))"))
    }

    private func count(_ value: Int?) -> String { value?.formatted(.number.locale(AppLanguage.locale)) ?? "—" }
    private var officialAmounts: [String] {
        [(String(localized: "已用"), row.latest.resolvedUsed), (String(localized: "剩余"), row.latest.resolvedRemaining), (String(localized: "上限"), row.resolvedCap)]
            .compactMap { label, amount in
                guard let amount, !amount.isDerived else { return nil }
                return label + " " + amount.value.formatted(.number.locale(AppLanguage.locale).precision(.significantDigits(1...12))) + " " + amount.unit
            }
    }

    private var periodText: String {
        let range: String
        switch (row.start, row.end) {
        case let (start?, end?): range = windowDate(start) + " — " + windowDate(end)
        case let (_, end?): range = String(localized: "重置 ") + windowDate(end)
        case let (start?, nil): range = String(localized: "起始 ") + windowDate(start)
        case (nil, nil): range = String(localized: "重置时间未知")
        }
        let inferred = row.boundarySource != .reported && row.interval != nil
        return (inferred ? String(localized: "推定周期 · ") : "") + range
    }

    private func amounts(_ title: String, _ value: SubscriptionAmounts) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(Theme.muted)
            Spacer()
            let tokens = value.tokens.map { (value.knownTokenRecords < value.records ? "≥ " : "") + $0.formatted(.number.locale(AppLanguage.locale)) } ?? "—"
            Text(tokens + " token")
            if let credits = value.factoryCredits { Text(credits.formatted(.number.locale(AppLanguage.locale).precision(.significantDigits(1...15))) + " FSC") }
            if row.plan == .factory, let coverage = value.priceCoverage { Text(String(localized: "定价覆盖 \(coverage.formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...1))))")) }
            Text(String(localized: "API 等价值 \(value.amountLabel)"))
        }.font(Theme.label.monospacedDigit())
    }
}
