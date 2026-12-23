import SwiftUI
import TokenDogCore

struct QuotaDisplayLine: Identifiable {
    let id: String
    var label: String
    var usedPercent: Double?
    var value: String
    let reset: Date?
    let observedAt: Date
    var retained = false
    var reading: Reading?
    var menuRowKey: [String] = []
    var menuReadingSource: String?
    var forecastSample: SubscriptionWindowSample?

    enum Reading {
        case codex(CodexQuotaWindow)
        case credits
        case window(SubscriptionWindowSample)
        case metric(QuotaMetric)
    }
}

extension QuotaCenter {
    nonisolated static func title(for key: String) -> String {
        if let provider = QuotaProvider(rawValue: key) { return provider.label }
        return ["antigravity": "Antigravity", "googleCredits": "Google AI credits", "codex": "Codex", "cursor": "Cursor", "claude": "Claude"][key] ?? key.capitalized
    }

    func isUnconfiguredProvider(_ key: String) -> Bool {
        guard let provider = QuotaProvider(rawValue: key) else { return false }
        return !enabled.contains(provider) && !hasStoredConfiguration(provider)
            && displayedSnapshot(key) == nil && displayedIssue(key) == nil
    }

    func lines(for key: String, now: Date = .now) -> [QuotaDisplayLine] {
        displayLines(for: key, now: now, forMenu: false)
    }

    private func displayLines(for key: String, now: Date, forMenu: Bool) -> [QuotaDisplayLine] {
        if key == "codex" {
            let scope = menuQuotaScope(for: key)
            var lines = codexWindows.map { window in
                let percent = window.currentPercent(at: now)
                return QuotaDisplayLine(id: "\(window.limitID)/\(window.slot)", label: window.displayName,
                    usedPercent: percent, value: window.hasReset(at: now) ? String(localized: "已重置，等待新数据") : percent.map(Self.percentText) ?? String(localized: "未知"),
                    reset: window.resetsAt, observedAt: window.observedAt, reading: forMenu ? .codex(window) : nil,
                    forecastSample: scope.flatMap { SubscriptionWindowSample.codex(window, scope: $0) })
            }
            if let liveCodex, let credits = liveCodex.credits {
                let value = credits.balance.map { CreditText.amount($0) } ?? "∞"
                lines.append(QuotaDisplayLine(id: "codexCredits", label: "Credits", value: value,
                    reset: nil, observedAt: liveCodex.snapshot.observedAt, reading: .credits))
            }
            return lines
        }
        guard let snap = displayedSnapshot(key) else { return [] }
        let scope = menuQuotaScope(for: key)
        let windowRows = scope.map { currentWindowSamples(for: key, scope: $0) } ?? []
        var occurrences: [String: Int] = [:]
        var lines = snap.metrics.map { item in
            let series = "\(key)/metric/\(item.unit)/\(item.label)"
            let index = occurrences[series, default: 0]
            occurrences[series] = index + 1
            return QuotaDisplayLine(id: "\(series)/\(index)", label: item.label, usedPercent: item.unit == "%" ? item.value : nil,
                value: item.unit == "%" ? Self.percentText(item.value) : "\(item.value.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(2)))) \(item.unit)",
                reset: item.reset, observedAt: snap.observedAt, reading: forMenu ? .metric(item) : nil,
                forecastSample: windowRows.first { item.unit == "%" && $0.label == item.label && $0.resetsAt == item.reset && $0.percentUsed == item.value })
        }
        let samples = snap.windowSamples ?? []
        let matches = Self.matchingMetrics(in: snap, windows: samples, allowMissingReset: forMenu)
        for (sampleIndex, sample) in samples.enumerated() {
            let metric: (String, SubscriptionAmount)?
            if let cap = sample.resolvedCap, !cap.isDerived { metric = (String(localized: "上限"), cap) }
            else if let used = sample.resolvedUsed, !used.isDerived { metric = (String(localized: "已用"), used) }
            else if let left = sample.resolvedRemaining, !left.isDerived { metric = (String(localized: "剩余"), left) }
            else { metric = nil }
            let quantity = metric.map { $0.0 + " " + $0.1.value.formatted(.number.locale(AppLanguage.locale)) + " " + $0.1.unit }
            let match = matches[sampleIndex]
            let matched = match.map { lines[$0] }
            let reset = forMenu ? sample.resetsAt ?? matched?.reset : sample.resetsAt
            let percent = forMenu ? sample.percentUsed.map(Self.percentText) : matched?.value
            guard sample.plan == .factory || percent != nil || quantity != nil || (forMenu && reset != nil) else { continue }
            let parts = [percent, quantity].compactMap { $0 }
            let value = parts.isEmpty ? String(localized: "未知") : parts.joined(separator: " · ")
            let line = QuotaDisplayLine(id: "\(sample.plan.rawValue)/\(sample.pool.rawValue)/\(sample.windowKey)", label: sample.label,
                usedPercent: sample.percentUsed, value: value, reset: reset, observedAt: sample.observedAt,
                reading: forMenu ? .window(sample) : nil,
                forecastSample: scope.flatMap { active in
                    guard sample.scope.isEmpty || sample.scope == active else { return nil }
                    return sample.scopedForHistory(active, origin: sample.origin)
                })
            if let match { lines[match] = line } else { lines.append(line) }
        }
        return lines.map { line in
            guard let reset = line.reset, reset <= now else { return line }
            var expired = line
            expired.usedPercent = nil
            expired.value = String(localized: "已重置，等待新数据")
            return expired
        }
    }
    private static func matchingMetrics(in snapshot: QuotaSnapshot, windows: [SubscriptionWindowSample],
                                        allowMissingReset: Bool) -> [Int: Int] {
        var matches = [Int: Int]()
        var used = Set<Int>()
        var incomplete = [(window: Int, metric: Int)]()
        for (windowIndex, window) in windows.enumerated() {
            for (metricIndex, metric) in snapshot.metrics.enumerated() where !used.contains(metricIndex) {
                guard metric.unit == "%", metric.label == window.label, metric.value == window.percentUsed else { continue }
                if metric.reset == window.resetsAt {
                    matches[windowIndex] = metricIndex
                    used.insert(metricIndex)
                    break
                }
                if allowMissingReset, window.observedAt == snapshot.observedAt, metric.reset == nil || window.resetsAt == nil {
                    incomplete.append((windowIndex, metricIndex))
                }
            }
        }
        guard !incomplete.isEmpty else { return matches }
        // Match a missing boundary only after exact pairs are reserved, and only one-to-one.
        let remaining = incomplete.filter { matches[$0.window] == nil && !used.contains($0.metric) }
        let byWindow = Dictionary(grouping: remaining, by: { $0.window })
        let byMetric = Dictionary(grouping: remaining, by: { $0.metric })
        for pair in remaining where byWindow[pair.window]?.count == 1 && byMetric[pair.metric]?.count == 1 {
            matches[pair.window] = pair.metric
        }
        return matches
    }

