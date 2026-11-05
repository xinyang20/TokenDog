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
            Image(systemName: Theme.symbol(session.metadata.source)).foregroundStyle(
                Theme.toolColor(session.metadata.source)
            ).frame(width: 20)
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
            Text(session.totals.costText).font(Theme.small.monospacedDigit()).foregroundStyle(Theme.muted)
                .frame(minWidth: 55, alignment: .trailing)
        }.padding(.vertical, 7).contentShape(Rectangle())
    }
}

private enum SessionOrdering: String, CaseIterable {
    case recent = "最近活动"
    case tokens = "Token"
    case cost = "美元"
    case title = "标题"
    var sql: LedgerSessionSort {
        switch self {
        case .recent: .recent
        case .tokens: .tokens
        case .cost: .cost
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
    @State private var expanded: Set<SessionSelection> = []
    @State private var projectSession: SessionSelection?
    @State private var showsProjectSummary = false
    @State private var editingProject: ProjectRow?
    private let pageSize = 100

    init(store: DesktopStore) {
        self.store = store
        query = store.query
    }
    private struct Key: Equatable {
        let filter: UsageFilter
        let search: String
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
                PageHeading(title: "会话与项目", subtitle: "展开会话查看关联项目，选择项目查看该会话内的请求。")
                Spacer()
                if let selected = store.selectedSession {
                    if projectSession == selected, let key = store.selectedProject {
                        if !key.isEmpty, key != "未归属", let group = query.dashboard?.projects.first(where: { $0.key == key }) {
                            Button("更改归属…") { editingProject = ProjectRow(group: group) }
                        }
                        Button("整场会话") { openSession(selected) }
                    }
                    Button("返回列表") {
                        store.selectedSession = nil
                        store.selectedProject = nil
                        projectSession = nil
                    }
                } else {
                    Button { showsProjectSummary = true } label: { Label("项目汇总", systemImage: "chart.bar") }
                        .buttonStyle(DashboardButton())
                }
            }
            FilterChips(store: store)
            if query.phase != .ready {
                QueryNotice(phase: query.phase, noun: "会话与项目", retry: retry)
                Spacer()
            } else if let selected = store.selectedSession {
                let project = projectSession == selected ? store.selectedProject : nil
                SessionDetail(store: store, selected: selected, project: project)
                    .id(DetailKey(session: selected, project: project))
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
            .task(id: Key(filter: store.filter, search: search, sort: sort, offset: page, revision: store.revision)) {
                await load()
            }
            .sheet(isPresented: $showsProjectSummary) {
                ProjectView(store: store).frame(minWidth: 730, minHeight: 480)
            }
            .sheet(item: $editingProject) { project in
                ProjectAssignmentSheet(store: store, row: project)
            }
    }

    private var sessionTree: some View {
        List {
            ForEach(rows, id: \.stableID) { session in
                let id = session.stableID
                let isOpen = expanded.contains(id)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 10) {
                        Button {
                            if isOpen { expanded.remove(id) } else { expanded.insert(id) }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                                    .font(.caption2.bold()).foregroundStyle(Theme.muted).frame(width: 12)
                                Image(systemName: isOpen ? "folder.fill" : "folder")
                                    .foregroundStyle(Theme.accent)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(session.displayTitle).lineLimit(1).font(Theme.label.weight(.semibold))
                                    Text(sessionSubtitle(session)).font(Theme.small).foregroundStyle(Theme.muted)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("session.folder.\(id.source.rawValue).\(id.id)")
                        .accessibilityValue(isOpen ? "已展开" : "已折叠")
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(session.totals.tokenText + " token").font(Theme.label).help(session.totals.tokens.formatted())
                            Text(session.totals.costText + " · " + ShortFormat.speed(session.totals.speed))
                                .font(Theme.small).foregroundStyle(Theme.muted)
                        }.monospacedDigit()
                        Button("会话详情") { openSession(id) }.buttonStyle(.borderless)
                            .accessibilityIdentifier("session.detail.\(id.source.rawValue).\(id.id)")
                    }.padding(.vertical, 6)
                    if isOpen {
                        SessionProjectRows(store: store, session: id, open: { project in
                            projectSession = id
                            store.selectedProject = project.key
                            store.selectedSession = id
                        }, edit: { editingProject = ProjectRow(group: $0) })
                            .padding(.leading, 34)
                    }
                }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
        .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius))
        .clipShape(RoundedRectangle(cornerRadius: Theme.radius))
    }

