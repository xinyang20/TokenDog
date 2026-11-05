import SwiftUI
import TokenDogCore

private struct ModelRow: Identifiable {
    let group: LedgerGroup
    let rates: MoneyEstimate?
    init(_ group: LedgerGroup) {
        self.group = group
        let route: String? = switch group.sources {
        case [.cursor]: "cursor"
        case [.devinCLI]: "devin"
        default: nil
        }
        rates = PriceBook.rates(model: group.key, asOf: group.lastActive ?? .now, provider: route)
    }
    var id: String { group.key }
    var name: String { ShortFormat.model(group.displayName) }
    var sources: String { group.sources.map(\.label).joined(separator: "、") }
    var token: Int { group.totals.tokens }
    var amount: Double { group.totals.usd }
    var missing: Int { max(0, token - group.totals.pricedTokens) }
    var state: String {
        if rates == nil && group.totals.pricedEvents == 0 { return "无价目" }
        if group.totals.pricedEvents < group.totals.events { return "部分可估" }
        if group.totals.carriedTokens > 0 { return "沿用" }
        return "已定价"
    }
    var price: String {
        guard let rates else { return "—" }
        return
            "\(rates.currency) \(rates.inputPerMillion.formatted()) / \(rates.outputPerMillion.formatted())"
    }
}

struct ModelsView: View {
    @ObservedObject var store: DesktopStore
    @ObservedObject private var query: ViewQueries
    @State private var search = ""
    @State private var onlyMissing = false
    @State private var editing: ModelRow?
    @State private var sorts = [
        KeyPathComparator(\ModelRow.missing, order: .reverse),
        KeyPathComparator(\ModelRow.token, order: .reverse),
    ]
    init(store: DesktopStore) {
        self.store = store
        query = store.query
    }
    private var rows: [ModelRow] {
        (query.dashboard?.models ?? []).map(ModelRow.init).filter { r in
            (!onlyMissing || r.group.totals.pricedEvents < r.group.totals.events)
                && (search.isEmpty || r.name.localizedCaseInsensitiveContains(search))
        }.sorted(using: sorts)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            PageHeading(title: "模型", subtitle: "查看模型分布、计价覆盖以及事件发生时适用的单价")
            FilterChips(store: store)
            if query.phase != .ready {
                QueryNotice(phase: query.phase, noun: "模型", retry: refresh)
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
                    Toggle("仅看有缺口的模型", isOn: $onlyMissing).toggleStyle(.switch).controlSize(.small)
                }
                Table(rows, sortOrder: $sorts) {
                    TableColumn("模型", value: \.name) { r in
                        Text(r.name).font(Theme.label.weight(.medium)).lineLimit(1)
                    }.width(min: 100, ideal: 175)
                    TableColumn("工具", value: \.sources).width(min: 64, ideal: 105)
                    TableColumn("Token", value: \.token) { r in
                        Text(r.group.totals.tokenText).monospacedDigit().help(r.token.formatted())
                    }.width(min: 48, ideal: 75)
                    TableColumn("估值", value: \.amount) { r in Text(r.group.totals.costText).monospacedDigit()
                    }.width(min: 48, ideal: 75)
                    TableColumn("单价 / 百万 · 入 / 出", value: \.price).width(min: 88, ideal: 140)
                    TableColumn("价格状态", value: \.state) { r in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(r.state).foregroundStyle(r.missing > 0 ? Theme.warning : Theme.accent)
                            if r.missing > 0 {
                                Text(reason(r)).font(Theme.small).foregroundStyle(Theme.muted).lineLimit(1).help(
                                    reason(r))
                            }
                        }
                    }.width(min: 85, ideal: 145)
                    TableColumn("操作") { r in
                        if r.rates == nil, !["未知", "模型未知", "", "codex-auto-review"].contains(r.group.key) {
                            Button("填写价格") { editing = r }.buttonStyle(.link)
                        } else {
                            Text("—").foregroundStyle(Theme.muted)
                        }
                    }.width(min: 58, ideal: 78)
                }.ledgerTableStyle().overlay { if rows.isEmpty { Text("没有匹配的模型").foregroundStyle(Theme.muted) } }
            }
        }.padding(Theme.pagePadding).background(Theme.background)
            .sheet(item: $editing) { r in ManualPriceForm(store: store, model: r.group.key) }
    }
    private func reason(_ r: ModelRow) -> String {
        let known = query.dashboard?.totals.tokens ?? 0
        let pct = known > 0 ? Double(r.missing) / Double(known) : 0
        let reason = r.group.unpricedReasons.max(by: { $0.value < $1.value })?.key ?? "缺计量字段"
        return "\(reason) · 总 token 的 \(pct.formatted(.percent.precision(.fractionLength(1))))"
    }
    private func refresh() {
        Task { await store.retryReport() }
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
                    DatePicker("生效日期", selection: $since, in: ...Date.now, displayedComponents: .date)
                        .labelsHidden()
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
