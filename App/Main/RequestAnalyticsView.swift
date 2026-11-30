import SwiftUI
import TokenDogCore

private enum RequestFormat {
    static func outcome(_ result: RequestOutcome?) -> String {
        switch result {
        case .completed: String(localized: "已完成")
        case .failed: String(localized: "失败")
        case .cancelled: String(localized: "已取消")
        case nil: String(localized: "结果未报告")
        }
    }
    static func ratio(_ value: Double?) -> String {
        value?.formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...2))) ?? "—"
    }
    static func speed(_ value: Double?) -> String {
        value.map { $0.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(0...1))) + " tok/s" } ?? "—"
    }
    static func cost(_ detail: LedgerDetail) -> String {
        guard let cost = detail.estimate else { return detail.unpricedReason.map(CoreLanguage.display) ?? String(localized: "未估值") }
        return detail.money.marked + " · " + CoreLanguage.display(cost.tier)
    }
    static func occupancy(_ event: UsageEvent) -> Double? {
        guard let used = event.contextTokens, let capacity = event.contextWindow, capacity > 0 else { return nil }
        return Double(used) / Double(capacity)
    }
}

struct RequestMeasurementDetails: View {
    let event: UsageEvent

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            SectionHeading(title: event.isDroidAggregate ? String(localized: "会话用量观测") : String(localized: "请求计量"))
            if event.isDroidAggregate {
                field(String(localized: "Factory 点数"), event.factoryCredits.map { $0.formatted(.number.locale(AppLanguage.locale).precision(.significantDigits(1...15))) + " FSC" } ?? String(localized: "未报告"))
                field(String(localized: "用量归属区间"), event.observationStart.map { $0.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale)) + " — " + (event.observationEnd?.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale)) ?? String(localized: "未知")) } ?? String(localized: "时间未分配"))
                field(String(localized: "原始输入"), count(event.input))
            }
            field(String(localized: "总 token"), count(event.total))
            field(String(localized: "请求结果"), RequestFormat.outcome(event.outcome))
            field(String(localized: "输入长度（含缓存）"), count(event.promptTokens))
            field(String(localized: "输出长度（含推理）"), count(event.output))
            field(String(localized: "推理长度"), count(event.reasoning))
            field(String(localized: "缓存读取 / 写入"), count(event.cacheRead) + " / " + count(event.cacheWrite))
            field(String(localized: "缓存命中率"), RequestFormat.ratio(event.cacheHitRatio))
            field(event.source == .devinCLI ? String(localized: "输入侧上下文 / 窗口容量") : String(localized: "上下文 / 窗口容量"), count(event.contextTokens) + " / " + count(event.contextWindow))
            field(String(localized: "窗口占用"), RequestFormat.ratio(RequestFormat.occupancy(event)))
            if let used = event.contextTokens, let capacity = event.contextWindow {
                field(String(localized: "窗口剩余"), count(max(0, capacity - used)))
            }
            field(String(localized: "请求首 token"), ShortFormat.latency(event.firstTokenMS))
            field(String(localized: "请求耗时"), ShortFormat.latency(event.durationMS))
            field(event.reportedSpeed == nil ? String(localized: "输出 / 请求耗时") : String(localized: "来源报告速度"), RequestFormat.speed(event.outputRate))
            field(String(localized: "输出 / 扣除首 token 等待后的耗时"), RequestFormat.speed(event.generationRate))
            if event.turnFirstTokenMS != nil || event.turnDurationMS != nil {
                Divider()
                field(String(localized: "整回合首 token"), ShortFormat.latency(event.turnFirstTokenMS.map(Double.init)))
                field(String(localized: "整回合耗时"), ShortFormat.latency(event.turnDurationMS.map(Double.init)))
                field(String(localized: "回合已记录输出"), count(event.turnOutputTokens))
                field(String(localized: "回合平均速度（含等待）"), RequestFormat.speed(event.turnOutputRate))
            }
        }.textSelection(.enabled)
    }

    private func count(_ value: Int?) -> String { value?.formatted(.number.locale(AppLanguage.locale)) ?? "—" }

    private func field(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Theme.muted)
            Spacer()
            Text(value).monospacedDigit()
        }.font(Theme.label)
    }
}

struct MeasurementRow: Identifiable {
    struct ID: Hashable { let source: SourceKind; let event: String }
    let detail: LedgerDetail
    var event: UsageEvent { detail.event }
    var id: ID { ID(source: event.source, event: event.id) }
}