    static func percentText(_ value: Double) -> String {
        NumberDisplay.shared.quotaPercent(value).formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(0...2))) + "%"
    }
    func visibleLines(for key: String, now: Date = .now) -> [QuotaDisplayLine] {
        guard isVisible(key) else { return [] }
        return lines(for: key, now: now).filter { isVisible(key, line: $0.id) }
    }
    func visibleWindowSamples(for key: String, scope: String) -> [SubscriptionWindowSample] {
        let visible = visibleLines(for: key)
        return currentWindowSamples(for: key, scope: scope).filter { sample in
            sample.cycle != .unknown && sample.pool != .prepaid && visible.contains { line in
                line.id == sample.windowKey || line.id == [sample.plan.rawValue, sample.pool.rawValue, sample.windowKey].joined(separator: "/")
                    || (line.id.contains("/metric/") && line.label == sample.label)
            }
        }
    }
    func menuVisibleLines(for key: String, now: Date) -> [QuotaDisplayLine] {
        guard isVisible(key) else { return [] }
        return displayLines(for: key, now: now, forMenu: true).filter { isVisible(key, line: $0.id) }
    }
    var favorites: [QuotaDisplayLine] {
        favoriteLines(at: .now)
    }
    func favoriteLines(at now: Date, forMenu: Bool = false) -> [QuotaDisplayLine] {
        let keys = pinned.isEmpty ? Self.providerKeys : [pinned]
        let groups = keys.map { key -> [QuotaDisplayLine] in
            let scope = forMenu ? menuQuotaScope(for: key) : nil
            guard !forMenu || scope != nil else { return [] }
            let retained = forMenu ? menuRetainsFailedReading(for: key) : displayedIssue(key) != nil
            let lines = forMenu ? menuVisibleLines(for: key, now: now) : visibleLines(for: key, now: now)
            return lines.compactMap { line in
                if forMenu, case .window(let window) = line.reading,
                   !window.scope.isEmpty, window.scope != scope { return nil }
                return favoriteLine(line, key: key, scope: scope, retained: retained)
            }
        }
        // With automatic selection, give each visible subscription a place before its second meter.
        let first = groups.compactMap(\.first)
        return first + groups.flatMap { $0.dropFirst() }
    }

    func favoriteLine(_ line: QuotaDisplayLine, key: String, scope: String?, retained: Bool) -> QuotaDisplayLine {
        let name = Self.title(for: key) + " · " + QuotaLabel.display(line.label)
        var favorite = line
        if let scope {
            favorite.menuReadingSource = menuReadingSource(for: line, provider: key)
            favorite.menuRowKey = [key, scope, line.id]
            if case .window(let window) = line.reading {
                favorite.menuRowKey.append(window.cycle.rawValue)
                if window.cycle == .reported, let minutes = window.durationMinutes {
                    favorite.menuRowKey.append(String(minutes))
                }
            }
        }
        favorite.label = retained ? String(localized: "\(name) · 保留旧值") : name
        favorite.retained = retained
        return favorite
    }

    private func menuReadingSource(for line: QuotaDisplayLine, provider key: String) -> String? {
        if demoState == .ready { return String(localized: "演示数据") }
        if case .window(let window) = line.reading, window.origin != .provider {
            return window.origin.label
        }
        if let source = currentSource(key) { return source }
        return QuotaProvider(rawValue: key).map { String(localized: "\($0.label) 官方接口") }
    }

    func quotaNotices(_ key: String, manual: Bool) -> [String] {
        if key == "cursor", !manual { return cursorReading?.notices ?? [] }
        return []
    }

    func displayedIssue(_ key: String) -> QuotaProblem? {
        if key == "factory" && displaysManualFactory { return nil }
        if key == "cursor" && showsManualCursor { return nil }
        return desktopProblems[key] ?? QuotaProvider(rawValue: key).flatMap { problems[$0] ?? (lapsed.contains($0) ? QuotaProblem(QuotaFailure.noPlan) : nil) }
    }
}

