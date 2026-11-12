import SwiftUI
import TokenDogCore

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

func windowDate(_ date: Date?) -> String {
    guard let date else { return "未知" }
    return date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits).hour().minute())
}

struct SubscriptionWindowsView: View {
    @ObservedObject var center: QuotaCenter
    let service: TokenDogService?
    let codexRoot: URL?
    var ledgerRevision = 0
    var initialPlan: SubscriptionPlan?
    var close: (() -> Void)?
    @State private var reload = 0
    @State private var recording = false
    @State private var loading = false
    @State private var codexError: String?
    var body: some View {
        SubscriptionWindowLedgerView(
            history: center.windowHistory, historyError: center.historyError ?? codexError,
            loading: center.demoState == .loading || ((loading || center.historyLoading) && center.windowHistory.isEmpty),
            service: service, isLatest: center.isCurrentObservation, confirmsCurrent: center.confirmsCurrentWindow,
            revision: ledgerRevision + reload, refresh: { reload += 1 }, record: { recording = true }, initialPlan: initialPlan, close: close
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
        .sheet(isPresented: $recording) { OfficialWindowEntry(center: center, plan: initialPlan) }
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
    var initialPlan: SubscriptionPlan?
    var close: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var plan: SubscriptionPlan?
    @State private var cycle: SubscriptionCycle?
    @State private var time = WindowTimeFilter.all
    @State private var historyLimit = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                PageHeading(title: "订阅窗口", subtitle: "额度取自服务读数。API 等价值只统计同期本地用量，具体额度池扣款未确认。")
                Spacer()
                if let record { Button("录入窗口", action: record) }
                if let refresh { Button(action: refresh) { Image(systemName: "arrow.clockwise") }.help("重新读取本地账本") }
                Button(close == nil ? "完成" : "返回额度") { if let close { close() } else { dismiss() } }
            }.padding(20)
            Divider()
            HStack {
                Picker("订阅", selection: $plan) {
                    Text("全部订阅").tag(Optional<SubscriptionPlan>.none)
                    ForEach(SubscriptionPlan.allCases.filter { p in p == plan || history.contains { $0.plan == p } }, id: \.self) {
                        Text($0.windowTitle).tag(Optional($0))
                    }
                }.fixedSize()
                Picker("周期", selection: $cycle) {
                    Text("全部周期").tag(Optional<SubscriptionCycle>.none)
                    ForEach(SubscriptionCycle.allCases, id: \.self) { Text($0.windowTitle).tag(Optional($0)) }
                }.fixedSize()
                Spacer()
                SegmentStrip(options: WindowTimeFilter.allCases, value: $time) { $0.rawValue }
            }.padding(.horizontal, 20).padding(.vertical, 10)
            Divider()
            if let historyError {
                Label(historyError, systemImage: "exclamationmark.triangle")
                    .font(Theme.small).foregroundStyle(Theme.warning).padding(.horizontal)
            }
            if loading {
                ProgressView("正在读取窗口…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                TimelineView(.periodic(from: .now, by: 60)) { clock in
                    report(at: max(clock.date, .now))
                }
            }
        }.background(Theme.background).foregroundStyle(Theme.ink).tint(Theme.accent)
            .frame(minWidth: close == nil ? 800 : nil, minHeight: 470)
            .onAppear { plan = initialPlan }
            .onChange(of: plan) { historyLimit = 8 }
            .onChange(of: cycle) { historyLimit = 8 }
            .onChange(of: time) { historyLimit = 8 }
    }

    @ViewBuilder private func report(at now: Date) -> some View {
        let windows = Self.presentationRows(history).filter {
            (plan == nil || $0.plan == plan) && (cycle == nil || $0.displayCycle == cycle)
        }
        let groups = Dictionary(grouping: windows) { timeFilter($0, at: now) }
        let sections = [WindowTimeFilter.current, .history, .undated].filter {
            (time == .all || $0 == time) && groups[$0]?.isEmpty == false
        }
        if sections.isEmpty {
            ContentUnavailableView {
                Label(history.isEmpty ? "尚无订阅窗口" : "没有符合条件的窗口", systemImage: "calendar")
            } description: {
                Text(history.isEmpty ? "读取服务额度或录入官网显示的窗口后即可查看。" : "可以切换订阅、周期或时间范围。")
            } actions: {
                if !history.isEmpty { Button("清除筛选") { plan = nil; cycle = nil; time = .all } }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let scopes = accountLabels()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(sections, id: \.self) { section in
                        let rows = groups[section] ?? []
                        let limit = section == .history ? historyLimit : rows.count
                        Section {
                            let byPlan = Dictionary(grouping: rows.prefix(limit), by: \.plan)
                            ForEach(SubscriptionPlan.allCases.filter { byPlan[$0] != nil }, id: \.self) { plan in
                                Section {
                                    ForEach(byPlan[plan] ?? []) { row in
                                        WindowSummaryRow(row: row, account: scopes[row.plan]?[row.scope],
                                                         service: service, revision: revision)
                                    }
                                } header: {
                                    HStack(spacing: 6) {
                                        ProviderTile(key: plan.tileKey)
                                        Text(plan.windowTitle).font(Theme.heading)
                                    }.padding(.top, 3)
                                }
                                .id(section.rawValue + "-" + plan.rawValue)
                            }
                            if rows.count > limit {
                                Button("更多过去窗口（还有 \(rows.count - limit) 个）") { historyLimit += 8 }
                            }
                        } header: {
                            Text(section == .current ? "当前窗口" : section == .history ? "过去窗口" : "周期待确认")
                                .font(Theme.heading).padding(.top, 8)
                        }
                    }
                }.padding(.horizontal, 20).padding(.bottom, 16)
            }
        }
    }

    /// Each unidentified Codex RPC reading is archived separately. Present the last reading for
    /// a period, without merging balances or borrowing account data from another reading.
    static func presentationRows(_ records: [SubscriptionWindowRecord]) -> [SubscriptionWindowRecord] {
        struct Period: Hashable {
            let scope: String, key: String
            let plan: SubscriptionPlan, pool: SubscriptionPool, cycle: SubscriptionCycle
            let end: Date?
        }
        var seen = Set<Period>()
        let latest = records.sorted { ($0.latest.observedAt, $0.id) > ($1.latest.observedAt, $1.id) }
        return latest.filter { row in
            guard !row.isOutsideWindow, !row.isSupersededForecast else { return false }
            return seen.insert(Period(scope: row.scope, key: row.windowKey, plan: row.plan, pool: row.pool,
                                      cycle: row.displayCycle, end: row.end)).inserted
        }.sorted { ($0.end ?? $0.latest.observedAt, $0.id) > ($1.end ?? $1.latest.observedAt, $1.id) }
    }

    func timeFilter(_ row: SubscriptionWindowRecord, at now: Date) -> WindowTimeFilter {
        let category = WindowTimeFilter.classify(row, now: now)
        if row.isSupersededForecast || row.isOutsideWindow { return category }
        guard isLatest(row), category != .history else { return .history }
        if confirmsCurrent(row), (row.start ?? .distantPast) <= now { return .current }
        return category
    }

    private func accountLabels() -> [SubscriptionPlan: [String: String]] {
        Dictionary(grouping: history, by: \.plan).mapValues { rows in
            let scopes = Set(rows.map(\.scope)).sorted()
            guard scopes.count > 1 else { return [:] }
            return Dictionary(uniqueKeysWithValues: scopes.enumerated().map { index, scope in
                if scope.hasPrefix("local-unverified:") { return (scope, "本地来源") }
                if scope.hasPrefix("rpc-unverified:") { return (scope, "账户接口") }
                return (scope, "连接 \(index + 1)")
            })
        }
    }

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