struct RequestAnalyticsView: View {
    @ObservedObject var store: DesktopStore
    @State private var rows: [MeasurementRow] = []
    @State private var stats: RequestStatistics?
    private var page: Int { store.requestPage }
    @State private var phase = QueryPhase.loading
    @State private var more = false
    private var inspected: MeasurementRow? { rows.first { $0.id == store.requestSelection } }
    @State private var retry = 0
    private let pageSize = 50

    private struct Query: Equatable {
        let filter: LedgerFilter
        let revision: Int
        let retry: Int
        let service: ObjectIdentifier?
    }
    private struct PageQuery: Equatable {
        let query: Query
        let page: Int
    }

    var body: some View {
        let query = Query(filter: store.filter.ledger(), revision: store.revision, retry: retry,
                          service: store.queryService.map(ObjectIdentifier.init))
        overview
        .padding(Theme.pagePadding).background(Theme.background)
        .onChange(of: store.filter) { store.requestPage = 0; store.requestSelection = nil }
        .task(id: query) {
            guard let service = store.queryService else { stats = nil; return }
            do {
                let value = try await service.requestStatistics(query.filter)
                if !Task.isCancelled { stats = value }
            } catch { if !Task.isCancelled { stats = nil } }
        }
        .task(id: PageQuery(query: query, page: page)) {
            guard let service = store.queryService else { phase = store.query.phase; return }
            do {
                let result = try await service.details(filter: query.filter, limit: pageSize + 1, offset: page * pageSize)
                guard !Task.isCancelled else { return }
                if result.isEmpty && page > 0 { store.requestPage = 0; return }
                rows = result.prefix(pageSize).map(MeasurementRow.init)
                more = result.count > pageSize
                phase = rows.isEmpty ? .empty : .ready
            } catch { if !Task.isCancelled { phase = .failed } }
        }

    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            HStack {
                if inspected != nil {
                    Button("返回请求分析") { store.requestSelection = nil }.buttonStyle(DashboardButton())
                }
                PageHeading(title: String(localized: "请求分析"), subtitle: String(localized: "按时间查看各工具的计量记录，选择一行可核对原始数值。"))
            }
            FilterChips(store: store)
            if let stats {
                MetricRibbon(items: [
                    .init(label: String(localized: "计量记录"), value: stats.records.formatted(.number.locale(AppLanguage.locale)), icon: "list.bullet.rectangle"),
                    .init(label: String(localized: "平均上下文"), value: stats.averageContext.map { $0.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(0))) } ?? "—",
                          icon: "text.alignleft", help: String(localized: "按当前筛选中提供上下文长度的 \(stats.contextSamples) 条记录计算，单位为 token。")),
                    .init(label: String(localized: "最高窗口占用"), value: RequestFormat.ratio(stats.peakWindowRatio), icon: "gauge.with.dots.needle.67percent",
                          help: String(localized: "按同时提供上下文长度和窗口容量的 \(stats.windowSamples) 条记录计算。"))
                ])
            }
            if phase == .ready {
                RequestTable(rows: rows, selected: $store.requestSelection, openSession: { row in
                    store.openSessions(from: .requests, session: .init(source: row.event.source, id: row.event.sessionID))
                })
                PagingControls(page: $store.requestPage, hasMore: more, count: rows.count, total: stats?.records, pageSize: pageSize)
            } else {
                QueryNotice(phase: store.queryService == nil ? store.query.phase : phase, noun: String(localized: "计量记录"), retry: {
                    Task { await store.retryReport(); retry += 1 }
                })
                Spacer()
            }
        }
    }

}