extension QuotaDisplayLine {
    @MainActor var levelColor: Color {
        guard let percentage = usedPercent else { return Theme.muted }
        return percentage < 70 ? Theme.good : percentage < 90 ? Theme.warning : Theme.danger
    }
}

struct MeterLine: View {
    let item: QuotaDisplayLine
    var now: Date = .now
    var showsObservation = false
    @ObservedObject var center: QuotaCenter = .shared
    var retained = false
    private var level: Color { item.levelColor }
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack { Text(QuotaLabel.display(item.label)); Spacer(); Text(item.value).monospacedDigit().fontWeight(.semibold) }.font(Theme.label)
            if let used = item.usedPercent ?? item.forecastSample?.forecastPercent {
                ForecastBar(percent: used, color: level, forecast: center.forecast(item, now: now, retained: retained))
            }
            if let reset = item.reset {
                Text(QuotaClock.resetDescription(reset, now: now))
                    .font(Theme.small).foregroundStyle(.secondary).help(reset.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale)))
            } else if item.usedPercent != nil {
                Text("重置时间未知").font(Theme.small).foregroundStyle(.secondary)
            }
            ForecastSummary(line: item, center: center, now: now, retained: retained)
            if showsObservation {
                Text(String(localized: "本窗口读取于 \(QuotaClock.time(item.observedAt))"))
                    .font(Theme.small).foregroundStyle(.secondary).help(item.observedAt.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale)))
            }
        }
    }
}

struct QuotaCardPresentation {
    let label: String
    let guidance: String?
    let partial: String?
    let stale: Bool

    init(key: String, lines: [QuotaDisplayLine], snapshot: QuotaSnapshot?, refreshing: Bool,
         failed: QuotaProblem?, connected: Bool, configured: Bool, minutes: Int, now: Date, origin: String? = nil, notices: [String] = []) {
        stale = failed != nil && (!lines.isEmpty || snapshot != nil)
        let incomplete = lines.contains { $0.value == String(localized: "未知") }
        partial = notices.isEmpty ? (incomplete ? String(localized: "本次观测中有未提供的计量字段。") : nil) : notices.joined(separator: " · ")

        if refreshing { label = String(localized: "正在刷新"); guidance = nil }
        else if let failed { label = stale ? String(localized: "保留的旧值") : failed.label; guidance = stale ? failed.label + "。" + failed.action : failed.action }
        else if let provider = QuotaProvider(rawValue:key), !connected, !(key == "factory" && origin == String(localized: "手动记录")) {
            label = configured ? String(localized: "读取已停用") : String(localized: "未连接")
            guidance = configured ? String(localized: "可在管理连接中重新启用读取。") : String(localized: "连接\(provider.label)后可读取账户额度。")
        } else if QuotaCenter.optInDesktopKeys.contains(key), !connected, snapshot == nil {
            label = String(localized: "未启用")
            guidance = String(localized: "在「设置 → 联网额度」开启自动读取。")
        } else if snapshot?.available == false {
            label = String(localized: "账户不可用"); guidance = String(localized: "服务商报告账户当前不可用。请在官方账务页面核对余额与账户状态。")
        } else if lines.isEmpty {
            label = snapshot != nil || origin != nil ? String(localized: "暂无额度窗口") : String(localized: "等待观测")
            guidance = snapshot == nil && origin == nil ? String(localized: "请检查数据来源，或点击立即刷新。") : nil
        } else if lines.allSatisfy({ ($0.reset ?? .distantFuture) <= now }) {
            label = String(localized: "已重置"); guidance = String(localized: "正在等待下一次观测。")
        } else if partial != nil { label = String(localized: "部分可用"); guidance = nil }
        else { label = String(localized: "正常"); guidance = nil }
    }
}

