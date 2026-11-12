import SwiftUI
import TokenDogCore

struct WindowSummaryRow: View {
    let row: SubscriptionWindowRecord
    let account: String?
    let service: TokenDogService?
    let revision: Int
    @State private var usage: SubscriptionWindowUsage?
    @State private var failed = false
    @State private var retry = 0

    private struct Query: Equatable {
        let interval: DateInterval?
        let revision: Int
        let retry: Int
        let service: ObjectIdentifier?
    }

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
                Text([row.label, account].compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.heading)
                Spacer()
                if let pct = row.latest.percentUsed {
                    Text(NumberDisplay.shared.quotaLabel + " " +
                         NumberDisplay.shared.quotaPercent(pct).formatted(.number.precision(.fractionLength(0...2))) + "%")
                        .font(Theme.heading.monospacedDigit()).foregroundStyle(Theme.accent)
                }
            }
            Text(row.plan == .factory ? row.latest.origin.label + " · " + periodText : periodText).font(Theme.small).foregroundStyle(Theme.muted)
            if !officialAmounts.isEmpty {
                Text(officialAmounts.joined(separator: "   ·   ")).font(Theme.label.monospacedDigit())
            }

            if interval != nil && row.interval == nil {
                Text("部分周期 · 仅统计 " + windowDate(row.first.observedAt) + " 首次读取后的活动。")
                    .font(Theme.small).foregroundStyle(Theme.muted)
            }
            if interval == nil {
                Text("周期边界不完整，同期金额未知。").font(Theme.small).foregroundStyle(Theme.muted)
            } else if let usage {
                if usage.confirmed.records > 0 {
                    amounts("同渠道同期活动", usage.confirmed)
                }
                if usage.unattributed.records > 0 {
                    amounts("同期活动 · 渠道待确认", usage.unattributed)
                }
                if usage.confirmed.records + usage.unattributed.records == 0 {
                    Text("本地没有此周期的用量记录。").font(Theme.small).foregroundStyle(Theme.muted)
                }
                if usage.untimedRecords > 0 {
                    Text("\(usage.untimedRecords) 条记录缺少时间或跨越窗口，未计入同期用量。").font(Theme.small).foregroundStyle(Theme.muted)
                }
            } else if failed {
                HStack { Text("同期用量读取失败"); Button("重试") { retry += 1 } }.font(Theme.small)
            } else {
                Text(service == nil ? "本地账本不可用。" : "正在读取同期用量…").font(Theme.small).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 13).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.layer.opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
        .help("最近读取 " + windowDate(row.latest.observedAt))
        .task(id: Query(interval: interval, revision: revision, retry: retry, service: service.map(ObjectIdentifier.init))) {
            guard let interval, let service else { usage = nil; failed = false; return }
            if usage?.interval != interval { usage = nil }
            failed = false
            do {
                let result = try await service.subscriptionUsage(plan: row.plan, pool: row.pool, interval: interval)
                if !Task.isCancelled { usage = result }
            } catch {
                if !Task.isCancelled { usage = nil; failed = true }
            }
        }
    }

    private var officialAmounts: [String] {
        [("已用", row.latest.resolvedUsed), ("剩余", row.latest.resolvedRemaining), ("上限", row.resolvedCap)]
            .compactMap { label, amount in
                guard let amount, !amount.isDerived else { return nil }
                return label + " " + amount.value.formatted(.number.precision(.significantDigits(1...12))) + " " + amount.unit
            }
    }

    private var periodText: String {
        let range: String
        switch (row.start, row.end) {
        case let (start?, end?): range = windowDate(start) + " — " + windowDate(end)
        case let (_, end?): range = "重置 " + windowDate(end)
        case let (start?, nil): range = "起始 " + windowDate(start)
        case (nil, nil): range = "重置时间未知"
        }
        let inferred = row.boundarySource != .reported && row.interval != nil
        return (inferred ? "推定周期 · " : "") + range
    }

    private func amounts(_ title: String, _ value: SubscriptionAmounts) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(Theme.muted)
            Spacer()
            let tokens = value.tokens.map { (value.knownTokenRecords < value.records ? "≥ " : "") + $0.formatted() } ?? "—"
            Text(tokens + " token")
            if let credits = value.factoryCredits { Text(credits.formatted(.number.precision(.significantDigits(1...15))) + " FSC") }
            if row.plan == .factory, let coverage = value.priceCoverage { Text("定价覆盖 " + coverage.formatted(.percent)) }
            let costs = [value.usd.map { ShortFormat.money($0) }, value.cny.map { ShortFormat.money($0, currency: "CNY") }]
                .compactMap { $0 }
            Text("API 等价值 " + (costs.isEmpty ? "—" : (value.pricedRecords < value.records ? "部分 " : "") + costs.joined(separator: " / ")))
        }.font(Theme.label.monospacedDigit())
    }
}
