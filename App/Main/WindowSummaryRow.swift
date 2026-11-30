import SwiftUI
import TokenDogCore

struct WindowSummaryRow: View {
    let row: SubscriptionWindowRecord
    let current: Bool
    let usage: SubscriptionWindowUsage?
    let failed: Bool
    let showsWindowUsage: Bool
    @State private var expanded = false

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
        VStack(alignment: .leading, spacing: 12) {
            header
            if current || expanded { details }
        }
        .padding(.horizontal, 16).padding(.vertical, current ? 15 : 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius))
        .overlay {
            RoundedRectangle(cornerRadius: Theme.radius)
                .strokeBorder(current ? Theme.accent.opacity(0.45) : Theme.border, lineWidth: current ? 1 : 0.7)
        }
        .help(String(localized: "最近读取 \(windowDate(row.latest.observedAt))"))
    }

    private var percent: Double? { row.latest.percentUsed }
    private var level: Color {
        guard let percent else { return Theme.muted }
        return percent < 70 ? Theme.good : percent < 90 ? Theme.warning : Theme.danger
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(current ? QuotaLabel.display(row.label) : rangeText).font(current ? Theme.heading : Theme.label.weight(.semibold).monospacedDigit())
                    if current { WindowTag(text: String(localized: "本窗口"), tone: Theme.accent) }
                    ForEach(flags, id: \.self) { WindowTag(text: $0, tone: Theme.warning) }
                }
                Text(([row.plan == .factory ? row.latest.origin.label : nil] + [current ? periodText : row.boundarySource.label]).compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.small).foregroundStyle(Theme.muted)
            }
            Spacer(minLength: 12)
            if !current && !expanded && showsWindowUsage { usageSummary }
            if let percent {
                VStack(alignment: .trailing, spacing: 5) {
                    Text(String(localized: "已用 \(percent.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(0...2))))%"))
                        .font((current ? Theme.heading : Theme.label.weight(.semibold)).monospacedDigit()).foregroundStyle(current ? level : Theme.ink)
                    if !current { SignalBar(ratio: percent / 100, color: level, height: 4).frame(width: 96) }
                }
            }
            if !current {
                Button { withAnimation(Theme.animation) { expanded.toggle() } } label: {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0)).foregroundStyle(Theme.muted)
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(expanded ? String(localized: "收起详情") : String(localized: "展开详情"))
                .accessibilityLabel(expanded ? String(localized: "收起详情") : String(localized: "展开详情"))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if !current { withAnimation(Theme.animation) { expanded.toggle() } } }
    }

    @ViewBuilder private var usageSummary: some View {
        if Self.activityPeriod(row) != nil, let usage, usage.confirmed.records + usage.unattributed.records > 0 {
            let value = usage.primary
            VStack(alignment: .trailing, spacing: 2) {
                Text(tokenText(value) + " token").font(Theme.label.monospacedDigit())
                if value.compactAmountLabel != "—" { Text(value.compactAmountLabel).font(Theme.small.monospacedDigit()).foregroundStyle(Theme.muted) }
            }.frame(minWidth: 110, alignment: .trailing)
        } else {
            Text("—").font(Theme.label).foregroundStyle(Theme.muted).frame(minWidth: 110, alignment: .trailing)
                .help(usage == nil ? (failed ? String(localized: "同期用量读取失败") : String(localized: "同期用量暂无数据")) : String(localized: "本地没有此周期的用量记录。"))
        }
    }

    @ViewBuilder private var details: some View {
        if current, let percent { SignalBar(ratio: percent / 100, color: level, height: 6) }
        if !officialAmounts.isEmpty {
            HStack(spacing: 18) {
                ForEach(officialAmounts, id: \.0) { label, value in stat(label, value) }
            }
        }
        if showsWindowUsage {
            Divider()
            activity
        }
        Divider()
        Text(((current ? [row.boundarySource.label] : []) + [String(localized: "\(row.observationCount) 次读数 · \(windowDate(row.first.observedAt)) — \(windowDate(row.latest.observedAt)) · \(row.latest.origin.label)")]).joined(separator: " · "))
            .font(Theme.small).foregroundStyle(Theme.muted)
    }

    @ViewBuilder private var activity: some View {
        if row.boundarySource == .firstObservation {
            Text(String(localized: "部分周期 · 仅统计 \(windowDate(row.first.observedAt)) 首次读取后的活动。"))
                .font(Theme.small).foregroundStyle(Theme.muted)
        }
        if Self.activityPeriod(row) == nil {
            Text("周期边界不完整，同期金额未知。").font(Theme.small).foregroundStyle(Theme.muted)
        } else if let usage {
            if usage.confirmed.records > 0 { amounts(String(localized: "同渠道同期活动"), usage.confirmed, prominent: true) }
            if usage.unattributed.records > 0 { amounts(String(localized: "同期活动 · 渠道待确认"), usage.unattributed, prominent: true) }
            if usage.confirmed.records + usage.unattributed.records == 0 {
                Text("本地没有此周期的用量记录。").font(Theme.small).foregroundStyle(Theme.muted)
            } else {
                let value = usage.primary
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 92, maximum: 150), spacing: 18, alignment: .leading)], alignment: .leading, spacing: 10) {
                    stat(String(localized: "输入"), count(value.input))
                    stat(String(localized: "输出"), count(value.output))
                    stat(String(localized: "缓存读"), count(value.cacheRead))
                    stat(String(localized: "缓存写"), count(value.cacheWrite))
                    stat(String(localized: "推理"), count(value.reasoning))
                    stat(String(localized: "请求"), count(value.requests))
                }
                Text(String(localized: "可定价 token \(value.pricedTokens.formatted(.number.locale(AppLanguage.locale))) · 未定价 \(String(value.records - value.pricedRecords)) 条 · 覆盖率 \((value.priceCoverage?.formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...1))) ?? "—"))"))
                    .font(Theme.small).foregroundStyle(Theme.muted)
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(usage.models.keys.sorted(), id: \.self) { name in
                            if let amount = usage.models[name] { amounts(name, amount, prominent: false) }
                        }
                        ForEach(usage.tools.keys.sorted(), id: \.self) { name in
                            if let amount = usage.tools[name] { amounts(SourceKind(rawValue: name)?.label ?? name, amount, prominent: false) }
                        }
                        Text("缺时间 \(usage.untimedRecords) 条 · 跨窗口 \(usage.crossingRecords) 条").foregroundStyle(Theme.muted)
                        Text(usage.note).foregroundStyle(Theme.muted)
                    }.font(Theme.small).padding(.top, 6)
                } label: {
                    Text("按模型和工具查看").font(Theme.label)
                }.tint(Theme.accent)
            }
            if usage.incompleteHistory { Text("本地记录不完整").font(Theme.small).foregroundStyle(Theme.warning) }
        } else {
            Text(failed ? String(localized: "同期用量读取失败") : String(localized: "同期用量暂无数据")).font(Theme.small)
                .foregroundStyle(failed ? Theme.warning : Theme.muted)
        }
    }

    private var flags: [String] {
        [row.boundarySource == .firstObservation ? String(localized: "部分周期") : nil,
         row.endedEarly ? String(localized: "提前结束") : nil,
         row.truncatedAtObservation ? String(localized: "边界按读数截断") : nil].compactMap { $0 }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(Theme.small).foregroundStyle(Theme.muted)
            Text(value).font(Theme.label.monospacedDigit()).foregroundStyle(Theme.ink).lineLimit(1)
        }
    }

    private func tokenText(_ value: SubscriptionAmounts) -> String {
        value.tokens.map { (value.knownTokenRecords < value.records ? "≥ " : "") + $0.formatted(.number.locale(AppLanguage.locale)) } ?? "—"
    }

    private func count(_ value: Int?) -> String { value?.formatted(.number.locale(AppLanguage.locale)) ?? "—" }
    private var officialAmounts: [(String, String)] {
        [(String(localized: "已用"), row.latest.resolvedUsed), (String(localized: "剩余"), row.latest.resolvedRemaining), (String(localized: "上限"), row.resolvedCap)]
            .compactMap { label, amount in
                guard let amount, !amount.isDerived else { return nil }
                return (label, amount.value.formatted(.number.locale(AppLanguage.locale).precision(.significantDigits(1...12))) + " " + amount.unit)
            }
    }

    private var rangeText: String {
        switch (row.start, row.end) {
        case let (start?, end?): windowDate(start) + " — " + windowDate(end)
        case let (_, end?): String(localized: "重置 ") + windowDate(end)
        case let (start?, nil): String(localized: "起始 ") + windowDate(start)
        case (nil, nil): String(localized: "重置时间未知")
        }
    }

    private var periodText: String {
        let inferred = row.boundarySource != .reported && row.interval != nil
        return (inferred ? String(localized: "推定周期 · ") : "") + rangeText
    }

    private func amounts(_ title: String, _ value: SubscriptionAmounts, prominent: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title).font(prominent ? Theme.label : Theme.small).foregroundStyle(Theme.muted)
            Spacer()
            Text(tokenText(value) + " token").font((prominent ? Theme.heading : Theme.small).monospacedDigit())
            if let credits = value.factoryCredits {
                Text(credits.formatted(.number.locale(AppLanguage.locale).precision(.significantDigits(1...15))) + " FSC").font(Theme.label.monospacedDigit())
            }
            if row.plan == .factory, let coverage = value.priceCoverage {
                Text(String(localized: "定价覆盖 \(coverage.formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...1))))"))
                    .font(Theme.small).foregroundStyle(Theme.muted)
            }
            Text(String(localized: "API 等价值 \(value.amountLabel)")).font((prominent ? Theme.label : Theme.small).monospacedDigit())
                .foregroundStyle(prominent ? Theme.ink : Theme.muted)
        }
    }
}

struct WindowTag: View {
    let text: String
    let tone: Color
    var body: some View {
        Text(text).font(Theme.small.weight(.medium)).foregroundStyle(tone)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(tone.opacity(0.12), in: Capsule())
    }
}
