import SwiftUI
import TokenDogCore

struct MeasurementRow: Identifiable {
    struct ID: Hashable { let source: SourceKind; let event: String }
    let detail: LedgerDetail
    var event: UsageEvent { detail.event }
    var id: ID { ID(source: event.source, event: event.id) }
}

extension TableSort where Key == LedgerDetailSortKey {
    static var recent: Self { Self(key: .time) }
    var ledger: LedgerDetailSort { LedgerDetailSort(key, ascending: ascending) }
}

struct RequestAnalyticsView: View {
    @ObservedObject var store: DesktopStore
    @State private var rows: [MeasurementRow] = []
    @State private var stats: RequestStatistics?
    private var page: Int { store.requestPage }
    @State private var phase = QueryPhase.loading
    @State private var more = false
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
        let sort: TableSort<LedgerDetailSortKey>
    }
    private struct Position: Hashable {
        let page: Int
        let key: LedgerDetailSortKey
        let ascending: Bool
    }

    var body: some View {
        let query = Query(filter: store.filter.ledger(), revision: store.revision, retry: retry,
                          service: store.queryService.map(ObjectIdentifier.init))
        overview(query)
        .padding(Theme.pagePadding).background(Theme.background)
        .onChange(of: store.filter) { store.requestPage = 0; store.requestSelection = nil }
        .onChange(of: store.requestSort) { store.requestPage = 0 }
        .task(id: query) {
            guard let service = store.queryService else { stats = nil; return }
            do {
                let value = try await service.requestStatistics(query.filter)
                if !Task.isCancelled { stats = value }
            } catch { if !Task.isCancelled { stats = nil } }
        }
        .task(id: PageQuery(query: query, page: page, sort: store.requestSort)) {
            guard let service = store.queryService else { phase = store.query.phase; return }
            do {
                let result = try await service.details(filter: query.filter, sort: store.requestSort.ledger, limit: pageSize + 1, offset: page * pageSize)
                guard !Task.isCancelled else { return }
                if result.isEmpty && page > 0 { store.requestPage = 0; return }
                rows = result.prefix(pageSize).map(MeasurementRow.init)
                more = result.count > pageSize
                phase = rows.isEmpty ? .empty : .ready
            } catch { if !Task.isCancelled { phase = .failed } }
        }
    }

    private func overview(_ query: Query) -> some View {
        // The overview already measured the same selection. Its medians are shown once they match this page's filter.
        let report = store.query.completedReport?.filter == query.filter ? store.query.dashboard : nil
        return VStack(alignment: .leading, spacing: Theme.spacing) {
            PageHeading(title: String(localized: "请求分析"), subtitle: String(localized: "逐条查看各工具的计量记录。点击列名排序，选择一行核对原始数值。"))
            FilterChips(store: store)
            if let stats {
                MetricRibbon(items: [
                    .init(label: String(localized: "计量记录"), value: stats.records.formatted(.number.locale(AppLanguage.locale)), icon: "list.bullet.rectangle"),
                    .init(label: String(localized: "缓存命中率"), value: RequestFormat.ratio(stats.cacheHitRatio), icon: "scope",
                          help: String(localized: "缓存读取 \(stats.cacheRead.formatted(.number.locale(AppLanguage.locale))) / 输入 \(stats.promptTokens.formatted(.number.locale(AppLanguage.locale)))（含缓存）")),
                    .init(label: String(localized: "平均上下文"), value: stats.averageContext.map { $0.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(0))) } ?? "—",
                          icon: "text.alignleft", help: String(localized: "按当前筛选中提供上下文长度的 \(stats.contextSamples) 条记录计算，单位为 token。")),
                    .init(label: String(localized: "最高窗口占用"), value: RequestFormat.ratio(stats.peakWindowRatio), icon: "gauge.with.dots.needle.67percent",
                          help: String(localized: "按同时提供上下文长度和窗口容量的 \(stats.windowSamples) 条记录计算。")),
                    .init(label: String(localized: "首 token 中位数"), value: ShortFormat.latency(report?.medianFirstTokenMS), icon: "timer"),
                    .init(label: String(localized: "输出速度中位数"), value: ShortFormat.speed(report?.medianSpeed), icon: "bolt")
                ])
            }
            if phase == .ready {
                RequestTable(rows: rows, selected: $store.requestSelection, sort: $store.requestSort,
                             position: Position(page: page, key: store.requestSort.key, ascending: store.requestSort.ascending), openSession: { row in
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

/// The request list with the measurements of the selected request beside it.
struct RequestTable: View {
    let rows: [MeasurementRow]
    @Binding var selected: MeasurementRow.ID?
    @Binding var sort: TableSort<LedgerDetailSortKey>
    var position: AnyHashable = 0
    var openSession: ((MeasurementRow) -> Void)?
    /// The chosen request stays open when a new order or newly read usage moves its row to another page.
    @State private var retained: MeasurementRow?

    var body: some View {
        GeometryReader { area in
            let inspected = rows.first { $0.id == selected } ?? (retained?.id == selected ? retained : nil)
            HStack(spacing: 12) {
                DataTable(rows: rows, columns: Self.columns, sort: $sort, selection: $selected, position: position)
                if let inspected {
                    RequestInspector(detail: inspected.detail, openSession: openSession.map { open in { open(inspected) } }) { selected = nil }
                        .frame(width: RequestInspector.width(in: area.size.width))
                }
            }
        }
        .onChange(of: selected, initial: true) { retain() }
        .onChange(of: rows.map(\.id)) { retain() }
    }

    private func retain() {
        if let row = rows.first(where: { $0.id == selected }) { retained = row }
        else if retained?.id != selected { retained = nil }
    }

    private typealias Column = DataColumn<MeasurementRow, LedgerDetailSortKey>
    private typealias Title = ColumnTitle<LedgerDetailSortKey>

    private static func stamp(_ date: Date) -> String {
        date.formatted(.dateTime.locale(AppLanguage.locale).month(.twoDigits).day(.twoDigits)) + " "
            + date.formatted(Date.FormatStyle(date: .omitted, time: .standard, locale: AppLanguage.locale))
    }
    /// The width of a date and time in the current language, so the first column never cuts one short.
    private static let stampWidth: CGFloat = {
        let sample = stamp(Date(timeIntervalSince1970: 1_798_732_799))
        return ceil((sample as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)]).width) + 4
    }()

    // Each header line names the cell line below it, and each name orders the list by that value.
    private static let columns: [Column] = [
        Column("time", [[Title(String(localized: "时间"), .time)], [Title(String(localized: "工具"), .tool, ascendingFirst: true)]],
               min: max(96, stampWidth), ideal: max(112, stampWidth + 12)) { row in
            let date = row.event.timestamp
            CellLines(top: date.map(stamp) ?? String(localized: "时间未知"), bottom: row.event.source.label,
                      help: date?.formatted(Date.FormatStyle(date: .long, time: .standard, locale: AppLanguage.locale)) ?? "")
        },
        Column("model", [[Title(String(localized: "模型"), .model, ascendingFirst: true)], [Title("Token", .tokens)]], min: 108, ideal: 196) { row in
            let event = row.event
            let summary = event.isDroidAggregate || (event.source == .devinDesktop && event.id.hasSuffix("/usage")) ? String(localized: " · 会话汇总")
                : event.source == .claude && event.id.hasPrefix("stats:") ? String(localized: " · Claude Code 历史汇总") : ""
            CellLines(top: ShortFormat.model(event.model), bottom: ShortFormat.tokens(event.total) + summary, truncation: .middle,
                      help: ShortFormat.model(event.model) + "\n" + RequestFormat.count(event.total) + " token")
        },
        Column("io", [[Title(String(localized: "输入"), .prompt)], [Title(String(localized: "输出"), .output), Title(String(localized: "推理"), .reasoning)]],
               min: 84, ideal: 104, rank: 6) { row in
            let event = row.event
            CellLines(top: ShortFormat.tokens(event.promptTokens),
                      bottom: ShortFormat.tokens(event.output) + (event.reasoning.map { " / " + ShortFormat.tokens($0) } ?? ""),
                      help: [(String(localized: "输入长度（含缓存）"), event.promptTokens), (String(localized: "输出长度（含推理）"), event.output),
                             (String(localized: "推理长度"), event.reasoning)].map { $0.0 + " " + RequestFormat.count($0.1) }.joined(separator: "\n"))
        },
        Column("context", [[Title(String(localized: "窗口占用"), .occupancy)], [Title(String(localized: "上下文"), .context), Title(String(localized: "窗口"), .window)]],
               min: 88, ideal: 104, rank: 3) { row in
            let event = row.event, ratio = RequestFormat.occupancy(event)
            CellLines(top: RequestFormat.ratio(ratio),
                      bottom: ShortFormat.tokens(event.contextTokens) + (event.contextWindow.map { " / " + ShortFormat.tokens($0) } ?? ""),
                      tone: RequestFormat.occupancyTone(ratio),
                      help: String(localized: "上下文 / 窗口容量") + " " + RequestFormat.count(event.contextTokens) + " / " + RequestFormat.count(event.contextWindow))
        },
        Column("cache", [[Title(String(localized: "缓存命中率"), .cacheHit)], [Title(String(localized: "读"), .cacheRead), Title(String(localized: "写"), .cacheWrite)]],
               min: 88, ideal: 104, rank: 4) { row in
            let event = row.event
            CellLines(top: RequestFormat.ratio(event.cacheHitRatio), bottom: ShortFormat.tokens(event.cacheRead) + " / " + ShortFormat.tokens(event.cacheWrite),
                      help: String(localized: "缓存读取 / 写入") + " " + RequestFormat.count(event.cacheRead) + " / " + RequestFormat.count(event.cacheWrite))
        },
        Column("timing", [[Title(String(localized: "首 token"), .firstToken)], [Title(String(localized: "耗时"), .duration)]], min: 70, ideal: 88, rank: 2) { row in
            CellLines(top: timing(row.event.firstTokenMS, turn: row.event.turnFirstTokenMS), bottom: timing(row.event.durationMS, turn: row.event.turnDurationMS))
        },
        Column("speed", [[Title(String(localized: "输出速度"), .speed)]], min: 78, ideal: 92, rank: 1) { row in
            if let speed = row.event.outputRate { CellLines(top: RequestFormat.speed(speed)) }
            else if let speed = row.event.turnOutputRate { CellLines(top: RequestFormat.speed(speed), bottom: String(localized: "回合均速")) }
            else { CellLines(top: "—") }
        },
        Column("cost", [[Title(String(localized: "估值"), .cost)], [Title(String(localized: "结果"), .outcome), Title(String(localized: "价目"))]], min: 72, ideal: 116, rank: 5) { row in
            CostCell(detail: row.detail)
        },
    ]

    private static func timing(_ request: Double?, turn: Int?) -> String {
        if let request { return ShortFormat.latency(request) }
        if let turn { return String(localized: "回合 \(ShortFormat.latency(Double(turn)))") }
        return "—"
    }
}

/// A table cell with a primary line and an optional quieter second line.
struct CellLines: View {
    let top: String
    var bottom = ""
    var tone: Color?
    var truncation = Text.TruncationMode.tail
    var help = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(top).font(Theme.label.monospacedDigit()).foregroundStyle(tone ?? (top == "—" ? Theme.muted : Theme.ink))
                .lineLimit(1).truncationMode(truncation)
            if !bottom.isEmpty { Text(bottom).font(Theme.small.monospacedDigit()).foregroundStyle(Theme.muted).lineLimit(1) }
        }.help(help)
    }
}

