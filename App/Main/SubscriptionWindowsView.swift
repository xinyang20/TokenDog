import SwiftUI
import TokenDogCore

enum WindowTimeFilter: String {
    case current = "当前"
    case history = "历史"
    case undated = "待核实"

    static func classify(start: Date?, end: Date?, now: Date) -> Self {
        if let end, end <= now { return .history }
        if let start, let end, start <= now, now < end { return .current }
        return .undated
    }
    static func classify(_ record: SubscriptionWindowRecord, now: Date) -> Self {
        if record.isSupersededForecast || record.isOutsideWindow || record.isUnstarted && record.end.map({ $0 <= now }) != false { return .undated }
        return classify(start: record.start, end: record.end, now: now)
    }
}

func windowDate(_ date: Date?) -> String {
    guard let date else { return String(localized: "未知") }
    return date.formatted(.dateTime.locale(AppLanguage.locale).year().month(.twoDigits).day(.twoDigits).hour().minute())
}

extension SubscriptionPlan {
    var tileKey: String {
        switch self {
        case .googleAI: "geminiWeb"
        case .chatGPT: "codex"
        case .factory: "factory"
        case .devin: "devin"
        case .cursorLegacy, .xSubscription: "cursor"
        case .claude: "claude"
        case .deepSeekAPI: "deepSeek"
        case .openCodeGo: "go"
        case .glmDomestic, .glmStart: "glmCN"
        case .glmInternational: "glmGlobal"
        }
    }
    var windowTitle: String {
        switch self {
        case .deepSeekAPI: "DeepSeek API"
        case .openCodeGo: "OpenCode Go"
        case .glmDomestic: String(localized: "GLM 国内 Coding Plan")
        case .glmStart: String(localized: "GLM 国内 Start Plan")
        case .glmInternational: String(localized: "GLM 国际 Coding Plan")
        case .googleAI: "Google One · Google AI"
        case .chatGPT: "Codex / ChatGPT"
        case .factory: "Factory Droid"
        case .devin: "Devin"
        case .cursorLegacy: String(localized: "旧版 Cursor")
        case .xSubscription: "The X Subscription"
        case .claude: "Claude"
        }
    }
}

extension SubscriptionCycle {
    var windowTitle: String {
        switch self {
        case .fiveHours: String(localized: "5 小时")
        case .sixHours: String(localized: "6 小时")
        case .daily: String(localized: "每日")
        case .weekly: String(localized: "每周")
        case .monthly: String(localized: "每月")
        case .reported: String(localized: "其他已报告周期")
        case .unknown: String(localized: "未知周期")
        }
    }
}

private extension SubscriptionWindowSample {
    var pickerID: String { pool.rawValue + "/" + windowKey }
    var pickerLabel: String {
        switch (plan, pool) {
        case (.cursorLegacy, .cursorModels): "Cursor"
        case (.cursorLegacy, .otherModels): "Other"
        case (.cursorLegacy, .grokBot): "Bot"
        default: QuotaLabel.display(label)
        }
    }
    var factoryPeriodLabel: String {
        switch durationMinutes {
        case 300: "5h"
        case 10_080: "7d"
        case 43_200: "30d"
        default: windowKey == "billing" ? String(localized: "账期") : label
        }
    }

    var groupLabel: String {
        if plan == .factory {
            switch pool {
            case .factoryStandard: return "Standard"
            case .factoryCore: return "Core"
            case .factoryPremium: return "Premium"
            default: return String(localized: "套餐")
            }
        }
        // Bucket IDs are shared by CLI reports, status-line exports and older snapshots.
        switch windowKey {
        case "gemini-5h", "gemini-weekly": return "Gemini"
        case "3p-5h", "3p-weekly": return "Other"
        case "gemini-argon-wtu-5h", "gemini-argon-wtu-weekly": return "Argon"
        default: break
        }
        var name = label
        if let separator = name.range(of: " · ", options: .backwards) {
            name = String(name[..<separator.lowerBound])
        } else if let suffix = ["-5h", "-weekly"].first(where: name.hasSuffix) {
            name.removeLast(suffix.count)
        }
        switch name.lowercased() {
        case "gemini", "gemini models": return "Gemini"
        case "3p", "other", "other models", "third-party models", "claude and gpt models", "claude & gpt models": return "Other"
        case "argon", "gemini argon", "gemini 4 argon", "gemini-argon-wtu": return "Argon"
        default: return name
        }
    }