struct QuotaView: View {
    @ObservedObject private var center: QuotaCenter
    let service: TokenDogService?
    let codexRoot: URL?
    let ledgerRevision: Int
    init(center: QuotaCenter = .shared, service: TokenDogService? = nil, codexRoot: URL? = nil, ledgerRevision: Int = 0) {
        self.center = center
        self.service = service
        self.codexRoot = codexRoot
        self.ledgerRevision = ledgerRevision
        _usageCache = StateObject(wrappedValue: WindowUsageCache(center: center))
    }
    @Environment(\.openSettings) private var openSettings
    @State private var cardFrames: [String: CGRect] = [:]
    @GestureState private var cardDrag: QuotaCardDrag?
    @State private var connect: QuotaProvider?
    @State private var cursor = false
    @State private var factoryEntry = false
    @State private var calculator: String?
    @State private var showsWindows = false
    @State private var windowKey = ""
    @StateObject private var usageCache: WindowUsageCache
    private var usageReload: Int { reload + center.creditRevision }
    @State private var reload = 0
    @State private var historyReadError: String?
    @State private var showsVisibility = false
    @State private var agySettings = false
    @State private var showsDisconnected = false
    @State private var showsBilling = false
    @State private var termKey: String?
    @AppStorage(SubscriptionTermSettings.enabledKey, store: DemoMode.defaults) private var termsEnabled = false
    var body: some View {
        Group {
            if showsWindows {
                VStack(alignment: .leading, spacing: Theme.spacing) {
                    HStack(spacing: 8) {
                        Button("返回额度") { showsWindows = false; showsBilling = false }.buttonStyle(DashboardButton())
                        if termsEnabled, center.subscriptionTerm(for: windowKey) != nil {
                            SegmentStrip(options: [false, true], value: $showsBilling) { $0 ? String(localized: "账期") : String(localized: "额度窗口") }
                        }
                        Spacer()
                        if ["cursor", "factory"].contains(windowKey) {
                            Button { if windowKey == "factory" { factoryEntry = true } else { cursor = true } } label: {
                                Label("录入窗口", systemImage: "square.and.pencil")
                            }.buttonStyle(DashboardButton())
                        }
                        Button { reload += 1 } label: { Label(String(localized: "重新读取账本"), systemImage: "arrow.clockwise") }.buttonStyle(DashboardButton())
                    }
                    HStack(spacing: 12) {
                        ProviderTile(key: windowKey, size: 36)
                        if billingDetail {
                            PageHeading(title: String(localized: "\(QuotaCenter.title(for: windowKey)) · 账期"),
                                        subtitle: String(localized: "按你填写的订阅周期，对照每个账期的本地用量和 API 等价值。"))
                        } else {
                            PageHeading(title: String(localized: "\((planForWindow(windowKey)?.windowTitle ?? "")) · 订阅窗口"),
                                        subtitle: String(localized: "按服务商读数整理每个周期，并对照同期本地用量。"))
                        }
                    }
                    if billingDetail {
                        BillingPeriodList(center: center, key: windowKey, service: service, cache: usageCache, revision: ledgerRevision, reload: usageReload)
                    } else {
                        if let error = center.historyError ?? historyReadError { Text(error).font(Theme.label).foregroundStyle(Theme.warning) }
                        windows(windowKey, detail: true)
                    }
                }.padding(Theme.pagePadding).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                 .background(Theme.background).foregroundStyle(Theme.ink)
                 .sheet(isPresented: $factoryEntry) { OfficialWindowEntry(center: center, plan: .factory) }
                 .sheet(isPresented: $cursor) { CursorQuotaForm(center: center) }
            } else {
                overview
            }
        }
        .task(id: HistoryRequest(root: codexRoot, revision: ledgerRevision, reload: reload)) {
            center.activateCodexRoot(codexRoot)
            if let codexRoot, let service {
                do {
                    let rows = try await service.codexQuotaHistory(sourceRoot: codexRoot)
                    try Task.checkCancellation()
                    center.includeCodexHistory(rows, sourceRoot: codexRoot)
                    historyReadError = nil
                } catch {
                    guard !Task.isCancelled else { return }
                    historyReadError = String(localized: "Codex 本地窗口历史读取失败")
                }
            }
        }
        // QuotaCenter updates the archive when new observations arrive. Local token scans
        // only change the Codex history above and the local usage totals in each card.
        .task(id: HistoryRequest(root: codexRoot, revision: 0, reload: reload)) {
            await center.prepareWindowHistory()
            if !Task.isCancelled { center.loadWindowHistory() }
        }
    }

    private var billingDetail: Bool { showsBilling && termsEnabled && center.subscriptionTerm(for: windowKey) != nil }

    private struct HistoryRequest: Equatable {
        let root: URL?
        let revision: Int
        let reload: Int
    }

    @ViewBuilder private func windows(_ key: String, detail: Bool) -> some View {
        if let plan = planForWindow(key), let scope = center.menuQuotaScope(for: key) {
            let options = center.visibleWindowSamples(for: key, scope: scope)
            ScopedWindowUsage(plan: plan, scope: scope, samples: options, history: center.windowHistory, isAntigravity: key == "antigravity",
                              service: service, cache: usageCache, revision: ledgerRevision, reload: usageReload,
                              detail: detail, showsWindowUsage: center.showsWindowUsage, open: { windowKey = key; showsWindows = true })
        }
    }

