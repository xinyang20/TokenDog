import SwiftUI
import TokenDogCore

private struct ModelRow: Identifiable, Equatable {
    let group: LedgerGroup
    let rates: [MoneyEstimate]
    let pricesLoaded: Bool
    let rateDetail: String
    init(_ group: LedgerGroup, routes: [ModelRateRoute]?) {
        self.group = group
        pricesLoaded = routes != nil
        var quotes = [MoneyEstimate]()
        var descriptions = [String]()
        for route in routes ?? [] {
            let lane = [route.source.label, route.provider].compactMap { $0 }.joined(separator: " · ")
            guard let quote = PriceBook.rates(model: group.key, asOf: route.lastActive ?? .now, provider: route.provider, source: route.source) else {
                descriptions.append(lane + " · 无适用价目")
                continue
            }
            quotes.append(quote)
            let read = quote.cacheReadPerMillion.map { $0.formatted() } ?? "未知"
            let write = quote.cacheWritePerMillion.map { $0.formatted() } ?? "未知"
            descriptions.append("\(lane) · \(Self.price(quote)) · 缓存读 \(read) / 写 \(write)\n\(quote.sourceURL.absoluteString)")
        }
        rates = quotes
        rateDetail = descriptions.joined(separator: "\n")
    }
    var id: String { group.key }
    var name: String { ShortFormat.model(group.displayName) }
    var sources: String { group.sources.map(\.label).joined(separator: "、") }
    var token: Int { group.totals.tokens }
    var amount: Double { group.totals.usd }
    var missing: Int { max(0, token - group.totals.pricedTokens) }
    var state: String {
        if !pricesLoaded { return "正在读取单价" }
        if group.totals.pricedEvents == 0 { return rates.isEmpty ? "缺适用价目" : "有单价 · 缺计量" }
        if group.totals.pricedEvents < group.totals.events { return "部分可估" }
        if group.totals.carriedTokens > 0 { return "沿用" }
        return "已定价"
    }
    static func price(_ rates: MoneyEstimate) -> String {
        "\(rates.currency) \(rates.inputPerMillion.formatted()) / \(rates.outputPerMillion.formatted())"
    }
    var price: String {
        let values = Set(rates.map(Self.price)).sorted()
        guard let first = values.first else { return "—" }
        return values.count == 1 ? first : first + " 等\(values.count)档"
    }
}

struct ModelsView: View {
    @ObservedObject var store: DesktopStore
    @ObservedObject private var query: ViewQueries
    @State private var search = ""
    @State private var onlyMissing = false
    @State private var editing: ModelRow?
    @State private var modelRows: [ModelRow] = []
    @State private var shownFilter: LedgerFilter?
    @State private var retry = 0
    @State private var routeError = false
    private struct RateRequest: Equatable {
        let report: ViewQueries.ReportKey?
        let retry: Int
    }
    init(store: DesktopStore) {
        self.store = store
        query = store.query
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            PageHeading(title: "模型", subtitle: "查看模型分布、计价覆盖以及事件发生时适用的单价")
            FilterChips(store: store)
            if shownFilter != store.filter.ledger() || query.phase == .empty {
                QueryNotice(phase: query.phase == .ready ? .loading : query.phase, noun: "模型", retry: refresh)
                Spacer()
            } else {
                if let totals = query.dashboard?.totals {
                    MetricRibbon(items: [
                        .init(label: "模型数量", value: String(query.dashboard?.models.count ?? 0), icon: "cpu.fill"),
                        .init(label: "已定价 Token 覆盖率", value: totals.coverage, icon: "checkmark.circle.fill"),
                        .init(label: "未估值 Token", value: ShortFormat.tokens(max(0, totals.tokens - totals.pricedTokens)), icon: "tag", help: max(0, totals.tokens - totals.pricedTokens).formatted())])
                }
                HStack {
                    SearchBox(query: $search, prompt: "搜索模型")
                    if routeError || query.phase == .failed {
                        Button("读取失败 · 重试") {
                            if query.phase == .failed { refresh() } else { retry += 1 }
                        }.buttonStyle(.link).help("暂时无法刷新，已保留最近的模型数据")
                    }
                    Toggle("仅看有缺口的模型", isOn: $onlyMissing).toggleStyle(.switch).controlSize(.small)
                }
                ModelPriceTable(modelRows: modelRows, search: search, onlyMissing: onlyMissing,
                                knownTokens: query.dashboard?.totals.tokens ?? 0, editing: $editing)
                    .equatable()
            }
        }.padding(Theme.pagePadding).background(Theme.background)
            .sheet(item: $editing) { r in ManualPriceForm(store: store, model: r.group.key) }
            .task(id: RateRequest(report: query.completedReport, retry: retry)) { await loadRates() }
    }
    private func loadRates() async {
        guard let service = store.queryService, let report = query.completedReport, let groups = query.dashboard?.models,
              query.phase == .ready, report.filter == store.filter.ledger() else { return }
        do {
            let routes = try await service.modelRateRoutes(report.filter)
            guard !Task.isCancelled, query.completedReport == report else { return }
            let updated = groups.map { ModelRow($0, routes: routes[$0.key] ?? []) }
            if updated != modelRows { modelRows = updated }
            if shownFilter != report.filter { shownFilter = report.filter }
            if routeError { routeError = false }
        } catch {
            guard !Task.isCancelled, query.completedReport == report else { return }
            if shownFilter != report.filter {
                modelRows = groups.map { ModelRow($0, routes: nil) }
                shownFilter = report.filter
            }
            routeError = true
        }
    }
    private func refresh() {
        Task { await store.retryReport() }
    }
}

