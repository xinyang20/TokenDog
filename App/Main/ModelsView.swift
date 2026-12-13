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
            let provider = route.provider.flatMap { $0.lowercased() == route.source.label.lowercased() ? nil : $0 }
            let lane = [route.source.label, provider].compactMap { $0 }.joined(separator: " · ")
            guard let quote = PriceBook.rates(model: group.key, asOf: route.lastActive ?? .now, provider: route.provider, source: route.source) else {
                descriptions.append(String(localized: "\(lane) · 无适用价目"))
                continue
            }
            quotes.append(quote)
            let read = quote.cacheReadPerMillion.map { $0.formatted(.number.locale(AppLanguage.locale)) } ?? String(localized: "未知")
            let write = quote.cacheWritePerMillion.map { $0.formatted(.number.locale(AppLanguage.locale)) } ?? String(localized: "未知")
            descriptions.append(String(localized: "\(lane) · \(Self.price(quote)) · 缓存读 \(read) / 写 \(write)\n\(windowDate(quote.effectiveFrom)) · \(quote.sourceURL.absoluteString)"))
        }
        rates = quotes
        var seen = Set<String>()
        rateDetail = descriptions.filter { seen.insert($0).inserted }.joined(separator: "\n")
    }
    var id: String { group.key }
    var name: String { ShortFormat.model(group.key) }
    var sources: String { group.sources.map(\.label).joined(separator: "、") }
    var token: Int { group.totals.tokens }
    var amount: Double { group.totals.comparableAmount ?? 0 }
    var missing: Int { max(0, token - group.totals.pricedTokens) }
    var defaultTierNotes: String { TariffDefault.notes(in: group.totals.money).joined(separator: " · ") }
    var state: String {
        if !pricesLoaded { return String(localized: "正在读取单价") }
        if group.totals.pricedEvents == 0 { return rates.isEmpty ? String(localized: "缺适用价目") : String(localized: "有单价 · 缺计量") }
        let tiers = Set(group.totals.money.map { bucket in
            TariffDefault.applies(to: bucket.tier) ? String(localized: "官方价目") : CoreLanguage.display(bucket.tier)
        }).sorted().joined(separator: " / ")
        if group.totals.pricedEvents < group.totals.events { return String(localized: "部分可估 · \(tiers)") }
        return tiers + (group.totals.carriedTokens > 0 ? String(localized: " · 沿用") : "")
    }
    static func price(_ rates: MoneyEstimate) -> String {
        String(localized: "\(CoreLanguage.display(rates.tier)) · \(rates.currency) \(rates.inputPerMillion.formatted(.number.locale(AppLanguage.locale))) / \(rates.outputPerMillion.formatted(.number.locale(AppLanguage.locale)))")
    }
    var price: String {
        let values = Set(rates.map(Self.price)).sorted()
        guard let first = values.first else { return "—" }
        return values.count == 1 ? first : first + String(localized: " 等\(values.count)档")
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
    @State private var matrix: [SourceModelUsage] = []
    @State private var expanded: String?
    @State private var phase = QueryPhase.loading
    @State private var matrixKey: RateRequest?
    private struct RateRequest: Equatable {
        var filter: LedgerFilter
        let revision: Int
        let service: ObjectIdentifier?
        let retry: Int
    }
    init(store: DesktopStore) {
        self.store = store
        query = store.query
    }
    var body: some View {
        // The split view probes its detail's ideal size before it assigns a viewport.
        // Keep wrapped card heights and the table inside that viewport.
        GeometryReader { viewport in
            content.frame(width: viewport.size.width, height: viewport.size.height, alignment: .topLeading)
        }
        .sheet(item: $editing) { r in ManualPriceForm(store: store, model: r.group.key) }
        .task(id: request) { await loadRates(request) }
    }
    private var content: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            PageHeading(title: String(localized: "模型"), subtitle: String(localized: "查看模型分布、计价覆盖以及事件发生时适用的单价"))
            FilterChips(store: store)
            if !matrix.isEmpty { sourceCards }
            if shownFilter != store.filter.ledger() || phase == .empty {
                QueryNotice(phase: store.queryService == nil ? query.phase : phase == .ready ? .loading : phase, noun: String(localized: "模型"), retry: refresh)
                Spacer()
            } else {
                let total = modelRows.reduce(0) { $0 + $1.token }
                let priced = modelRows.reduce(0) { $0 + $1.group.totals.pricedTokens }
                MetricRibbon(items: [
                    .init(label: String(localized: "模型数量"), value: String(modelRows.count), icon: "cpu.fill"),
                    .init(label: String(localized: "已定价 Token 覆盖率"), value: total > 0 ? (Double(priced) / Double(total)).formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...1))) : "—", icon: "checkmark.circle.fill"),
                    .init(label: String(localized: "未估值 Token"), value: ShortFormat.tokens(total - priced), icon: "tag", help: (total - priced).formatted(.number.locale(AppLanguage.locale)))])
                HStack {
                    SearchBox(query: $search, prompt: String(localized: "搜索模型"))
                    if phase == .failed {
                        Button("读取失败 · 重试") {
                            refresh()
                        }.buttonStyle(.link).help("暂时无法刷新，已保留最近的模型数据")
                    }
                    Toggle("仅看有缺口的模型", isOn: $onlyMissing).toggleStyle(.switch).controlSize(.small)
                }
                ModelPriceTable(modelRows: modelRows, search: search, onlyMissing: onlyMissing, knownTokens: total,
                                usage: matrix.filter { store.filter.source == nil || $0.source == store.filter.source },
                                editing: $editing, expanded: $expanded)
            }
        }.padding(Theme.pagePadding).background(Theme.background)
    }
    private var request: RateRequest {
        RateRequest(filter: store.filter.ledger(), revision: store.revision, service: store.queryService.map(ObjectIdentifier.init), retry: retry)
    }
    private func loadRates(_ request: RateRequest) async {
        guard let service = store.queryService else { return }
        do {
            var all = request
            all.filter.source = nil
            let sourceRows = matrixKey == all ? matrix : try await service.sourceModels(all.filter)
            try Task.checkCancellation()
            let groups = try await service.groups(.model, filter: request.filter)
            try Task.checkCancellation()
            let selected = sourceRows.filter { request.filter.source == nil || $0.source == request.filter.source }
            let routes = Dictionary(grouping: selected, by: \.model).mapValues { $0.flatMap(\.routes) }
            let updated = groups.map { ModelRow($0, routes: routes[$0.key] ?? []) }
            if matrixKey != all {
                matrix = sourceRows
                matrixKey = all
            }
            if updated != modelRows { modelRows = updated }
            shownFilter = request.filter
            phase = groups.isEmpty ? .empty : .ready
        } catch {
            if !Task.isCancelled { phase = .failed }
        }
    }
    private var sourceCards: some View {
        let bySource = Dictionary(grouping: matrix, by: \.source)
        let total = matrix.reduce(0) { $0 + $1.totals.tokens }
        let sources = SourceKind.tools.filter { bySource[$0] != nil }
        return VStack(alignment: .leading, spacing: 7) {
            GeometryReader { geometry in
                HStack(spacing: 0) {
                    ForEach(sources, id: \.self) { source in
                        let sum = (bySource[source] ?? []).reduce(0) { $0 + $1.totals.tokens }
                        Theme.toolColor(source).frame(width: geometry.size.width * CGFloat(sum) / CGFloat(max(1,total)))
                    }
                }.clipShape(Capsule())
            }.frame(height: 6)
            AdaptiveCardGrid(minimumWidth: 140, columnSpacing: 8, rowSpacing: 8, uniformHeight: true) {
                ForEach([nil] + sources.map(Optional.some), id: \.self) { source in
                    let rows = source.flatMap { bySource[$0] } ?? matrix
                    let sum = rows.reduce(0) { $0 + $1.totals.tokens }
                    let priced = rows.reduce(0) { $0 + $1.totals.pricedTokens }
                    let amount = MoneyDisplay.shared.value(rows.flatMap { $0.totals.money }, total: source == nil)
                    Button {
                        store.filter.source = source
                        expanded = nil
                    } label: {
                        let selected = store.filter.source == source
                        VStack(alignment: .leading, spacing: 4) {
                            Text(source?.label ?? String(localized: "全部工具")).font(Theme.label.weight(.semibold)).lineLimit(1)
                            HStack(alignment: .firstTextBaseline, spacing: 4) {
                                Text(ShortFormat.tokens(sum) + " token").font(.system(size: 15, weight: .semibold, design: Theme.numberDesign).monospacedDigit())
                                    .lineLimit(1).minimumScaleFactor(0.8)
                                Spacer(minLength: 0)
                                Text((Double(sum) / Double(max(1,total))).formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...1))))
                                    .font(Theme.small.monospacedDigit()).foregroundStyle(Theme.muted)
                            }
                            Text(String(localized: "\((priced < sum && (amount.usd != nil || amount.cny != nil) ? "≥ " : ""))\(amount.marked(compact: true)) · \(String(Set(rows.map(\.model)).count)) 个模型"))
                                .foregroundStyle(Theme.muted)
                            Text(sum > 0 ? String(localized: "定价覆盖 \((Double(priced) / Double(sum)).formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...1))))") : String(localized: "仅有活动记录"))
                                .foregroundStyle(Theme.muted)
                        }.font(Theme.small).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                            .padding(.horizontal, 10).padding(.vertical, 8)
                            .background(selected ? Theme.selection : Theme.surface, in: RoundedRectangle(cornerRadius: 9))
                            .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(selected ? Theme.accent.opacity(0.5) : Theme.border, lineWidth: selected ? 1 : 0.7) }
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    private func refresh() {
        if store.queryService == nil { Task { await store.retryReport() } } else { retry += 1 }
    }
}

