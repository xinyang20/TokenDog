import SwiftUI
import TokenDogCore

private struct SubscriptionUsageCard: View {
    let value: SubscriptionWindowUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Card {
                VStack(alignment: .leading, spacing: 12) {
                    SectionHeading(title: "同渠道同期活动", detail: value.note)
                    Text("这些记录未按该窗口的模型、MCP 或请求计量规则归属。").font(Theme.label).foregroundStyle(Theme.ink)
                    if value.status == .noObservations {
                        Text("本地账本没有此时段的相关记录。").font(Theme.label).foregroundStyle(Theme.muted)
                    } else if value.status == .unattributable {
                        Text("同期有本地活动，当前额度池的用量仍未知。").font(Theme.label).foregroundStyle(Theme.muted)
                    }
                    Text("账户级扣费归属未知。").font(Theme.small).foregroundStyle(Theme.muted)
                    amountGrid(value.confirmed)
                    if value.untimedRecords > 0 {
                        Label("另有 \(value.untimedRecords) 条记录缺少时间，无法归入此窗口。", systemImage: "clock.badge.questionmark")
                            .font(Theme.small).foregroundStyle(Theme.warning)
                    }
                }
            }
            if value.unattributed.records > 0 {
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeading(title: "渠道归属未确认", detail: "这些同期活动未计入上方的渠道统计。")
                        amountGrid(value.unattributed)
                    }
                }
            }
        }
    }

    private func amountGrid(_ amounts: SubscriptionAmounts) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
            GridRow {
                metric("记录内 token", amounts.tokens.map { $0.formatted() } ?? "未知")
                metric("API 等价值", Self.money(amounts))
            }
            GridRow {
                metric("token 有效记录", "\(amounts.knownTokenRecords.formatted()) / \(amounts.records.formatted())")
                metric("计价覆盖率", Self.coverage(amounts))
            }
            GridRow {
                metric(
                    "已识别请求",
                    amounts.requests.map { $0.formatted() }
                        ?? (amounts.knownRequests > 0 ? "至少 " + amounts.knownRequests.formatted() : "未知"))
                metric("缺请求数的记录", amounts.unknownRequestRecords.formatted())
            }
        }
    }

    private func metric(_ key: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(key).font(Theme.small).foregroundStyle(Theme.muted)
            Text(text).font(Theme.label.weight(.semibold)).monospacedDigit().textSelection(.enabled)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    static func money(_ amounts: SubscriptionAmounts) -> String {
        let costs = [amounts.usd.map { ShortFormat.money($0) }, amounts.cny.map { ShortFormat.money($0, currency: "CNY") }]
            .compactMap { $0 }
        return costs.isEmpty ? "未知" : costs.joined(separator: " / ")
    }

    static func coverage(_ amounts: SubscriptionAmounts) -> String {
        guard let ratio = amounts.priceCoverage else { return "未知" }
        return ratio.formatted(.percent.precision(.fractionLength(0...1))) + " · " + amounts.pricedTokens.formatted()
            + " token 已计价"
    }
}

enum WindowTimeFilter: String, CaseIterable {
    case all = "全部"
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

private func windowDate(_ date: Date?) -> String {
    guard let date else { return "未知" }
    return date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute())
}

private struct WindowValueRow: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).foregroundStyle(Theme.muted)
            Spacer()
            Text(value).multilineTextAlignment(.trailing).textSelection(.enabled)
        }.font(Theme.label)
    }
}

private enum UsageReadState {
    case loading
    case ready(SubscriptionWindowUsage)
    case unavailable, failed
}

private struct WindowUsageDetail: View {
    let service: TokenDogService?
    let plan: SubscriptionPlan
    let pool: SubscriptionPool
    let interval: DateInterval?
    let revision: Int
    @State private var state = UsageReadState.loading
    @State private var retry = 0

    var body: some View {
        Group {
            if let interval {
                switch state {
                case .loading: ProgressView("查询此窗口的本地用量…")
                case .ready(let result): SubscriptionUsageCard(value: result)
                case .unavailable: unavailable("本地账本尚未打开", "关闭此页后可在主窗口重试。")
                case .failed:
                    Card {
                        HStack {
                            SectionHeading(title: "未能读取窗口内用量", detail: "请检查本地数据库后重试。")
                            Spacer()
                            Button("重试") { retry += 1 }
                        }
                    }
                }
                Color.clear.frame(height: 0).task(id: [revision, retry]) { await load(interval) }
            } else {
                unavailable("此窗口的本地用量未知", "服务需要提供可确定的起止时间，才能按区间归集 token 和 API 等价值。")
            }
        }
    }

