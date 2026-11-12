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
        if record.isSupersededForecast || record.isOutsideWindow { return .undated }
        return classify(start: record.start, end: record.end, now: now)
    }
}

func windowDate(_ date: Date?) -> String {
    guard let date else { return "未知" }
    return date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute())
}

extension SubscriptionPlan {
    var tileKey: String {
        switch self {
        case .chatGPT: "codex"
        case .factory: "factory"
        case .devin: "devin"
        case .cursorLegacy, .xSubscription: "cursor"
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
        case .glmDomestic: "GLM 国内 Coding Plan"
        case .glmStart: "GLM 国内 Start Plan"
        case .glmInternational: "GLM 国际 Coding Plan"
        case .chatGPT: "Codex / ChatGPT"
        case .factory: "Factory Droid"
        case .devin: "Devin"
        case .cursorLegacy: "旧版 Cursor"
        case .xSubscription: "The X Subscription"
        }
    }
}

extension SubscriptionCycle {
    var windowTitle: String {
        switch self {
        case .fiveHours: "5 小时"
        case .sixHours: "6 小时"
        case .daily: "每日"
        case .weekly: "每周"
        case .monthly: "每月"
        case .reported: "其他已报告周期"
        case .unknown: "未知周期"
        }
    }
}

private extension SubscriptionWindowSample {
    var pickerID: String { pool.rawValue + "/" + windowKey }
}

struct ScopedWindowUsage: View {
    @ObservedObject private var moneyDisplay = MoneyDisplay.shared
    let plan: SubscriptionPlan
    let scope: String
    let samples: [SubscriptionWindowSample]
    let history: [SubscriptionWindowRecord]
    let service: TokenDogService?
    let cache: WindowUsageCache
    let revision: Int
    let reload: Int
    let detail: Bool
    let open: () -> Void
    @AppStorage private var saved: String
    @State private var limit = 12
    @State private var amounts: [DateInterval: SubscriptionWindowUsage] = [:]
    @State private var error = false

    init(plan: SubscriptionPlan, scope: String, samples: [SubscriptionWindowSample], history: [SubscriptionWindowRecord],
         service: TokenDogService?, cache: WindowUsageCache, revision: Int, reload: Int, detail: Bool, open: @escaping () -> Void) {
        self.plan = plan
        self.scope = scope
        self.samples = samples
        self.history = history
        self.service = service
        self.cache = cache
        self.revision = revision
        self.reload = reload
        self.detail = detail
        self.open = open
        _saved = AppStorage(wrappedValue: "", "quota.window." + plan.rawValue + "." + scope, store: DemoMode.defaults)
    }