private enum ModelSortKey { case gaps, name, tool, tokens, cost, price, state }

private struct ModelPriceTable: View {
    let modelRows: [ModelRow]
    let search: String
    let onlyMissing: Bool
    let knownTokens: Int
    let usage: [SourceModelUsage]
    @Binding var editing: ModelRow?

    @Binding var expanded: String?

    // Until a column is chosen, models with a pricing gap come first and the largest follow.
    @State private var sort = TableSort(key: ModelSortKey.gaps)
    private var rows: [ModelRow] {
        let visible = modelRows.filter { r in
            (!onlyMissing || r.group.totals.pricedEvents < r.group.totals.events)
                && (search.isEmpty || r.name.localizedCaseInsensitiveContains(search))
        }
        let up = sort.ascending
        func by<T: Comparable>(_ value: (ModelRow) -> T) -> [ModelRow] {
            visible.sorted { l, r in value(l) == value(r) ? l.id < r.id : (value(l) < value(r)) == up }
        }
        func text(_ value: (ModelRow) -> String) -> [ModelRow] {
            visible.sorted { l, r in
                let order = value(l).localizedStandardCompare(value(r))
                return order == .orderedSame ? l.id < r.id : (order == .orderedAscending) == up
            }
        }
        switch sort.key {
        case .gaps: return visible.sorted { l, r in (l.missing, l.token) == (r.missing, r.token) ? l.id < r.id : (l.missing, l.token) > (r.missing, r.token) }
        case .name: return text(\.name)
        case .tool: return text(\.sources)
        case .tokens: return by(\.token)
        case .cost: return by(\.amount)
        case .price: return text(\.price)
        case .state: return text(\.state)
        }
    }
    private typealias Column = DataColumn<ModelRow, ModelSortKey>
    private typealias Title = ColumnTitle<ModelSortKey>
    private var columns: [Column] {
        [
            Column("model", [[Title(String(localized: "模型"), .name, ascendingFirst: true)]], min: 132, ideal: 205) { r in
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                        .rotationEffect(.degrees(expanded == r.id ? 90 : 0)).frame(width: 12)
                    Text(r.name).font(Theme.label.weight(.medium)).lineLimit(1).truncationMode(.middle).help(r.name)
                }
                .accessibilityLabel(r.name).accessibilityHint(expanded == r.id ? String(localized: "收起详情") : String(localized: "展开详情"))
            },
            Column("tool", [[Title(String(localized: "工具"), .tool, ascendingFirst: true)]], min: 64, ideal: 110, rank: 1) { r in
                Text(r.sources).lineLimit(1).help(r.sources)
            },
            Column("tokens", [[Title("Token", .tokens)]], min: 58, ideal: 78) { r in
                Text(r.group.totals.tokenText).monospacedDigit().lineLimit(1).help(r.token.formatted(.number.locale(AppLanguage.locale)))
            },
            Column("cost", [[Title(String(localized: "估值"), .cost)]], min: 58, ideal: 78) { r in
                Text(r.group.totals.costText(compact: true)).monospacedDigit().lineLimit(1)
            },
            Column("price", [[Title(String(localized: "参考单价 / 百万 · 入 / 出"), .price, ascendingFirst: true)]], min: 118, ideal: 160, rank: 2) { row in
                Text(row.price).monospacedDigit().lineLimit(1).help(row.rateDetail)
            },
            Column("state", [[Title(String(localized: "价格状态"), .state, ascendingFirst: true)]], min: 96, ideal: 150) { r in
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.defaultTierNotes.isEmpty ? r.state : r.defaultTierNotes).lineLimit(1)
                        .foregroundStyle(r.missing > 0 ? Theme.warning : Theme.accent)
                        .help([r.state, r.defaultTierNotes].filter { !$0.isEmpty }.joined(separator: " · "))
                    if r.group.totals.pricedEvents < r.group.totals.events {
                        Text(reason(r)).font(Theme.small).foregroundStyle(Theme.muted).lineLimit(1).help(
                            reason(r))
                    }
                }
            },
            Column("action", [[Title(String(localized: "操作"))]], min: 58, ideal: 78) { r in
                if r.pricesLoaded, !["未知", "模型未知", "", "codex-auto-review"].contains(r.group.key) {
                    Button("填写价格") { editing = r }.buttonStyle(.link)
                } else {
                    Text("—").foregroundStyle(Theme.muted)
                }
            },
        ]
    }
    var body: some View {
        DataTable(rows: rows, columns: columns, sort: $sort, expanded: expanded, rowHeight: 46, emptyText: String(localized: "没有匹配的模型"),
                  activate: { r in withAnimation(Theme.animation) { expanded = expanded == r.id ? nil : r.id } },
                  detail: { r in AnyView(ModelBreakdown(row: r, usage: usage.filter { $0.model == r.id })) })
            .font(Theme.label)
    }
    private func reason(_ r: ModelRow) -> String {
        let known = knownTokens
        let pct = known > 0 ? Double(r.missing) / Double(known) : 0
        let reason = r.group.unpricedReasons.max(by: { $0.value < $1.value }).map { CoreLanguage.display($0.key) } ?? String(localized: "缺计量字段")
        return String(localized: "总 token 的 \(pct.formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(1)))) · \(reason)")
    }
}