private struct ModelPriceTable: View, Equatable {
    let modelRows: [ModelRow]
    let search: String
    let onlyMissing: Bool
    let knownTokens: Int
    @Binding var editing: ModelRow?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.search == rhs.search && lhs.onlyMissing == rhs.onlyMissing
            && lhs.knownTokens == rhs.knownTokens && lhs.modelRows == rhs.modelRows
    }

    @State private var sorts = [
        KeyPathComparator(\ModelRow.missing, order: .reverse),
        KeyPathComparator(\ModelRow.token, order: .reverse),
    ]
    private var rows: [ModelRow] {
        modelRows.filter { r in
            (!onlyMissing || r.group.totals.pricedEvents < r.group.totals.events)
                && (search.isEmpty || r.name.localizedCaseInsensitiveContains(search))
        }.sorted(using: sorts + [KeyPathComparator(\ModelRow.id)])
    }
    var body: some View {
        let visibleRows = rows
        Table(visibleRows, sortOrder: $sorts) {
            TableColumn("模型", value: \.name) { r in
                Text(r.name).font(Theme.label.weight(.medium)).lineLimit(1)
            }.width(min: 100, ideal: 175)
            TableColumn("工具", value: \.sources).width(min: 64, ideal: 105)
            TableColumn("Token", value: \.token) { r in
                Text(r.group.totals.tokenText).monospacedDigit().help(r.token.formatted())
            }.width(min: 48, ideal: 75)
            TableColumn("估值", value: \.amount) { r in Text(r.group.totals.costText).monospacedDigit()
            }.width(min: 48, ideal: 75)
            TableColumn("参考单价 / 百万 · 入 / 出", value: \.price) { row in
                Text(row.price).monospacedDigit().lineLimit(1).help(row.rateDetail)
            }.width(min: 105, ideal: 150)
            TableColumn("价格状态", value: \.state) { r in
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.state).foregroundStyle(r.missing > 0 ? Theme.warning : Theme.accent)
                    if r.group.totals.pricedEvents < r.group.totals.events {
                        Text(reason(r)).font(Theme.small).foregroundStyle(Theme.muted).lineLimit(1).help(
                            reason(r))
                    }
                }.frame(height: 38, alignment: .leading)
            }.width(min: 85, ideal: 145)
            TableColumn("操作") { r in
                if r.pricesLoaded, r.rates.isEmpty, !["未知", "模型未知", "", "codex-auto-review"].contains(r.group.key) {
                    Button("填写价格") { editing = r }.buttonStyle(.link)
                } else {
                    Text("—").foregroundStyle(Theme.muted)
                }
            }.width(min: 58, ideal: 78)
        }.ledgerTableStyle(minimumRowHeight: 46)
            .overlay { if visibleRows.isEmpty { Text("没有匹配的模型").foregroundStyle(Theme.muted) } }
    }
    private func reason(_ r: ModelRow) -> String {
        let known = knownTokens
        let pct = known > 0 ? Double(r.missing) / Double(known) : 0
        let reason = r.group.unpricedReasons.max(by: { $0.value < $1.value })?.key ?? "缺计量字段"
        return "\(reason) · 总 token 的 \(pct.formatted(.percent.precision(.fractionLength(1))))"
    }
}

private struct ManualPriceForm: View {
    @ObservedObject var store: DesktopStore
    let model: String
    @Environment(\.dismiss) private var dismiss
    @State private var input = ""
    @State private var output = ""
    @State private var read = ""
    @State private var write = ""
    @State private var currency = "USD"
    @State private var since = Date()
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            PageHeading(title: "填写模型价格", subtitle: ShortFormat.model(model))
            Text("每百万 token 的价格。缓存单价未公开时留空，只有明确免费时才填 0。").font(Theme.label).foregroundStyle(Theme.muted)
            Grid(alignment: .leading) {
                GridRow {
                    Text("币种")
                    Picker("币种", selection: $currency) {
                        Text("美元").tag("USD")
                        Text("人民币").tag("CNY")
                    }.labelsHidden()
                }
                GridRow {
                    Text("未缓存输入")
                    TextField("必填", text: $input)
                }
                GridRow {
                    Text("输出")
                    TextField("必填", text: $output)
                }
                GridRow {
                    Text("缓存读取")
                    TextField("选填", text: $read)
                }
                GridRow {
                    Text("缓存写入")
                    TextField("选填", text: $write)
                }
                GridRow {
                    Text("生效日期")
                    CalendarField("生效日期", selection: $since, includesTime: false, latest: .now, showsLabel: false)
                }
            }
            if let error { Text(error).foregroundStyle(Theme.danger).font(Theme.small) }
            HStack {
                Button("取消") { dismiss() }
                Spacer()
                Button("保存并重新估值") { Task { await save() } }.disabled(busy)
            }
        }.padding(22).frame(width: 400)
    }
    private func amount(_ s: String) -> Decimal? {
        let text = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.range(of: #"^(?:\d+(?:\.\d*)?|\.\d+)$"#, options: .regularExpression) != nil,
            let n = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !n.isNaN, n >= 0
        else { return nil }
        return n
    }
    private func save() async {
        guard let i = amount(input), let o = amount(output), read.isEmpty || amount(read) != nil,
            write.isEmpty || amount(write) != nil
        else {
            error = "请填写非负的十进制价格。"
            return
        }
        guard let s = store.queryService else { return }
        busy = true
        defer { busy = false }
        do {
            try PriceBook.saveManual(
                model: model, input: i, output: o, read: amount(read), write: amount(write),
                currency: currency, since: since)
            try await s.reprice()
            try await store.reload()
            dismiss()
        } catch { self.error = "价目未能保存。请核对模型和单价；已有官方价目的模型由内置价目维护。" }
    }
}