    private func unavailable(_ title: String, _ detail: String) -> some View {
        Card { SectionHeading(title: title, detail: detail).frame(maxWidth: .infinity, alignment: .leading) }
    }

    private func load(_ interval: DateInterval) async {
        guard let service else {
            state = .unavailable
            return
        }
        state = .loading
        do {
            let result = try await service.subscriptionUsage(plan: plan, pool: pool, interval: interval)
            if !Task.isCancelled { state = .ready(result) }
        } catch { if !Task.isCancelled { state = .failed } }
    }
}

struct SubscriptionWindowsView: View {
    @ObservedObject var center: QuotaCenter
    let service: TokenDogService?
    let codexRoot: URL?
    var ledgerRevision = 0
    @State private var reload = 0
    @State private var recording = false
    @State private var loading = false
    @State private var codexError: String?
    var body: some View {
        SubscriptionWindowLedgerView(
            history: center.windowHistory, historyError: center.historyError ?? codexError,
            loading: center.demoState == .loading || ((loading || center.historyLoading) && center.windowHistory.isEmpty),
            service: service, isLatest: center.isCurrentObservation, confirmsCurrent: center.confirmsCurrentWindow,
            revision: ledgerRevision + reload, refresh: { reload += 1 }, record: { recording = true }
        )
        .task(id: HistoryRequest(root: codexRoot, revision: ledgerRevision + reload)) {
            center.activateCodexRoot(codexRoot)
            center.loadWindowHistory()
            codexError = nil
            guard let codexRoot, let service else {
                loading = false
                return
            }
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                let samples = try await service.codexQuotaHistory(sourceRoot: codexRoot)
                if !Task.isCancelled { center.includeCodexHistory(samples, sourceRoot: codexRoot) }
            } catch {
                if !Task.isCancelled { codexError = "Codex 窗口历史暂时不可读。请检查本地账本后重新载入。" }
            }
        }
        .sheet(isPresented: $recording) { OfficialWindowEntry(center: center) }
    }
    private struct HistoryRequest: Equatable {
        let root: URL?
        let revision: Int
    }
}

