import SwiftUI
import TokenDogCore

extension LedgerSession {
    var stableID: SessionSelection { SessionSelection(source: metadata.source, id: metadata.id) }
    var displayTitle: String {
        if let title = metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, title != metadata.id {
            return title.hasPrefix("/") ? ShortFormat.project(title) : title
        }
        let date =
            (metadata.startedAt ?? metadata.updatedAt)?.formatted(date: .abbreviated, time: .shortened)
            ?? "时间未知"
        return "\(metadata.source.label) · \(date)"
    }
    var projectLabel: String {
        ShortFormat.project(metadata.projectName ?? metadata.project ?? "未归属")
    }
}

struct SessionLine: View {
    let session: LedgerSession
    var body: some View {
        HStack(spacing: 10) {
            SourceBrandMark(source: session.metadata.source)
            VStack(alignment: .leading, spacing: 3) {
                Text(session.displayTitle).lineLimit(1).font(Theme.label.weight(.medium))
                Text("\(session.metadata.source.label)  ·  \(session.projectLabel)").font(Theme.small)
                    .foregroundStyle(Theme.muted)
            }
            Spacer()
            Text(session.metadata.updatedAt?.formatted(date: .abbreviated, time: .shortened) ?? "—").font(
                Theme.small
            ).foregroundStyle(Theme.muted)
            Text(session.totals.tokenText).font(Theme.label.monospacedDigit()).frame(
                minWidth: 50, alignment: .trailing
            ).help(session.totals.tokens.formatted())
            Text(session.totals.costText + " · " + session.totals.priceComposition).font(Theme.small.monospacedDigit()).foregroundStyle(Theme.muted)
                .frame(minWidth: 55, alignment: .trailing)
        }.padding(.vertical, 7).contentShape(Rectangle())
    }
}

private enum SessionOrdering: String, CaseIterable {
    case recent = "最近活动"
    case tokens = "Token"
    case cost = "估值"
    case title = "标题"
    var sql: LedgerSessionSort {
        switch self {
        case .recent: .recent
        case .tokens: .tokens
        case .cost: MoneyDisplay.shared.usesYuan ? .costCNY : .cost
        case .title: .title
        }
    }
}
struct SessionsView: View {
    @ObservedObject var store: DesktopStore
    @ObservedObject private var query: ViewQueries
    @State private var search = ""
    @State private var sort = SessionOrdering.recent
    @State private var page = 0
    @State private var hasMore = false
    @State private var rows: [LedgerSession] = []
    @State private var phase = QueryPhase.loading
    private let pageSize = 100