    private var overview: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                HStack { PageHeading(title: String(localized: "额度"), subtitle: String(localized: "按账户的服务窗口查看\(NumberDisplay.shared.quotaLabel)、余额和下次重置时间。")); Spacer()
                    Button { showsVisibility = true } label: { Label("管理显示", systemImage: "slider.horizontal.3") }
                    Button { center.refreshAll() } label: { Label("立即刷新", systemImage: "arrow.clockwise") }.disabled(center.enabled.isEmpty && center.desktopEnabled.isEmpty)
                }
                if let next = center.nextRefreshAt, !center.enabled.isEmpty || !center.desktopEnabled.isEmpty {
                    Text([center.lastRefreshAttempt.map { String(localized: "上次发起刷新 \(QuotaClock.time($0))") }, String(localized: "下次自动刷新 \(QuotaClock.time(next))")].compactMap { $0 }.joined(separator: " · ")).font(Theme.small).foregroundStyle(Theme.muted)
                }
                if center.demoState == .loading {
                    ProgressView("正在读取额度快照…")
                } else if center.demoState == .failed {
                    ContentUnavailableView { Label("额度暂时不可用", systemImage: "wifi.exclamationmark") } description: {
                        Text("请检查联网权限或账户凭据后重试。上一次有效快照将保留。")
                    } actions: { Button("打开设置") { openSettings() } }
                } else {
                    if center.snapshots.isEmpty && center.liveCodex == nil && center.localCodex == nil && center.cursorReading == nil {
                        SectionHeading(title: String(localized: "还没有额度快照"), detail: String(localized: "可立即读取已登录的 Codex、Cursor 和 Claude Code，或连接下方的服务。"))
                    }
                    TimelineView(.everyMinute) { timeline in
                        let providers = center.cardOrder.filter { center.isVisible($0) }
                        let disconnected = providers.filter(center.isUnconfiguredProvider).compactMap(QuotaProvider.init(rawValue:))
                        if providers.isEmpty {
                            ContentUnavailableView("已隐藏所有方案", systemImage: "eye.slash", description: Text("在「管理显示」中可重新显示。"))
                        }
                        AdaptiveCardGrid {
                            ForEach(providers.filter { !center.isUnconfiguredProvider($0) }, id: \.self) { key in
                                quotaCard(key, now: max(timeline.date, .now))
                                    .shadow(color: cardDrag?.source == key ? .black.opacity(0.18) : .clear, radius: 8, y: 4)
                                    .offset(cardDrag?.offset(for: key) ?? .zero)
                                    .animation(cardDrag?.source == key ? nil : .easeOut(duration: 0.16), value: cardDrag?.target)
                                    .zIndex(cardDrag?.source == key ? 1 : 0)
                                    .background {
                                        GeometryReader { card in
                                            Color.clear.preference(key: QuotaCardFrames.self,
                                                value: [key: card.frame(in: .named("quotaCards"))])
                                        }
                                    }
                            }
                        }
                        .coordinateSpace(name: "quotaCards")
                        .onPreferenceChange(QuotaCardFrames.self) { cardFrames = $0 }
                        if !disconnected.isEmpty {
                            DisclosureGroup(isExpanded: $showsDisconnected) {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 135), alignment: .leading)], alignment: .leading) {
                                    ForEach(disconnected) { provider in
                                        Button(String(localized: "连接\(provider.label)")) { connect = provider }
                                            .buttonStyle(DashboardButton())
                                    }
                                    if disconnected.contains(.factory) { Button("手动记录 Factory") { factoryEntry = true } }
                                }.padding(.top, 8)
                            } label: {
                                Text(String(localized: "未连接 · \(disconnected.map(\.label).joined(separator: "、"))"))
                                    .font(Theme.label).foregroundStyle(Theme.muted)
                            }.tint(Theme.accent)
                        }
                    }
                }
            }.padding(Theme.pagePadding)
        }.background(Theme.background)
        .sheet(item: $connect) { provider in QuotaConnectionSheet(provider: provider, center: center) }
        .sheet(isPresented: $cursor) { CursorQuotaForm(center: center) }
        .sheet(isPresented: $factoryEntry) { OfficialWindowEntry(center: center, plan: .factory) }
        .sheet(isPresented: $agySettings) { AntigravitySettings(center: center) }
        .sheet(isPresented: $showsVisibility) { QuotaVisibilitySheet(center: center) }
        .sheet(isPresented: Binding(get: { termKey != nil }, set: { if !$0 { termKey = nil } })) {
            if let termKey { SubscriptionTermSheet(center: center, key: termKey) }
        }
    }
    private func planForWindow(_ key: String) -> SubscriptionPlan? {
        key == "googleCredits" && center.displayedSnapshot(key)?.windowSamples?.first == nil ? nil : center.windowPlan(for: key)
    }

    private func reorderCard(_ source: String) -> some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .named("quotaCards"))
            .updating($cardDrag) { gesture, state, _ in
                if state == nil {
                    state = QuotaCardDrag(source: source, order: center.cardOrder.filter { cardFrames[$0] != nil },
                                          frames: cardFrames, translation: .zero)
                }
                state?.update(location: gesture.location, translation: gesture.translation)
            }
            .onEnded { gesture in
                var drag = QuotaCardDrag(source: source, order: center.cardOrder.filter { cardFrames[$0] != nil },
                                         frames: cardFrames, translation: gesture.translation)
                drag.update(location: gesture.location, translation: gesture.translation)
                if let target = drag.target { _ = center.moveCard(source, onto: target) }
            }
    }

    private func quotaCard(_ key: String, now: Date) -> some View {
        let lines = center.lines(for: key, now: now), provider = QuotaProvider(rawValue: key)
        let observed = center.displayedSnapshot(key)?.observedAt ?? lines.map(\.observedAt).max() ?? (key == "codex" ? center.localCodex?.observedAt : nil)
        let manual = key == "cursor" && center.showsManualCursor
        let issue = center.displayedIssue(key)
        let presentation = QuotaCardPresentation(key:key,lines:lines,snapshot:center.displayedSnapshot(key),
            refreshing:center.desktopRefreshing.contains(key) || (provider.map { center.status[$0] == String(localized: "正在刷新") } ?? false), failed:issue,
            connected:provider.map(center.enabled.contains) ?? center.desktopEnabled.contains(key), configured:provider.map(center.hasStoredConfiguration) ?? false,
            minutes:center.minutes, now:now, origin:center.currentSource(key), notices:center.quotaNotices(key, manual: manual))
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    ProviderTile(key: key)
                    Text(QuotaCenter.title(for: key)).font(Theme.heading); Spacer()
                    Button { center.refreshCard(key) } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain).help("立即刷新").accessibilityLabel("立即刷新")
                        .accessibilityIdentifier("quota.refresh." + key)
                        .disabled(!center.canRefreshCard(key))
                    Text(presentation.label).font(Theme.small)
                        .foregroundStyle(issue != nil ? Theme.danger : presentation.label == String(localized: "正常") ? Theme.good : Theme.muted)
                        .padding(.horizontal, 7).padding(.vertical, 3).background(Theme.layer, in: Capsule())
                }
                if let help = presentation.guidance { Text(help).font(Theme.small).foregroundStyle(Theme.muted) }
                let showsTerm = termsEnabled && SubscriptionTermSettings.cards.contains(key)
                if let plan = center.displayedSnapshot(key)?.plan, !(showsTerm && center.subscriptionTerm(for: key) != nil) {
                    Text(LocalizedStringKey(plan)).font(Theme.label).foregroundStyle(Theme.muted)
                }
                if showsTerm {
                    SubscriptionTermSummary(center: center, key: key, now: now, service: service, cache: usageCache,
                                            revision: ledgerRevision, reload: usageReload, edit: { termKey = key },
                                            openPeriods: { windowKey = key; showsBilling = true; showsWindows = true })
                }
                if key == "cursor", center.snapshots[key] != nil, center.desktopEnabled.contains(key), center.demoState == nil {
                    Button(center.showsManualCursor ? String(localized: "查看官方读数") : String(localized: "查看独立的手动快照")) { center.showsManualCursor.toggle() }
                        .buttonStyle(DashboardButton())
                }
                let visible = lines.filter { center.isVisible(key, line: $0.id) }
                ForEach(visible) { MeterLine(item: $0, now: now, showsObservation: Set(visible.map(\.observedAt)).count > 1, center: center, retained: presentation.stale) }
                if key == "codex", visible.contains(where: { $0.id == "codexCredits" }), center.liveCodex?.credits?.balance != nil {
                    CreditSummary(center: center, now: now, stale: presentation.stale)
                }
                if key == "codex", let bank = center.visibleBankedResets {
                    BankedResetView(inventory: bank, now: now, retained: presentation.stale)
                }
                if visible.isEmpty && !lines.isEmpty {
                    Button("已隐藏额度窗口 · 管理显示") { showsVisibility = true }.buttonStyle(DashboardButton())
                }
                if let partial = presentation.partial { Text(partial).font(Theme.small).foregroundStyle(Theme.warning) }
                Spacer(minLength: 0)
                if key != "deepSeek" { windows(key, detail: false) }
                if let observed {
                    let source = center.currentSource(key) ?? provider?.label
                    Text([source, String(localized: "最近读取 \(QuotaClock.time(observed))")].compactMap { $0 }.joined(separator: " · "))
                        .font(Theme.small).foregroundStyle(Theme.muted).help(observed.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale)))
                }
                HStack {
                    let hasWindows = center.menuQuotaScope(for: key).map { !center.visibleWindowSamples(for: key, scope: $0).isEmpty } ?? false
                    if key != "cursor" || !hasWindows {
                        Button(key == "cursor" ? String(localized: "录入快照") : ["codex", "antigravity", "googleCredits"].contains(key) ? String(localized: "数据来源") : key == "claude" ? String(localized: "联网额度") : provider.map(center.hasStoredConfiguration) == true ? String(localized: "管理连接") : String(localized: "连接")) {
                            if key == "cursor" { cursor = true }
                            else if key == "antigravity" || key == "googleCredits" { agySettings = true }
                            else if let provider { connect = provider }
                            else { openSettings() }
                        }.buttonStyle(DashboardButton())
                    }
                    Spacer()
                    if key == "factory" {
                        if !hasWindows { Button("手动记录") { factoryEntry = true }.buttonStyle(DashboardButton()) }
                        if center.snapshots["factory.manual"] != nil && center.snapshots["factory"] != nil {
                            Button(center.displaysManualFactory ? String(localized: "查看 API") : String(localized: "查看手动")) { center.selectManualFactory(!center.displaysManualFactory) }
                        }
                    } else if key != "googleCredits" {
                        Button("额度换算") { calculator = key }.buttonStyle(DashboardButton())
                            .help("按已用比例和窗口上限换算额度")
                            .popover(isPresented: Binding(get: { calculator == key }, set: { if !$0 { calculator = nil } })) {
                                UsageCalculator(percent: lines.compactMap(\.usedPercent).first)
                            }
                    }
                }
            }
        }
        .overlay(alignment: .top) {
            Canvas { context, size in
                for y in [size.height / 2 - 3, size.height / 2 + 3] {
                    for x in [size.width / 2 - 6, size.width / 2, size.width / 2 + 6] {
                        context.fill(Path(ellipseIn: CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3)), with: .color(Theme.muted))
                    }
                }
            }
            .frame(width: 46, height: 18).contentShape(Rectangle())
            .gesture(reorderCard(key))
            .accessibilityElement().accessibilityLabel("拖动排序").help("拖动调整额度卡片顺序")
        }
    }
}