/// What one model consumed through each tool, shown under its row together with the unit prices that applied.
private struct ModelBreakdown: View {
    let row: ModelRow
    let usage: [SourceModelUsage]

    var body: some View {
        let parts = TokenComposition.parts(row.group.totals)
        let sum = parts.reduce(0) { $0 + $1.1 }
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 6) {
                TokenComposition(totals: row.group.totals, showLegend: false)
                HStack(spacing: 14) {
                    ForEach(parts.indices, id: \.self) { index in
                        HStack(spacing: 5) {
                            Circle().fill(parts[index].2).frame(width: 7, height: 7).accessibilityHidden(true)
                            Text(parts[index].0).foregroundStyle(Theme.muted)
                            Text(sum > 0 ? (Double(parts[index].1) / Double(sum)).formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...1))) : "—")
                                .monospacedDigit().help(parts[index].1.formatted(.number.locale(AppLanguage.locale)))
                        }
                    }
                }.font(Theme.small)
            }
            UsageBreakdown(title: String(localized: "工具"), entries: usage.sorted { $0.totals.tokens > $1.totals.tokens }.map { item in
                let totals = item.totals
                return .init(id: item.id, name: item.source.label, source: item.source, tokens: totals.known == 0 ? nil : totals.tokens,
                             input: totals.input, output: totals.output, cacheRead: totals.cacheRead, cacheWrite: totals.cacheWrite, reasoning: totals.reasoning,
                             value: totals.costText(compact: true), valueHelp: totals.priceComposition)
            }, valueTitle: String(localized: "估值"))
            if !row.rateDetail.isEmpty {
                Text(row.rateDetail).font(Theme.small).foregroundStyle(Theme.muted).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.leading, 18)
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
            PageHeading(title: String(localized: "填写模型价格"), subtitle: ShortFormat.model(model))
            Text("仅在官方价目不适用时使用。每百万 token 的价格。缓存单价未公开时留空，只有明确免费时才填 0。").font(Theme.label).foregroundStyle(Theme.muted)
            Grid(alignment: .leading) {
                GridRow {
                    Text("币种")
                    ThemedPicker("币种", selection: $currency, values: ["USD", "CNY"]) {
                        $0 == "USD" ? String(localized: "美元") : String(localized: "人民币")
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
                    CalendarField(String(localized: "生效日期"), selection: $since, includesTime: false, latest: .now, showsLabel: false)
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
            error = String(localized: "请填写非负的十进制价格。")
            return
        }
        guard let s = store.queryService else { return }
        busy = true
        defer { busy = false }
        do {
            try PriceBook.saveManual(
                model: model, input: i, output: o, read: amount(read), write: amount(write),
                currency: currency, since: since)
            try await s.repriceChanged()
            try await store.reload()
            dismiss()
        } catch { self.error = String(localized: "价目未能保存。请核对模型和单价。") }
    }
}