    init(store: DesktopStore) {
        self.store = store
        query = store.query
    }
    private struct Key: Equatable {
        let filter: UsageFilter
        let search: String
        let currency: MoneyMode
        let sort: SessionOrdering
        let offset: Int
        let revision: Int
    }
    private struct DetailKey: Hashable {
        let session: SessionSelection
        let project: String?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            HStack {
                PageHeading(title: "会话与项目", subtitle: store.librarySection == .sessions ? "选择会话查看消息和请求明细。" : "选择项目查看用量及关联会话。")
                Spacer()
                HStack(spacing: 2) {
                    ForEach(LibrarySection.allCases, id: \.self) { section in
                        SelectorItem(title: section.rawValue, active: store.librarySection == section) {
                            guard store.librarySection != section else { return }
                            store.librarySection = section
                            store.selectedSession = nil
                        }
                    }
                }.padding(3).modifier(SelectorTrack()).fixedSize()
                if store.selectedSession != nil {
                    Button("返回列表") { store.selectedSession = nil }
                }
            }
            FilterChips(store: store)
            if query.phase != .ready {
                QueryNotice(phase: query.phase, noun: "会话与项目", retry: retry)
                Spacer()
            } else if let selected = store.selectedSession {
                let project = store.librarySection == .projects ? store.selectedProject : nil
                SessionDetail(store: store, selected: selected, project: project)
                    .id(DetailKey(session: selected, project: project))
            } else if store.librarySection == .projects {
                ProjectView(store: store)
            } else {
                if let data = query.dashboard {
                    MetricRibbon(items: [
                        .init(label: "时段内会话", value: data.sessionCount.formatted(), icon: "bubble.left.and.bubble.right.fill"),
                        .init(label: "涉及项目", value: data.projectCount.formatted(), icon: "doc"),
                        .init(label: "用量记录", value: data.totals.events.formatted(), icon: "list.bullet.rectangle")])
                }
                HStack {
                    SearchBox(query: $search, prompt: "搜索会话标题或项目")
                    Picker("排序", selection: $sort) {
                        ForEach(SessionOrdering.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.frame(width: 160)
                }
                if phase == .ready {
                    sessionTree
                    PagingControls(page: $page, hasMore: hasMore, count: rows.count)
                } else {
                    QueryNotice(phase: phase, noun: "匹配的会话", retry: retry)
                    Spacer()
                }
            }
        }.padding(Theme.pagePadding).background(Theme.background)
            .onChange(of: search) { _, _ in page = 0 }
            .onChange(of: store.filter) { _, _ in page = 0 }
            .onChange(of: sort) { _, _ in page = 0 }
            .task(id: Key(filter: store.filter, search: search, currency: store.moneyMode, sort: sort, offset: page, revision: store.revision)) {
                await load()
            }
    }

    private var sessionTree: some View {
        List(rows, id: \.stableID) { session in
            HStack {
                Button { store.selectedSession = session.stableID } label: {
                    SessionLine(session: session)
                }.buttonStyle(.plain)
                Button("会话详情") { store.selectedSession = session.stableID }.buttonStyle(.borderless)
            }
        }.listStyle(.plain).scrollContentBackground(.hidden)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius))
    }

    private func load() async {
        guard let service = store.queryService else { return }
        if rows.isEmpty { phase = .loading }
        if !search.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
        guard !Task.isCancelled else { return }
        do {
            let all = try await service.sessions(
                store.filter.ledger(), search: search, sort: sort.sql, limit: pageSize + 1,
                offset: page * pageSize)
            guard !Task.isCancelled else { return }
            if all.isEmpty, page > 0 { page -= 1; return }
            hasMore = all.count > pageSize
            rows = Array(all.prefix(pageSize))
            phase = rows.isEmpty ? .empty : .ready
        } catch { if !Task.isCancelled { phase = .failed } }
    }
    private func retry() {
        Task {
            await store.retryReport()
            await load()
        }
    }
}

struct PagingControls: View {
    @Binding var page: Int
    let hasMore: Bool, count: Int
    var body: some View {
        HStack {
            Text("第 \(page+1) 页 · 本页 \(count) 项").font(Theme.small).foregroundStyle(Theme.muted)
            Spacer()
            Button("上一页") { page -= 1 }.disabled(page == 0)
            Button("下一页") { page += 1 }.disabled(!hasMore)
        }.controlSize(.small)
    }
}

private struct RequestRow: Identifiable {
    let detail: LedgerDetail
    var id: String { detail.event.id }
    var speed: Double? { detail.event.outputRate }
    var cost: String {
        guard let cost = detail.estimate else { return "—" }
        return detail.money.marked + " · " + cost.tier
    }
}