    private struct Request: Equatable {
        let keys: [WindowUsageCache.Key]
        let revision: Int
        let reload: Int
        let service: ObjectIdentifier?
    }
    var body: some View {
        let options = samples.filter { $0.cycle != .unknown && $0.pool != .prepaid }
        if let option = options.first(where: { $0.pickerID == saved }) ?? options.first(where: { $0.cycle == .weekly }) ?? options.first {
            let rows = history.filter { $0.plan == plan && $0.pool == option.pool && $0.scope == scope && $0.windowKey == option.windowKey && ($0.cycle == option.cycle || $0.latest.durationMinutes == option.durationMinutes && option.durationMinutes != nil) && !$0.isSupersededForecast && !$0.isOutsideWindow }
                .sorted { $0.latest.observedAt > $1.latest.observedAt }
            let now = Date.now
            let current = rows.first { WindowTimeFilter.classify($0, now: now) == .current || ($0.end == nil && $0.latest.observedAt == option.observedAt) }
            let past = rows.filter { WindowTimeFilter.classify($0, now: now) == .history }
            let visible = (current.map { [$0] } ?? []) + past.prefix(detail ? max(0,limit - (current == nil ? 0 : 1)) : 1)
            let keys = visible.compactMap { row in row.interval.map { WindowUsageCache.Key(plan: plan, pool: option.pool, interval: $0) } }
            VStack(alignment: .leading, spacing: 6) {
                if options.count > 1 {
                    let picker = Picker("窗口类型", selection: Binding(get: { option.pickerID }, set: { saved = $0; limit = 12 })) {
                        ForEach(options, id: \.pickerID) { item in Text(item.label).tag(item.pickerID) }
                    }.labelsHidden().pickerStyle(.segmented)
                    ViewThatFits(in: .horizontal) {
                        picker.fixedSize()
                        ScrollView(.horizontal) { picker.fixedSize() }.scrollIndicators(.automatic)
                    }
                }
                if detail {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(visible) { row in
                                WindowSummaryRow(row: row, account: current?.id == row.id ? "本窗口" : "历史窗口",
                                                 usage: row.interval.flatMap { amounts[$0] }, failed: error)
                            }
                            if rows.count > visible.count && past.count > visible.filter({ $0.end ?? .distantFuture <= now }).count {
                                Button("更多") { limit += 12 }
                            }
                        }
                    }
                } else {
                    if [.chatGPT,.devin,.cursorLegacy,.xSubscription,.factory].contains(plan) {
                        Text("同期本地用量").font(Theme.small).foregroundStyle(Theme.muted).help("本地记录尚未确认实际扣款去向。")
                    }
                    compact(current, label: "本窗口")
                    compact(past.first, label: "上一窗口")
                    Button("详情", action: open).buttonStyle(.link)
                }
                if error { Text("同期用量读取失败").foregroundStyle(Theme.warning) }
            }
            .task(id: Request(keys: keys, revision: revision, reload: reload, service: service.map(ObjectIdentifier.init))) {
                amounts = [:]
                error = false
                guard let service else { return }
                do { amounts = try await cache.load(keys, service: service, revision: revision, reload: reload) }
                catch { if !Task.isCancelled { self.error = true } }
            }
        } else if detail {
            ContentUnavailableView("尚无可见的周期窗口", systemImage: "calendar")
        }
    }

    @ViewBuilder private func compact(_ row: SubscriptionWindowRecord?, label: String) -> some View {
        if let row {
            let usage = row.interval.flatMap { amounts[$0] }
            VStack(alignment: .leading, spacing: 2) {
                Text(label + " · " + windowDate(row.start) + " — " + (label == "本窗口" ? "至今" : windowDate(row.end)))
                    .font(Theme.small).foregroundStyle(Theme.muted)
                if let usage {
                    let value = usage.primary
                    if value.records == 0 { Text("本地无记录").font(Theme.label) }
                    else {
                        let partial = usage.incompleteHistory || row.boundarySource == .firstObservation || value.knownTokenRecords < value.records
                        let tokenText = value.tokens.map { (partial ? "≥ " : "") + ShortFormat.tokens($0) } ?? "—"
                        let priceFloor = (partial || usage.crossingRecords > 0) && value.pricedRecords == value.records && value.pricedRecords > 0 ? "≥ " : ""
                        Text(tokenText + " token · " + priceFloor + value.amountLabel + (value.pricedRecords > 0 && value.pricedRecords < value.records ? " · 部分定价" : ""))
                            .font(Theme.label).help(([value.tokens?.formatted() ?? "总量未知"] + MoneyDisplay.shared.value(value.money).notes).joined(separator: "\n"))
                    }
                    if row.endedEarly || row.boundarySource == .firstObservation {
                        Text(row.endedEarly ? "提前结束" : "部分周期").font(Theme.small)
                    }
                } else { Text(row.interval == nil ? "窗口边界待确认" : "—").font(Theme.label) }
            }
        } else {
            Text("未读到" + label).font(Theme.small).foregroundStyle(Theme.muted)
        }
    }
}

extension SubscriptionAmounts {
    var amountLabel: String {
        if !money.isEmpty { return (pricedRecords < records ? "≥ " : "") + MoneyDisplay.shared.value(money).marked }
        let parts = [usd.map { ShortFormat.money($0) }, cny.map { ShortFormat.money($0, currency: "CNY") }].compactMap { $0 }
        return parts.isEmpty ? "—" : (pricedRecords < records ? "≥ " : "") + parts.joined(separator: " / ")
    }
}