private struct CostCell: View {
    let detail: LedgerDetail

    var body: some View {
        let outcome = detail.event.outcome
        VStack(alignment: .leading, spacing: 3) {
            if let terms = detail.estimate {
                let tier = CoreLanguage.display(terms.tier)
                Text(detail.money.marked(compact: true)).font(Theme.label.monospacedDigit()).foregroundStyle(Theme.ink).lineLimit(1)
                (Text(outcome.map { RequestFormat.outcome($0) + " · " } ?? "").foregroundStyle(RequestFormat.outcomeTone(outcome)) + Text(tier).foregroundStyle(Theme.muted))
                    .font(Theme.small).lineLimit(1)
            } else {
                Text("未估值").font(Theme.label).foregroundStyle(Theme.warning).lineLimit(1)
                (Text(outcome.map { RequestFormat.outcome($0) + " · " } ?? "").foregroundStyle(RequestFormat.outcomeTone(outcome))
                    + Text(detail.unpricedReason.map(CoreLanguage.display) ?? "").foregroundStyle(Theme.muted)).font(Theme.small).lineLimit(1)
            }
        }
        .help(([detail.estimate.map { CoreLanguage.display($0.tier) } ?? detail.unpricedReason.map(CoreLanguage.display),
                detail.estimate.map { $0.sourceURL.absoluteString + " · " + windowDate($0.effectiveFrom) },
                outcome.map { String(localized: "请求结果") + " " + RequestFormat.outcome($0) }].compactMap { $0 } + detail.money.notes).joined(separator: "\n"))
    }
}
