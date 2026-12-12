import SwiftUI
import TokenDogCore

struct PricesPane: View {
    @ObservedObject var store: DesktopStore
    @AppStorage("prices.showsRates", store: DemoMode.defaults) private var showsRates = false
    @AppStorage("prices.showsVendors", store: DemoMode.defaults) private var showsVendors = false
    @State private var editingPrices = false
    @State private var priceSearch = ""
    @State private var priceVersion = ""
    private static let visibleModels = 100

    var body: some View {
        PageHeading(title: String(localized: "模型价目"), subtitle: String(localized: "每百万 token 的标准价。先预览差异，再确认重算。"))
        SettingsGroup {
            SettingsToggle(String(localized: "自动从 OpenRouter 补充价目"), detail: store.priceUpdateStatus, isOn: $store.automaticPrices)
            SettingsToggle(String(localized: "读取汇率"), detail: store.fxStatus, warning: true, isOn: $store.readsRates)
            SettingsRow(String(localized: "金额币种")) {
                SegmentStrip(options: MoneyMode.allCases, value: $store.moneyMode,
                             disabled: { $0 != .automatic && store.monthlyRates.isEmpty }) { $0.title }
            }
            if let latest = store.monthlyRates.first {
                let title = String(localized: "月汇率 · \(latest.month) · 最近读取 \(windowDate(store.monthlyRates.map(\.fetched).max()))")
                Button { showsRates.toggle() } label: {
                    SettingsLine {
                        Text(title).font(Theme.body).foregroundStyle(Theme.ink)
                    } control: {
                        Image(systemName: showsRates ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityValue(showsRates ? "1" : "0")
                if showsRates {
                    SettingsBlock {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(store.monthlyRates, id: \.month) { item in
                                Text(String(localized: "\(item.month)　1 USD = \(item.rate.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(4)))) CNY　\(String(item.days)) 个发布日"))
                                    .help(item.first + " — " + item.last + " · " + item.source.absoluteString)
                            }
                        }.font(Theme.label.monospacedDigit()).foregroundStyle(Theme.muted)
                    }
                }
            } else {
                SettingsBlock { Text("尚无月汇率，美元和人民币分别显示。").font(Theme.small).foregroundStyle(Theme.muted) }
            }
        }
        SettingsGroup {
            let vendors = PriceBook.officialVendors
            Button { showsVendors.toggle() } label: {
                SettingsLine {
                    Text(String(localized: "官方价目 · \(vendors.count) 家厂商 · 核对于 \(vendors.map(\.checked).max() ?? "—")"))
                        .font(Theme.body).foregroundStyle(Theme.ink)
                } control: {
                    Image(systemName: showsVendors ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.accent)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(showsVendors ? "1" : "0")
            if showsVendors {
                SettingsBlock {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(vendors) { vendor in
                            let line = Text(String(localized: "\(vendor.name)　\(vendor.models) 个模型　核对于 \(vendor.checked)"))
                            if let page = vendor.page {
                                Link(destination: page) { line }.buttonStyle(.plain).help(page.absoluteString)
                            } else { line }
                        }
                    }.font(Theme.label.monospacedDigit()).foregroundStyle(Theme.muted)
                }
            }
        }
        let models = PriceBook.catalogModels.filter { priceSearch.isEmpty || $0.localizedCaseInsensitiveContains(priceSearch) }
        SettingsGroup {
            SettingsBlock {
                let search = SearchBox(query: $priceSearch, prompt: String(localized: "搜索模型"))
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { search.frame(minWidth: 220); actions }
                    VStack(alignment: .trailing, spacing: 8) { search; HStack(spacing: 8) { actions } }
                }
            }
            SettingsBlock {
                Grid(alignment: .leading, horizontalSpacing: 15, verticalSpacing: 8) {
                    GridRow {
                        Text("模型"); Text("输入").gridColumnAlignment(.trailing); Text("缓存读").gridColumnAlignment(.trailing)
                        Text("输出").gridColumnAlignment(.trailing); Text("来源")
                    }.font(Theme.small.bold()).foregroundStyle(Theme.muted)
                    ForEach(models.prefix(Self.visibleModels), id: \.self) { model in
                        if let price = PriceBook.rates(model: model) {
                            GridRow {
                                Text(model).lineLimit(1).truncationMode(.middle).help(model).frame(maxWidth: .infinity, alignment: .leading)
                                Text(price.inputPerMillion.formatted(.number.locale(AppLanguage.locale)))
                                Text(price.cacheReadPerMillion?.formatted(.number.locale(AppLanguage.locale)) ?? "—"); Text(price.outputPerMillion.formatted(.number.locale(AppLanguage.locale)))
                                if price.sourceURL.scheme == "https" {
                                    let argonTrial = model == "gemini-4-argon-trial" && price.sourceURL.fragment == "gemini-4-argon"
                                    Link(argonTrial ? "\(price.currency) · Argon" : price.currency, destination: price.sourceURL)
                                        .buttonStyle(.plain).foregroundStyle(Theme.accent)
                                        .help(price.sourceURL.absoluteString)
                                } else { Text(String(localized: "手动 · \(price.currency)")) }
                            }.font(Theme.small).monospacedDigit().foregroundStyle(Theme.ink)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).id(priceVersion)
                if models.count > Self.visibleModels {
                    Text(String(localized: "只列出前 \(Self.visibleModels) 个，共 \(models.count) 个。搜索可缩小范围。")).font(Theme.small).foregroundStyle(Theme.muted)
                } else if models.isEmpty {
                    Text("没有匹配的模型").font(Theme.small).foregroundStyle(Theme.muted)
                }
            }
        }
        .sheet(isPresented: $editingPrices) { PriceUpdateView(targets: { try await store.publicPriceTargets() }) { await store.reprice(); priceVersion = PriceBook.catalogVersion } }
    }

    @ViewBuilder private var actions: some View {
        if store.repricing { ProgressView(value: store.repricingFraction).frame(width: 70).accessibilityLabel("正在重算") }
        Button("更新公开价目…") { editingPrices = true }.fixedSize().disabled(DemoMode.isEnabled)
        Button("全部重算") { Task { await store.reprice(all: true) } }.fixedSize().disabled(store.repricing)
    }
}