extension QuotaProvider: @retroactive Identifiable { public var id: String { rawValue } }

private struct CursorQuotaForm: View {
    let center: QuotaCenter
    @Environment(\.dismiss) private var dismiss
    @State private var unified = false
    @State private var fields: [String: String] = [:]
    @State private var limits: [String: String] = [:]
    @State private var units: [String: String] = [:]
    @State private var starts: [String: Date] = [:]
    @State private var resets: [String: Date] = [:]
    @State private var showBounds = false
    @State private var newAccount = false
    @State private var observed = Date.now
    @State private var preview: QuotaSnapshot?
    @State private var previewWindows: [SubscriptionWindowSample] = []
    @State private var error: String?
    @State private var saving = false
    private var slots: [(String, String)] {
        unified ? [("共享周池", "%"), ("预付余额", "USD"), ("月度额外消费上限", "USD")] :
            [("Cursor Models（月）", "%"), ("Other Models（月）", "%"), ("Grok Bot（周）", "%")]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("录入官方页面可见字段").font(.title2.bold())
            LabeledContent("套餐") {
                SegmentStrip(options: [false, true], value: $unified) { $0 ? "The X Subscription" : String(localized: "旧版 Cursor") }
            }
            Toggle("录入另一账户，开启独立历史", isOn: $newAccount).font(Theme.small)
            Text("从 Usage / Spending 复制数字；百分比填写已用比例，未知项留空。").foregroundStyle(.secondary)
            CalendarField(String(localized: "页面观测时间"), selection: $observed, latest: .now)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("展开绝对上限和窗口起始时间字段", isOn: $showBounds).font(Theme.label)
                    ForEach(slots, id: \.0) { slot in entryField(slot.0, unit: slot.1) }
                }
            }.frame(maxHeight: 385)
            if let preview {
                Divider()
                Text(([QuotaLabel.display(preview.plan ?? "Cursor")] + preview.metrics.map { "\(QuotaLabel.display($0.label)) \($0.value.formatted(.number.locale(AppLanguage.locale))) \($0.unit)" })
                    .joined(separator: " · ")).font(Theme.small)
                ForEach(previewWindows, id: \.windowKey) { sample in
                    Text(CursorWindowDraft.summary(sample)).font(Theme.small)
                }
            }
            if let error { Text(error).foregroundStyle(Theme.danger) }
            HStack {
                Button("取消") { dismiss() }; Spacer()
                Button("预览") { inspect() }
                Button(saving ? String(localized: "正在保存…") : String(localized: "确认保存"), action: save).disabled(preview == nil)
            }
        }.frame(width: 625).padding(24).textFieldStyle(.roundedBorder)
        .disabled(saving).interactiveDismissDisabled(saving)
        .onChange(of: unified) { _, _ in preview = nil; error = nil; fields = [:]; resets = [:]; starts = [:]; limits = [:]; units = [:] }
        .onChange(of: observed) { _, _ in preview = nil }
        .onChange(of: limits) { _, _ in preview = nil }
        .onChange(of: units) { _, _ in preview = nil }
        .onChange(of: newAccount) { _, _ in preview = nil }
    }

    private func entryField(_ label: String, unit: String) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(QuotaLabel.display(label)).font(Theme.label.weight(.semibold))
                    Spacer()
                    TextField(unit == "%" ? String(localized: "已用 %") : unit, text: binding(label)).frame(width: 110)
                }
                if unit == "%" {
                    dateField(String(localized: "重置时间"), for: label, dates: $resets)
                    if showBounds {
                        dateField(String(localized: "起始时间"), for: label, dates: $starts)
                        HStack {
                            Text("绝对上限").font(Theme.small)
                            TextField("页面数值", text: Binding(get: { limits[label] ?? "" }, set: { limits[label] = $0 })).frame(width: 110)
                            TextField("单位（如请求）", text: Binding(get: { units[label] ?? "" }, set: { units[label] = $0 })).frame(width: 135)
                        }
                    }
                }
            }.padding(3)
        }
    }

    private func dateField(_ title: String, for label: String, dates: Binding<[String: Date]>) -> some View {
        HStack {
            Toggle(title, isOn: Binding(get: { dates.wrappedValue[label] != nil }, set: { on in
                dates.wrappedValue[label] = on ? observed : nil
                preview = nil
            })).font(Theme.small)
            if dates.wrappedValue[label] != nil {
                CalendarField(title, selection: Binding(get: { dates.wrappedValue[label] ?? observed }, set: {
                    dates.wrappedValue[label] = $0; preview = nil
                }), showsLabel: false)
            }
        }
    }

    private func binding(_ key: String) -> Binding<String> {
        Binding { fields[key] ?? "" } set: {
            fields[key] = $0
            preview = nil
        }
    }

    private func save() {
        guard !saving, let snapshot = preview else { return }
        let windows = previewWindows, separateAccount = newAccount
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await center.keepCursor(snapshot, windowSamples: windows, newScope: separateAccount)
                dismiss()
            } catch {
                self.error = String(localized: "未能保存手动快照。请检查本机存储空间和数据目录权限，再点击「确认保存」。")
            }
        }
    }

    private func inspect() {
        preview = nil; error = nil
        var metrics: [QuotaMetric] = []
        var windows: [SubscriptionWindowSample] = []
        for (label, unit) in slots {
            let text = (fields[label] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if unit == "%" {
                do {
                    if let window = try CursorWindowDraft.sample(label:label, unified:unified, observed:observed,
                        percent:text, cap:limits[label] ?? "", unit:units[label] ?? "", start:starts[label], end:resets[label]) {
                        windows.append(window)
                        if let value = window.percentUsed { metrics.append(QuotaMetric(label, value, unit, resets[label])) }
                    }
                } catch { self.error = String(localized: "\(label) · ") + error.localizedDescription; return }
            } else if !text.isEmpty {
                guard let value = Double(text), value.isFinite, value >= 0 else { error = String(localized: "\(label) 数值无效"); return }
                metrics.append(QuotaMetric(label, value, unit))
            }
        }
        guard !metrics.isEmpty || !windows.isEmpty else { error = String(localized: "请填写至少一项官方页面可见字段"); return }
        previewWindows = windows
        preview = QuotaSnapshot(observedAt: observed, metrics: metrics, plan: unified ? "The X Subscription" : "旧版 Cursor")
    }
}