struct SubscriptionWindowLedgerView: View {
    let history: [SubscriptionWindowRecord]
    let historyError: String?
    let loading: Bool
    let service: TokenDogService?
    var isLatest: (SubscriptionWindowRecord) -> Bool = { _ in true }
    var confirmsCurrent: (SubscriptionWindowRecord) -> Bool = { _ in false }
    var revision = 0
    var refresh: (() -> Void)?
    var record: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var plan: SubscriptionPlan?
    @State private var cycle: SubscriptionCycle?
    @State private var time = WindowTimeFilter.all
    @State private var selected: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                PageHeading(title: "订阅窗口账本", subtitle: "按实际服务窗口查看官方额度、同期 token 与 API 等价值。")
                Spacer()
                if let record {
                    Button(action: record) { Label("录入官方观测", systemImage: "plus") }.buttonStyle(.borderedProminent)
                }
                if let refresh {
                    Button {
                        refresh()
                    } label: {
                        Label("重新载入", systemImage: "arrow.clockwise")
                    }
                }
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(20)
            Divider()
            TimelineView(.periodic(from: .now, by: 60)) { clock in
                let rows = filtered(at: max(clock.date, .now))
                VStack(spacing: 0) {
                    filters.padding(.horizontal, 20).padding(.vertical, 11)
                    Divider()
                    if let historyError {
                        Label(historyError, systemImage: "exclamationmark.triangle")
                            .font(Theme.small).foregroundStyle(Theme.warning).padding(8)
                    }
                    if loading {
                        ProgressView("正在读取订阅窗口…").frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if rows.isEmpty {
                        ContentUnavailableView {
                            Label(
                                historyError != nil && history.isEmpty
                                    ? "历史记录暂时不可读" : history.isEmpty ? "尚无订阅窗口观测" : "没有符合条件的窗口",
                                systemImage: "calendar.badge.clock")
                        } description: {
                            Text(
                                historyError != nil && history.isEmpty
                                    ? "请检查应用支持目录的权限和磁盘空间。"
                                    : history.isEmpty
                                        ? "连接服务、读取 Codex 会话或录入 Cursor 页面快照后，此处会按窗口保存记录。" : "更改订阅、周期或时间筛选可以查看其他窗口。")
                        } actions: {
                            if !history.isEmpty {
                                Button("清除筛选") {
                                    plan = nil
                                    cycle = nil
                                    time = .all
                                }
                            }
                        }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        HStack(spacing: 0) {
                            windowList(rows, at: clock.date)
                            Divider()
                            if let row = rows.first(where: { $0.id == selected }) ?? rows.first {
                                ScrollView { detail(row).padding(16).frame(maxWidth: .infinity, alignment: .leading) }
                            }
                        }.frame(maxHeight: .infinity)
                    }
                }
            }
        }.background(Theme.background).foregroundStyle(Theme.ink).tint(Theme.accent)
            .frame(minWidth: 820, idealWidth: 940, minHeight: 530, idealHeight: 690)
    }

    private var filters: some View {
        HStack(spacing: 14) {
            Picker("订阅", selection: $plan) {
                Text("全部订阅").tag(Optional<SubscriptionPlan>.none)
                ForEach(SubscriptionPlan.allCases, id: \.self) { option in Text(option.windowTitle).tag(Optional(option)) }
            }.fixedSize()
            Picker("周期", selection: $cycle) {
                Text("全部周期").tag(Optional<SubscriptionCycle>.none)
                ForEach(SubscriptionCycle.allCases, id: \.self) { option in Text(option.windowTitle).tag(Optional(option)) }
            }.fixedSize()
            Spacer()
            SegmentStrip(options: WindowTimeFilter.allCases, value: $time) { $0.rawValue }
        }
    }

    private func filtered(at now: Date) -> [SubscriptionWindowRecord] {
        history.filter { row in
            (plan == nil || plan == row.plan) && (cycle == nil || cycle == row.cycle)
                && (time == .all || time == timeFilter(row, at: now))
        }.sorted { a, b in
            if a.latest.observedAt != b.latest.observedAt { return a.latest.observedAt > b.latest.observedAt }
            return a.id < b.id
        }
    }
    func timeFilter(_ row: SubscriptionWindowRecord, at now: Date) -> WindowTimeFilter {
        let category = WindowTimeFilter.classify(row, now: now)
        if row.isSupersededForecast || row.isOutsideWindow { return category }
        guard isLatest(row), category != .history else { return .history }
        if confirmsCurrent(row), (row.start ?? .distantPast) <= now { return .current }
        return category
    }

    private func windowList(_ rows: [SubscriptionWindowRecord], at now: Date) -> some View {
        let effective = rows.first(where: { $0.id == selected })?.id ?? rows.first?.id
        let scopes = accountLabels()
        return List(selection: Binding(get: { effective }, set: { selected = $0 })) {
            ForEach(rows, id: \.id) { row in
                VStack(alignment: .leading, spacing: 5) {
                    Text([row.plan.windowTitle, scopes[row.plan]?[row.scope]].compactMap { $0 }.joined(separator: " · "))
                        .font(Theme.small)
                    Text(row.label).font(Theme.label.weight(.semibold))
                    Text(
                        timeFilter(row, at: now).rawValue + " · "
                            + windowDate(row.end ?? row.latest.observedAt)
                    )
                    .font(Theme.small).lineLimit(2)
                }.padding(.vertical, 4)
                    .foregroundStyle(row.id == effective ? Color(nsColor: .alternateSelectedControlTextColor) : Theme.ink)
                    .tag(row.id)
            }
        }.listStyle(.sidebar).frame(minWidth: 205, idealWidth: 235, maxWidth: 250)
    }

    private func detail(_ row: SubscriptionWindowRecord) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionHeading(
                    title: row.label,
                    detail: [row.plan.windowTitle, accountLabels()[row.plan]?[row.scope], row.cycle.windowTitle].compactMap {
                        $0
                    }.joined(separator: " · "))
                Spacer()
                Text("已保留 \(row.observationCount) 次观测").font(Theme.small).foregroundStyle(Theme.muted)
            }
            Card {
                VStack(alignment: .leading, spacing: 9) {
                    SectionHeading(
                        title: "官方额度观测", detail: row.latest.origin.label + " · " + windowDate(row.latest.observedAt))
                    if let percent = row.latest.percentUsed {
                        HStack {
                            Text(NumberDisplay.shared.quotaLabel)
                            Spacer()
                            Text(NumberDisplay.shared.quotaPercent(percent).formatted(.number.precision(.significantDigits(1...8))) + "%").fontWeight(.semibold)
                        }
                        ProgressView(value: max(0, min(100, NumberDisplay.shared.quotaPercent(percent))), total: 100).tint(Theme.accent)
                    } else {
                        WindowValueRow(label: NumberDisplay.shared.quotaLabel, value: "未知")
                    }
                    WindowValueRow(
                        label: "绝对上限",
                        value: amount(
                            row.resolvedCap,
                            formula: row.latest.used != nil && row.latest.remaining != nil
                                ? "已用量 + 剩余额度" : row.latest.used != nil ? "已用量 ÷ 已用比例" : "剩余额度 ÷ 剩余比例"))
                    WindowValueRow(
                        label: "已用额度",
                        value: amount(
                            row.resolvedUsed, formula: row.latest.remaining != nil ? "上限 − 剩余额度" : "上限 × 已用比例"))
                    WindowValueRow(
                        label: "剩余额度",
                        value: amount(
                            row.resolvedRemaining, formula: row.latest.used != nil ? "上限 − 已用量" : "上限 × 剩余比例"))
                    if let source = row.capSample, source.observedAt != row.latest.observedAt,
                        row.resolvedCap?.isDerived == false, source.unit == row.resolvedCap?.unit
                    {
                        Text("绝对上限来自同一窗口的 " + windowDate(source.observedAt) + " 观测。")
                            .font(Theme.small).foregroundStyle(Theme.muted)
                    }
                    Divider()
                    WindowValueRow(label: "窗口起始", value: windowDate(row.start))
                    WindowValueRow(label: "下次重置 / 窗口结束", value: windowDate(row.end))
                    if row.observationCount > 1 { WindowValueRow(label: "首次观测", value: windowDate(row.first.observedAt)) }
                    Text(row.boundarySource.label).font(Theme.small).foregroundStyle(Theme.muted)
                }
            }
            if row.isSupersededForecast || row.isOutsideWindow {
                Card {
                    SectionHeading(
                        title: "此观测未归集本地用量",
                        detail: row.isSupersededForecast
                            ? "服务后续修正了重置时间，按更新后的窗口核对。"
                            : "观测时间落在所报告的窗口之外，已保留页面数值。")
                }
            } else {
                WindowUsageDetail(
                    service: service, plan: row.plan, pool: row.pool, interval: row.interval, revision: revision
                )
                .id(row.id)
            }
        }
    }

    private func accountLabels() -> [SubscriptionPlan: [String: String]] {
        Dictionary(grouping: history, by: \.plan).mapValues { rows in
            let scopes = Set(rows.map(\.scope)).sorted()
            guard scopes.count > 1 else { return [:] }
            return Dictionary(uniqueKeysWithValues: scopes.enumerated().map { ($1, "账户范围 \($0 + 1)") })
        }
    }

    private func amount(_ amount: SubscriptionAmount?, formula: String) -> String {
        guard let amount else { return "未提供" }
        return amount.value.formatted(.number.precision(.significantDigits(1...12))) + " " + amount.unit
            + (amount.isDerived ? "（推算 · " + formula + "）" : "")
    }
}

extension SubscriptionPlan {
    var windowTitle: String {
        switch self {
        case .deepSeekAPI: "DeepSeek API"
        case .openCodeGo: "OpenCode Go"
        case .glmDomestic: "GLM 国内 Coding Plan"
        case .glmStart: "GLM 国内 Start Plan"
        case .glmInternational: "GLM 国际 Coding Plan"
        case .chatGPT: "Codex / ChatGPT"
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
        case .daily: "每日"
        case .weekly: "每周"
        case .monthly: "每月"
        case .reported: "其他已报告周期"
        case .unknown: "未知周期"
        }
    }
}