private struct SessionDetail: View {
    @ObservedObject var store: DesktopStore
    let selected: SessionSelection
    let project: String?
    @State private var session: LedgerSession?
    @State private var droidReading: DroidSessionReading?
    @State private var performance: SessionPerformance?
    @State private var performanceRevision: Int?
    @State private var rows: [RequestRow] = []
    @State private var page = 0
    @State private var hasMore = false
    @State private var inspected: String?
    @State private var wantsMessages = true
    @State private var phase = QueryPhase.loading
    private struct Key: Equatable {
        let filter: UsageFilter
        let page: Int
        let rev: Int
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            if phase != .ready {
                QueryNotice(phase: phase, noun: "会话明细") { Task { await load() } }
                Spacer()
            } else if let s = session {
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top) {
                            Text(s.displayTitle).font(Theme.heading)
                                .lineLimit(2).truncationMode(.tail)
                                .help(s.displayTitle).accessibilityLabel(s.displayTitle)
                            Spacer()
                            Text(s.totals.tokenText + " token").font(Theme.heading).help(
                                s.totals.tokens.formatted()).fixedSize()
                        }
                        Text(
                            [s.metadata.source.label, ShortFormat.model(s.metadata.model), project.map { _ in "项目 · " + s.projectLabel }].compactMap { $0 }.joined(
                                separator: "  ·  ")
                        ).font(Theme.label)
                        Text(
                            [s.metadata.startedAt?.formatted(), s.metadata.updatedAt?.formatted()].compactMap {
                                $0
                            }.joined(separator: " — ")
                        ).font(Theme.small).foregroundStyle(Theme.muted)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("API 等价值 " + s.totals.costText).font(Theme.label.monospacedDigit())
                            if !s.totals.priceComposition.isEmpty {
                                Text(s.totals.priceComposition).font(Theme.small).foregroundStyle(Theme.muted)
                            }
                        }.help(s.totals.displayMoney.notes.joined(separator: "\n"))
                        TokenComposition(totals: s.totals, showLegend: false)
                        if selected.source == .droid {
                            HStack {
                                Text("会话累计观测").foregroundStyle(Theme.muted)
                                if let credits = s.totals.factoryCredits { Text(credits.formatted(.number.precision(.significantDigits(1...15))) + " FSC") }
                            }.font(Theme.label)
                            if let reading = droidReading {
                                Text("整场最近累计读数 · " + reading.observedAt.formatted()).font(Theme.small)
                                Text([("输入", "inputTokens"), ("输出", "outputTokens"), ("推理", "thinkingTokens"),
                                      ("缓存读", "cacheReadTokens"), ("缓存写", "cacheCreationTokens")].map {
                                    $0.0 + " " + (reading.counters[$0.1]?.formatted() ?? "未报告")
                                }.joined(separator: "  ·  ")).font(Theme.label)
                                let labels = [("配置模型", reading.configuredModel), ("路由模型", reading.routedModel),
                                              ("渠道", reading.provider), ("推理强度", reading.reasoningEffort)]
                                Text(labels.compactMap { label, value in value.map { label + " " + $0 } }.joined(separator: "  ·  "))
                                    .font(Theme.small).foregroundStyle(Theme.muted)
                                if let n = reading.unallocatedDayTokens, n > 0 {
                                    Text("时间未分配到具体日期 · " + n.formatted() + " token").font(Theme.small)
                                }
                                if reading.conflict { Text("累计读数出现冲突，当前展示最近可信读数。").font(Theme.small) }
                            }
                        } else if project != nil {
                            MetricRibbon(items: [
                                .init(label: "项目记录", value: s.totals.events.formatted(), icon: "list.bullet.rectangle"),
                                .init(label: "项目估值", value: s.totals.costText, icon: "banknote"),
                                .init(label: "输出速度", value: ShortFormat.speed(s.totals.speed), icon: "speedometer",
                                      help: "该项目在此会话和筛选范围内的计时记录 \(s.totals.speedSamples) 条")
                            ])
                        } else if let p = performance {
                            MetricRibbon(items: [
                                .init(label: "整场会话 · 输出", value: ShortFormat.speed(p.outputPerSecond), icon: "speedometer",
                                      help: "有效输出 ÷ 对应请求总耗时；含计时 \(p.timedEvents) 条，缺计时 \(p.events - p.timedEvents) 条"),
                                .init(label: "消耗 · TPM", value: p.tokensPerMinute.map { $0.formatted(.number.precision(.fractionLength(0))) } ?? "—",
                                      icon: "timer", help: "按有总量和耗时的请求计算，每分钟 token"),
                                .init(label: "首 token 中位数", value: ShortFormat.latency(p.firstTokenMedianMS), icon: "stopwatch",
                                      help: "\(p.firstTokenSamples) 条有首 token 时间"),
                                .init(label: "观察吞吐 · 含等待", value: ShortFormat.speed(p.observedOutputPerSecond), icon: "clock",
                                      help: "从已知会话开始至最近一次输出，包含等待。缺少开始时间时取首次计量为基线。"),
                            ])
                            Text("计时记录 \(p.timedEvents) / \(p.events)" + (p.nativeSamples > 0 ? "  ·  来源报告中位数 \(ShortFormat.speed(p.reportedMedianSpeed))（\(p.nativeSamples) 条）" : ""))
                                .font(Theme.small).foregroundStyle(Theme.muted)
                        }
                    }
                }
                let sourceURL = selected.source != .cursor && store.enabled.contains(selected.source) ? store.paths[selected.source] : nil
                HStack {
                    SectionHeading(title: sourceURL != nil && wantsMessages ? "整场会话消息" : selected.source == .droid ? "用量观测明细" : "请求明细")
                    Spacer()
                    if project != nil {
                        Button("整场会话") {
                            store.librarySection = .sessions
                            store.selectedProject = nil
                        }
                    }
                    if sourceURL != nil {
                        Picker("查看", selection: $wantsMessages) {
                            Text("消息").tag(true)
                            Text(selected.source == .droid ? "用量观测" : "请求明细").tag(false)
                        }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    }
                }
                if let sourceURL, wantsMessages {
                    SessionMessagesView(source: LocalSource(kind: selected.source, url: sourceURL), sessionID: selected.id)
                        .id(sourceURL)
                } else {
                HStack(spacing: 0) {
                    Table(rows, selection: $inspected) {
                        TableColumn("时间") { r in
                            Text(r.detail.event.timestamp?.formatted(date: .omitted, time: .standard) ?? "—")
                        }.width(min: 52, ideal: 72)
                        TableColumn("模型") { r in Text(ShortFormat.model(r.detail.event.model)).lineLimit(1) }
                            .width(min: 75, ideal: 150)
                        TableColumn("输入") { r in number(r.detail.event.input) }.width(min: 43, ideal: 72)
                        TableColumn("输出") { r in number(r.detail.event.output) }.width(min: 43, ideal: 72)
                        TableColumn("缓存读") { r in number(r.detail.event.cacheRead) }.width(min: 43, ideal: 72)
                        TableColumn("缓存写") { r in number(r.detail.event.cacheWrite) }.width(min: 43, ideal: 72)
                        TableColumn("估值") { r in
                            Text(r.cost).lineLimit(1).help(([r.detail.estimate.map { $0.sourceURL.absoluteString + " · " + windowDate($0.effectiveFrom) }].compactMap { $0 } + r.detail.money.notes).joined(separator: "\n"))
                        }.width(min: 92, ideal: 160)
                        TableColumn("tok/s") { r in
                            Text(r.speed.map { $0.formatted(.number.precision(.fractionLength(0))) } ?? "—")
                        }.width(min: 43, ideal: 60)
                        TableColumn("首 token") { r in Text(ShortFormat.latency(r.detail.event.firstTokenMS)) }
                            .width(min: 52, ideal: 78)
                    }
                    .modifier(RequestTableEdges())
                    if let d = rows.first(where: { $0.id == inspected })?.detail {
                        Divider()
                        VStack(alignment: .trailing) {
                            Button("关闭详情") { inspected = nil }.buttonStyle(DashboardButton())
                            RequestInspector(detail: d)
                        }.frame(width: 245)
                    }
                }
                PagingControls(page: $page, hasMore: hasMore, count: rows.count)
                }
            }
        }
        .onChange(of: store.filter) { _, _ in
            page = 0
            inspected = nil
        }
        .task(id: Key(filter: store.filter, page: page, rev: store.revision)) { await load() }
    }
    private func number(_ n: Int?) -> some View {
        Text(ShortFormat.tokens(n)).monospacedDigit().help(n?.formatted() ?? "未提供")
    }
    private func load() async {
        guard let service = store.queryService else { return }
        var f = store.filter.ledger()
        if let project {
            guard f.project == nil || f.project == project else { phase = .empty; return }
            f.project = project
        }
        let revision = store.revision
        do {
            let s = try await service.session(source: selected.source, id: selected.id, filter: f)
            let reading = selected.source == .droid ? try await service.droidReading(sessionID: selected.id) : nil
            let timing: SessionPerformance?
            if project != nil { timing = nil }
            else if let performance, performanceRevision == revision { timing = performance }
            else { timing = try await service.sessionPerformance(source: selected.source, id: selected.id) }
            let items = try await service.details(
                source: selected.source, sessionID: selected.id, filter: f, limit: 101, offset: page * 100)
            guard !Task.isCancelled else { return }
            session = s
            droidReading = reading
            performance = timing
            performanceRevision = revision
            rows = Array(items.prefix(100)).map(RequestRow.init)
            hasMore = items.count > 100
            if !rows.contains(where: { $0.id == inspected }) { inspected = nil }
            phase = s == nil ? .empty : .ready
        } catch { if !Task.isCancelled { phase = .failed } }
    }
}