    private func sessionSubtitle(_ session: LedgerSession) -> String {
        let meta = session.metadata
        let role = meta.role == "guardian_review" ? "审查" : meta.parentID != nil ? "子会话" : nil
        return [meta.source.label, role, meta.updatedAt?.formatted(date: .abbreviated, time: .shortened)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    private func openSession(_ id: SessionSelection) {
        projectSession = nil
        store.selectedProject = nil
        store.selectedSession = id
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
            expanded.formIntersection(rows.map(\.stableID))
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

private struct SessionProjectRows: View {
    @ObservedObject var store: DesktopStore
    let session: SessionSelection
    let open: (LedgerGroup) -> Void
    let edit: (LedgerGroup) -> Void
    @State private var projects: [LedgerGroup] = []
    @State private var phase = QueryPhase.loading
    @State private var attempt = 0
    private struct Key: Equatable {
        let filter: UsageFilter
        let revision: Int
        let attempt: Int
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch phase {
            case .ready:
                ForEach(projects, id: \.key) { project in
                    Button { open(project) } label: {
                        HStack {
                            Label(ShortFormat.project(project.displayName), systemImage: "doc.text").lineLimit(1)
                            Spacer()
                            Text("\(project.totals.events.formatted()) 条用量记录").foregroundStyle(Theme.muted)
                            Text(project.totals.tokenText + " token").monospacedDigit()
                        }.font(Theme.label).padding(.vertical, 7).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    .accessibilityIdentifier("session.project.\(session.source.rawValue).\(session.id).\(project.key)")
                    .contextMenu {
                        if !project.key.isEmpty && project.key != "未归属" {
                            Button("更改项目归属…") { edit(project) }
                        }
                    }
                }
            case .loading: ProgressView().controlSize(.small)
            case .empty: Text("此筛选范围内没有项目记录。").font(Theme.small).foregroundStyle(Theme.muted)
            case .failed: Button("项目读取失败，重试") { attempt += 1 }.buttonStyle(.link)
            }
        }.task(id: Key(filter: store.filter, revision: store.revision, attempt: attempt)) {
            guard let service = store.queryService else { phase = .failed; return }
            phase = .loading
            do {
                let groups = try await service.sessionProjects(source: session.source, id: session.id, filter: store.filter.ledger())
                guard !Task.isCancelled else { return }
                projects = groups
                phase = groups.isEmpty ? .empty : .ready
            } catch { if !Task.isCancelled { phase = .failed } }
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
    var speed: Double? {
        if let native = detail.event.reportedSpeed { return native }
        guard let ms = detail.event.durationMS, ms > 0, let output = detail.event.output else {
            return nil
        }
        return Double(output) * 1000 / ms
    }
    var cost: String {
        guard let cost = detail.estimate else { return "—" }
        return ShortFormat.money(
            NSDecimalNumber(decimal: cost.amount).doubleValue, currency: cost.currency)
    }
}

private struct SessionDetail: View {
    @ObservedObject var store: DesktopStore
    let selected: SessionSelection
    let project: String?
    @State private var session: LedgerSession?
    @State private var performance: SessionPerformance?
    @State private var performanceRevision: Int?
    @State private var rows: [RequestRow] = []
    @State private var page = 0
    @State private var hasMore = false
    @State private var inspected: String?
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
                        TokenComposition(totals: s.totals, showLegend: false)
                        if project != nil {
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
                SectionHeading(title: "请求明细", detail: "选择一行检查计量来源、价格与分项")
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
                        TableColumn("估值") { r in Text(r.cost) }.width(min: 50, ideal: 78)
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
            let timing: SessionPerformance?
            if project != nil { timing = nil }
            else if let performance, performanceRevision == revision { timing = performance }
            else { timing = try await service.sessionPerformance(source: selected.source, id: selected.id) }
            let items = try await service.details(
                source: selected.source, sessionID: selected.id, filter: f, limit: 101, offset: page * 100)
            guard !Task.isCancelled else { return }
            session = s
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

private struct RequestInspector: View {
    let detail: LedgerDetail
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                PageHeading(title: "计算依据", subtitle: detail.event.source.label)
                field("记录 ID", detail.event.id)
                field("会话 ID", detail.event.sessionID)
                field("原始项目", detail.event.project ?? "未归属")
                field("模型", ShortFormat.model(detail.event.model))
                field("计费渠道", detail.event.billingChannelLabel)
                field("原始 provider", detail.event.provider ?? "未记录")
                if let c = detail.estimate {
                    Divider()
                    SectionHeading(title: "每百万 token 单价", detail: c.currency)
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