struct RequestTable: View {
    let rows: [MeasurementRow]
    @Binding var selected: MeasurementRow.ID?
    var openSession: ((MeasurementRow) -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            recordsTable
            if let row = rows.first(where: { $0.id == selected }) {
                Divider()
                VStack(alignment: .leading) {
                    if let openSession {
                        Button("查看会话") { openSession(row) }.buttonStyle(DashboardButton())
                    }
                    RequestInspector(detail: row.detail)
                }.frame(minWidth: 180, idealWidth: 245, maxWidth: 260)
            }
        }
    }

    private var recordsTable: some View {

        Table(rows, selection: $selected) {
            TableColumn("时间 / 工具") { row in
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.event.timestamp?.formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: AppLanguage.locale)) ?? String(localized: "时间未知"))
                        .help(row.event.timestamp?.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale)) ?? String(localized: "时间未知"))
                    Text([row.event.timestamp?.formatted(.dateTime.locale(AppLanguage.locale).month(.twoDigits).day(.twoDigits)), row.event.source.label]
                        .compactMap { $0 }.joined(separator: " · ")).font(Theme.small).foregroundStyle(Theme.muted)
                }
            }.width(min: 82, ideal: 95)
            TableColumn("模型 / Token") { row in
                Button { selected = row.id } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(ShortFormat.model(row.event.model)).lineLimit(1)
                        Text(ShortFormat.tokens(row.event.total) + (row.event.isDroidAggregate || (row.event.source == .devinDesktop && row.event.id.hasSuffix("/usage")) ? String(localized: " · 会话汇总") : row.event.source == .claude && row.event.id.hasPrefix("stats:") ? String(localized: " · Claude Code 历史汇总") : ""))
                            .font(Theme.small).foregroundStyle(Theme.muted)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).help("查看请求明细")
            }.width(min: 88, ideal: 127)
            TableColumn("输入 / 输出 / 推理") { row in
                VStack(alignment: .leading, spacing: 3) {
                    Text(String(localized: "入 \(ShortFormat.tokens(row.event.promptTokens))")).foregroundStyle(Theme.toolColor(.codex))
                    HStack(spacing: 5) {
                        Text(String(localized: "出 \(ShortFormat.tokens(row.event.output))")).foregroundStyle(Theme.good)
                        Text(String(localized: "推 \(ShortFormat.tokens(row.event.reasoning))")).foregroundStyle(Theme.warning)
                    }
                }
            }.width(min: 86, ideal: 102)
            TableColumn("上下文 / 窗口") { row in
                VStack(alignment: .leading, spacing: 3) {
                    Text(RequestFormat.ratio(RequestFormat.occupancy(row.event))).foregroundStyle(Theme.accent)
                    Text(ShortFormat.tokens(row.event.contextTokens) + " / " + ShortFormat.tokens(row.event.contextWindow))
                        .foregroundStyle(Theme.muted)
                }
            }.width(min: 78, ideal: 92)
            TableColumn("缓存命中 / 读 / 写") { row in
                VStack(alignment: .leading, spacing: 3) {
                    Text(RequestFormat.ratio(row.event.cacheHitRatio))
                    Text(ShortFormat.tokens(row.event.cacheRead) + " / " + ShortFormat.tokens(row.event.cacheWrite))
                        .foregroundStyle(Theme.muted)
                }
            }.width(min: 83, ideal: 101)
            TableColumn("首 token / 耗时") { row in
                VStack(alignment: .leading, spacing: 3) {
                    Text(timing(row.event.firstTokenMS, turn: row.event.turnFirstTokenMS))
                    Text(timing(row.event.durationMS, turn: row.event.turnDurationMS)).foregroundStyle(Theme.muted)
                }
            }.width(min: 75, ideal: 89)
            TableColumn("输出速度") { row in
                if let speed = row.event.outputRate {
                    Text(RequestFormat.speed(speed))
                } else if let speed = row.event.turnOutputRate {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(RequestFormat.speed(speed))
                        Text("回合均速").foregroundStyle(Theme.muted)
                    }
                } else { Text("—") }
            }.width(min: 65, ideal: 76)
            TableColumn("估值 / 结果") { row in
                VStack(alignment: .leading, spacing: 3) {
                    Text(RequestFormat.cost(row.detail)).help(([row.detail.estimate.map { $0.sourceURL.absoluteString + " · " + windowDate($0.effectiveFrom) }].compactMap { $0 } + row.detail.money.notes).joined(separator: "\n"))
                    Text(RequestFormat.outcome(row.event.outcome)).foregroundStyle(Theme.muted)
                }
            }.width(min: 63, ideal: 122)
        }.ledgerTableStyle(minimumRowHeight: 44).font(Theme.small.monospacedDigit())
    }

    private func timing(_ request: Double?, turn: Int?) -> String {
        if let request { return ShortFormat.latency(request) }
        if let turn { return String(localized: "回合 \(ShortFormat.latency(Double(turn)))") }
        return "—"
    }
}