    var periodLabel: String {
        if plan == .factory { return factoryPeriodLabel }
        switch cycle {
        case .fiveHours: return "5h"
        case .weekly: return "week"
        default: return label.components(separatedBy: " · ").last ?? label
        }
    }

    var agyUsagePool: SubscriptionPool {
        switch groupLabel {
        case "Gemini": .agyGemini
        case "Other": .agyOther
        case "Argon": .agyArgon
        default: .plan
        }
    }
}

struct ScopedWindowUsage: View {
    @ObservedObject private var moneyDisplay = MoneyDisplay.shared
    let plan: SubscriptionPlan
    let scope: String
    let samples: [SubscriptionWindowSample]
    let history: [SubscriptionWindowRecord]
    let isAntigravity: Bool
    let service: TokenDogService?
    let cache: WindowUsageCache
    let revision: Int
    let reload: Int
    let detail: Bool
    let showsWindowUsage: Bool
    let open: () -> Void
    @AppStorage private var saved: String
    @State private var limit = 12
    @State private var amounts: [DateInterval: SubscriptionWindowUsage] = [:]
    @State private var loadedSelection: UsageSelection?
    @State private var error = false

    init(plan: SubscriptionPlan, scope: String, samples: [SubscriptionWindowSample], history: [SubscriptionWindowRecord], isAntigravity: Bool = false,
         service: TokenDogService?, cache: WindowUsageCache, revision: Int, reload: Int, detail: Bool, showsWindowUsage: Bool = true, open: @escaping () -> Void) {
        self.plan = plan
        self.scope = scope
        self.samples = samples
        self.history = history
        self.isAntigravity = isAntigravity
        self.service = service
        self.cache = cache
        self.revision = revision
        self.reload = reload
        self.showsWindowUsage = showsWindowUsage
        self.detail = detail
        self.open = open
        _saved = AppStorage(wrappedValue: "", "quota.window." + plan.rawValue + "." + scope, store: DemoMode.defaults)
    }