private struct RequestTableEdges: ViewModifier {
    @ViewBuilder func body(content: Content) -> some View {
        if #available(macOS 26, *) {
            content.scrollEdgeEffectHidden(true, for: .top).clipped()
        } else {
            content.clipped()
        }
    }
}

struct RequestInspector: View {
    let detail: LedgerDetail
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PageHeading(title: ShortFormat.model(detail.event.model), subtitle: [
                    detail.event.source.label, detail.event.timestamp?.formatted(), detail.event.billingChannelLabel
                ].compactMap { $0 }.joined(separator: " · "))
                RequestMeasurementDetails(event: detail.event)
                if let c = detail.estimate {
                    Divider()
                    SectionHeading(title: "API 等价值", detail: detail.money.marked + " · " + c.tier)
                    Text(detail.money.notes.joined(separator: " · ")).font(Theme.small)
                    Text("每百万 token · " + c.currency).font(Theme.small).foregroundStyle(Theme.muted)
                    field("输入", c.inputPerMillion.formatted())
                    field("输出", c.outputPerMillion.formatted())
                    field("缓存读取", c.cacheReadPerMillion?.formatted() ?? "未提供")
                    field("缓存写入", c.cacheWritePerMillion?.formatted() ?? "未提供")
                    Text(detail.priceStatus == .carried ? "沿用最早价目" : "按事件时间定价").font(Theme.label)
                    if c.sourceURL.scheme == "https" {
                        Link("价目来源 · \(c.effectiveFrom.formatted(date:.abbreviated,time:.omitted))", destination: c.sourceURL)
                    } else {
                        Text("手动价目 · \(c.effectiveFrom.formatted(date:.abbreviated,time:.omitted))")
                    }
                } else {
                    Text(detail.unpricedReason ?? "没有适用的模型价目或完整计量字段。").foregroundStyle(Theme.muted)
                }
                DisclosureGroup("记录来源") {
                    VStack(alignment: .leading, spacing: 8) {
                        field("记录 ID", detail.event.id)
                        field("会话 ID", detail.event.sessionID)
                        field("原始项目", detail.event.project ?? "未归属")
                        field("原始 provider", detail.event.provider ?? "未记录")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(Theme.padding)
        }.background(Theme.surface)
    }
    @ViewBuilder private func field(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Theme.small).foregroundStyle(Theme.muted)
            Text(value).font(Theme.mono).textSelection(.enabled)
        }
    }
}