enum CursorWindowDraft {
    private struct InvalidField: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func sample(label: String, unified: Bool, observed: Date, percent: String, cap: String,
                       unit: String, start: Date?, end: Date?) throws -> SubscriptionWindowSample? {
        let raw = percent.trimmingCharacters(in: .whitespacesAndNewlines)
        let rawCap = cap.trimmingCharacters(in: .whitespacesAndNewlines)
        let unit = unit.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty && rawCap.isEmpty && unit.isEmpty && start == nil && end == nil { return nil }
        guard !raw.isEmpty || !rawCap.isEmpty else {
            throw InvalidField(message: String(localized: "请提供已用比例或绝对上限，单独的日期无法构成额度观测。"))
        }
        let number = raw.hasSuffix("%") ? String(raw.dropLast()) : raw
        let fraction = Double(number)
        if !raw.isEmpty && !(fraction.map { $0.isFinite && (0...100).contains($0) } ?? false) {
            throw InvalidField(message: String(localized: "已用比例须在 0–100% 之间。"))
        }
        let limit = Double(rawCap)
        if !rawCap.isEmpty || !unit.isEmpty {
            guard let limit, limit.isFinite && limit >= 0, !unit.isEmpty, unit != "%", unit != "％" else {
                throw InvalidField(message: String(localized: "请同时填写非负的绝对上限和页面标明的原始单位。"))
            }
        }
        if let start, let end, start >= end { throw InvalidField(message: String(localized: "起始时间须早于重置时间。")) }
        let pool: SubscriptionPool
        let cycle: SubscriptionCycle
        switch (unified, label) {
        case (true, "共享周池"): (pool, cycle) = (.shared, .weekly)
        case (false, "Cursor Models（月）"): (pool, cycle) = (.cursorModels, .monthly)
        case (false, "Other Models（月）"): (pool, cycle) = (.otherModels, .monthly)
        case (false, "Grok Bot（周）"): (pool, cycle) = (.grokBot, .weekly)
        default: throw InvalidField(message: String(localized: "无法确定当前套餐的额度池。"))
        }
        return SubscriptionWindowSample(plan: unified ? .xSubscription : .cursorLegacy, pool: pool,
            scope: "", windowKey: pool.rawValue, label: label, cycle: cycle, observedAt: observed,
            startsAt: start, resetsAt: end, percentUsed: fraction, cap: limit, unit: unit.isEmpty ? nil : unit, origin: .manual)
    }

    static func summary(_ sample: SubscriptionWindowSample) -> String {
        var fields = [QuotaLabel.display(sample.label)]
        if let cap = sample.cap, let unit = sample.unit { fields.append(String(localized: "上限 \(cap.formatted(.number.locale(AppLanguage.locale))) \(unit)")) }
        if let start = sample.startsAt { fields.append(String(localized: "起始 \(start.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale)))")) }
        if let end = sample.resetsAt { fields.append(String(localized: "重置 \(end.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale)))")) }
        return fields.joined(separator: " · ")
    }
}