    private struct Request: Equatable {
        let selection: UsageSelection
        let keys: [WindowUsageCache.Key]
        let revision: Int
        let reload: Int
    }
    private struct UsageSelection: Equatable {
        let scope: String
        let window: String
        let service: ObjectIdentifier?
    }
    var body: some View {
        let options = samples.filter { $0.cycle != .unknown && $0.pool != .prepaid }
        if let option = options.first(where: { $0.pickerID == saved }) ?? options.first(where: { $0.cycle == .weekly }) ?? options.first {
            let series = history.filter { $0.plan == plan && $0.pool == option.pool && $0.scope == scope && $0.windowKey == option.windowKey && ($0.cycle == option.cycle || $0.latest.durationMinutes == option.durationMinutes && option.durationMinutes != nil) }
            // An unlinked agy session only provides its current report. It can still
            // describe a real interval without persisting cross-account history.
            let live = isAntigravity && !series.contains(where: { $0.latest.observedAt >= option.observedAt || ($0.end != nil && $0.end == option.resetsAt) })
                ? SubscriptionWindowRecord.group([option]) : []
            let rows = (live + series).filter { !$0.isSupersededForecast && !$0.isOutsideWindow }
                .sorted { $0.latest.observedAt > $1.latest.observedAt }
            let now = Date.now
            let current = rows.first { WindowTimeFilter.classify($0, now: now) == .current || ($0.end == nil && $0.latest.observedAt == option.observedAt) }
            let past = rows.filter { WindowTimeFilter.classify($0, now: now) == .history }
            let visible = (current.map { [$0] } ?? []) + past.prefix(detail ? max(0,limit - (current == nil ? 0 : 1)) : 1)
            let usagePool = isAntigravity ? option.agyUsagePool : option.pool
            let keys = showsWindowUsage ? visible.compactMap { row in row.interval.map { WindowUsageCache.Key(plan: plan, pool: usagePool, interval: $0) } } : []
            let selection = UsageSelection(scope: scope, window: option.pickerID, service: service.map(ObjectIdentifier.init))
            VStack(alignment: .leading, spacing: 6) {
                if (detail || showsWindowUsage) && (plan == .factory || isAntigravity) && options.count > 1 {
                    groupedPickers(options, selected: option)
                } else if (detail || showsWindowUsage) && options.count > 1 {
                    let item = { (id: String) in options.first { $0.pickerID == id } }
                    let picker = SegmentStrip(options: options.map(\.pickerID), value: Binding(get: { option.pickerID }, set: { saved = $0; limit = 12 }),
                                              accessibility: { id in item(id).map { QuotaLabel.display($0.label) } ?? id }) { id in item(id)?.pickerLabel ?? id }
                    ViewThatFits(in: .horizontal) {
                        picker.fixedSize()
                        ScrollView(.horizontal) { picker.fixedSize() }.scrollIndicators(.automatic)
                    }
                }
                if detail {
                    let history = visible.filter { $0.id != current?.id }
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            if showsWindowUsage && isAntigravity && visible.isEmpty {
                                Text("周期边界不完整，同期金额未知。").font(Theme.small).foregroundStyle(Theme.muted)
                            }
                            if let current, visible.contains(where: { $0.id == current.id }) {
                                WindowSummaryRow(row: current, current: true, usage: current.interval.flatMap { amounts[$0] },
                                                 failed: error, showsWindowUsage: showsWindowUsage)
                            }
                            if !history.isEmpty {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    Text("历史窗口").font(Theme.label.weight(.semibold))
                                    Text(String(past.count)).font(Theme.small.monospacedDigit()).foregroundStyle(Theme.muted)
                                }.padding(.top, current == nil ? 0 : 12).padding(.bottom, 2)
                            }
                            ForEach(history) { row in
                                WindowSummaryRow(row: row, current: false, usage: row.interval.flatMap { amounts[$0] },
                                                 failed: error, showsWindowUsage: showsWindowUsage)
                            }
                            if rows.count > visible.count && past.count > visible.filter({ $0.end ?? .distantFuture <= now }).count {
                                Button(String(localized: "更多")) { limit += 12 }.buttonStyle(DashboardButton())
                                    .frame(maxWidth: .infinity).padding(.top, 4)
                            }
                        }.padding(.top, 4)
                    }
                } else if showsWindowUsage {
                    let summaries = [(current, true), (past.first, false)].compactMap { row, isCurrent -> (SubscriptionWindowRecord, Bool, SubscriptionWindowUsage)? in
                        guard let row, let interval = row.interval, let usage = amounts[interval], usage.primary.records > 0 else { return nil }
                        return (row, isCurrent, usage)
                    }
                    Divider().padding(.vertical, 2)
                    HStack(alignment: .firstTextBaseline) {
                        if !summaries.isEmpty && (isAntigravity || [.chatGPT,.devin,.cursorLegacy,.xSubscription,.factory,.claude].contains(plan)) {
                            Text("同期本地用量").font(Theme.small).foregroundStyle(Theme.muted).help("本地记录尚未确认实际扣款去向。")
                        }
                        Spacer()
                        detailLink
                    }
                    ForEach(summaries, id: \.0.id) { row, isCurrent, usage in
                        compact(row, current: isCurrent, usage: usage, now: now)
                    }
                    if isAntigravity && summaries.isEmpty && !error {
                        if keys.isEmpty {
                            Text("周期边界不完整，同期金额未知。").font(Theme.small).foregroundStyle(Theme.muted)
                        } else if !amounts.isEmpty {
                            Text("本地没有此周期的用量记录。").font(Theme.small).foregroundStyle(Theme.muted)
                        }
                    }
                }
                if !detail && !showsWindowUsage { HStack { Spacer(); detailLink } }
                if showsWindowUsage && error { Text("同期用量读取失败").font(Theme.small).foregroundStyle(Theme.warning) }
            }
            .task(id: showsWindowUsage ? Request(selection: selection, keys: keys, revision: revision, reload: reload) : nil) {
                guard showsWindowUsage else { amounts = [:]; error = false; return }
                if loadedSelection != selection { amounts = [:]; error = false; loadedSelection = selection }
                guard let service else { return }
                do {
                    let updated = try await cache.load(keys, service: service, revision: revision, reload: reload)
                    try Task.checkCancellation()
                    amounts = updated
                    error = false
                } catch {
                    if !Task.isCancelled { amounts = [:]; self.error = true }
                }
            }
        } else if detail {
            ContentUnavailableView("尚无可见的周期窗口", systemImage: "calendar")
        }
    }

    @ViewBuilder private func groupedPickers(_ options: [SubscriptionWindowSample], selected: SubscriptionWindowSample) -> some View {
        let groups = Dictionary(grouping: options, by: \.groupLabel)
        let order = isAntigravity ? ["Gemini", "Other", "Argon"] : ["Standard", "Core", "Premium", String(localized: "套餐")]
        let visibleGroups = order.filter { groups[$0] != nil } + groups.keys.filter { !order.contains($0) }.sorted()
        let groupPicker = SegmentStrip(options: visibleGroups, value: Binding(get: { selected.groupLabel }, set: { group in
            let periods = groups[group] ?? []
            if let next = periods.first(where: { $0.cycle == selected.cycle && $0.durationMinutes == selected.durationMinutes }) ?? periods.first(where: { $0.cycle == .weekly }) ?? periods.first {
                saved = next.pickerID
                limit = 12
            }
        })) { $0 }
        let groupPeriods = groups[selected.groupLabel] ?? []
        let periods = isAntigravity ? groupPeriods.sorted { $0.cycle == .fiveHours && $1.cycle != .fiveHours } : groupPeriods
        let item = { (id: String) in periods.first { $0.pickerID == id } }
        let periodPicker = SegmentStrip(options: periods.map(\.pickerID), value: Binding(get: { selected.pickerID }, set: { saved = $0; limit = 12 }),
                                        accessibility: { id in item(id).map { QuotaLabel.display($0.label) } ?? id }) { id in
            guard let item = item(id) else { return id }
            let namesClash = periods.contains { $0.pickerID != item.pickerID && $0.periodLabel == item.periodLabel }
            return namesClash ? QuotaLabel.display(item.label) : item.periodLabel
        }
        if visibleGroups.count == 1 {
            periodPicker
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { groupPicker; periodPicker }.fixedSize()
                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        groupPicker
                        ScrollView(.horizontal) { groupPicker }
                    }
                    periodPicker
                }
            }
        }
    }

    private func compact(_ row: SubscriptionWindowRecord, current: Bool, usage: SubscriptionWindowUsage, now: Date) -> some View {
        let label = current ? String(localized: "本窗口") : String(localized: "上一窗口")
        let until = current ? now : row.end
        let crossesYear = row.start.flatMap { start in until.map { !Calendar.current.isDate(start, equalTo: $0, toGranularity: .year) } } ?? false
        func date(_ value: Date?) -> String {
            guard let value else { return String(localized: "未知") }
            return crossesYear ? windowDate(value) : QuotaClock.time(value)
        }
        let value = usage.primary
        let partial = usage.incompleteHistory || row.boundarySource == .firstObservation || value.knownTokenRecords < value.records
        let tokenText = value.tokens.map { (partial ? "≥ " : "") + ShortFormat.tokens($0) } ?? "—"
        let priceFloor = (partial || usage.crossingRecords > 0) && value.pricedRecords == value.records && value.pricedRecords > 0 ? "≥ " : ""
        let flag = row.endedEarly ? String(localized: "提前结束") : row.boundarySource == .firstObservation ? String(localized: "部分周期") : nil
        return HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(label).font(Theme.label.weight(.medium))
                    if let flag { WindowTag(text: flag, tone: Theme.warning) }
                }
                Text(date(row.start) + " — " + (current ? String(localized: "至今") : date(row.end)))
                    .font(Theme.small.monospacedDigit()).foregroundStyle(Theme.muted).lineLimit(1).minimumScaleFactor(0.75)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 2) {
                Text(tokenText + " token").font(Theme.label.weight(.semibold).monospacedDigit())
                if value.compactAmountLabel != "—" {
                    Text(priceFloor + value.compactAmountLabel + (value.pricedRecords > 0 && value.pricedRecords < value.records ? String(localized: " · 部分定价") : ""))
                        .font(Theme.small.monospacedDigit()).foregroundStyle(Theme.muted)
                }
            }
            .fixedSize()
            .help(([value.tokens?.formatted(.number.locale(AppLanguage.locale)) ?? String(localized: "总量未知")] + MoneyDisplay.shared.value(value.money).notes).joined(separator: "\n"))
        }
    }

    private var detailLink: some View {
        Button(action: open) {
            HStack(spacing: 2) {
                Text("详情")
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
            }.font(Theme.small.weight(.medium)).foregroundStyle(Theme.accent).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

extension SubscriptionAmounts {
    var amountLabel: String {
        ([compactAmountLabel] + TariffDefault.notes(in: money)).joined(separator: " · ")
    }

    var compactAmountLabel: String {
        if !money.isEmpty {
            return (pricedRecords < records ? "≥ " : "") + MoneyDisplay.shared.value(money).marked
        }
        let parts = [usd.map { ShortFormat.money($0) }, cny.map { ShortFormat.money($0, currency: "CNY") }].compactMap { $0 }
        return parts.isEmpty ? "—" : (pricedRecords < records ? "≥ " : "") + parts.joined(separator: " / ")
    }
}
