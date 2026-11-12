import Charts
import SwiftUI
import TokenDogCore

struct DashboardView: View {
    @ObservedObject var store: DesktopStore
    @ObservedObject private var query: ViewQueries
    @AppStorage("wall.threeD", store: DemoMode.defaults) private var threeD = false
    @State private var dollars = false
    @State private var trendRange = TrendRange()
    init(store: DesktopStore) {
        self.store = store
        query = store.query
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Theme.spacing) {
                HStack(alignment: .center) {
                    PageHeading(title: "用量总览", subtitle: "按所选时段归集的 token 与 API 等价值")
                    Spacer()
                    Label(store.filter.preset.rawValue, systemImage: "calendar")
                        .font(Theme.label).foregroundStyle(Theme.muted)
                }
                FilterChips(store: store)
                if query.phase != .ready || query.dashboard == nil {
                    QueryNotice(phase: query.phase, retry: retry)
                } else if let data = query.dashboard {
                    UsageSummaryBanner(data: data)
                }
                if query.dashboard != nil && (query.phase == .ready || query.phase == .empty) {
                    Card {
                        VStack(alignment: .leading, spacing: 13) {
                            HStack {
                                SectionHeading(title: "用量墙", detail: "过去 365 天 · \(query.daily.count.formatted()) 天有用量记录")
                                Spacer()
                                SegmentStrip(options: [false,true], value: $threeD) { $0 ? "3D" : "2D" }
                                SegmentStrip(options: [false, true], value: $dollars) { $0 ? (MoneyDisplay.shared.usesYuan ? "人民币" : "美元") : "Token" }
                            }
                            ActivityWall(
                                data: query.daily, dollars: dollars, threeD: threeD, service: store.queryService,
                                filter: store.filter.ledger(interval: nil), revision: store.revision, selected: store.filter.focusedDate?.start
                            ) { day in
                                store.filter.focusedDate = Calendar.current.dateInterval(of: .day, for: day)
                                trendRange = TrendRange(bucket: .hour, focus: store.filter.focusedDate)
                            }
                        }
                    }
                    UsageTrendCard(service: store.queryService, filter: store.filter, revision: store.revision,
                                   dollars: dollars, range: $trendRange) { hour in
                        store.filter.focusedDate = hour
                        store.selectedSession = nil
                        store.librarySection = .sessions; store.page = .sessions
                    }
                }
                if query.phase == .ready, let data = query.dashboard {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 2), spacing: 12
                    ) {
                        DistributionCard(
                            title: "项目分布", groups: data.projects, dimension: .project, total: data.totals.tokens
                        ) { row in
                            store.selectedProject = row.key
                            store.selectedSession = nil
                            store.librarySection = .projects; store.page = .sessions
                        }
                        DistributionCard(
                            title: "模型分布", groups: data.models, dimension: .model, total: data.totals.tokens
                        ) { row in
                            store.filter.model = row.key
                            store.page = .models
                        }
                        DistributionCard(
                            title: "工具占比", groups: data.sources, dimension: .source, total: data.totals.tokens
                        ) { row in
                            store.filter.source = SourceKind(rawValue: row.key)
                        }
                        Card {
                            VStack(alignment: .leading, spacing: 14) {
                                SectionHeading(title: "Token 构成", detail: "缓存命中率仅基于已知输入")
                                Text(data.totals.cacheHitRate).font(Theme.bigNumber).foregroundStyle(Theme.ink)
                                TokenComposition(totals: data.totals, showLegend: true)
                            }
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                SectionHeading(title: "最近会话")
                                Spacer()
                                Button("查看全部") { store.selectedSession = nil; store.librarySection = .sessions; store.page = .sessions }.buttonStyle(.link)
                            }
                            ForEach(data.recentSessions.prefix(6), id: \.stableID) { session in
                                Button {
                                    store.selectedSession = SessionSelection(
                                        source: session.metadata.source, id: session.metadata.id)
                                    store.librarySection = .sessions; store.page = .sessions
                                } label: {
                                    SessionLine(session: session)
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }.padding(Theme.pagePadding).frame(maxWidth: .infinity, alignment: .leading)
        }.background(Theme.background)
    }
    private func retry() {
        Task { await store.retryReport() }
    }
}

struct TokenComposition: View {
    let totals: LedgerTotals
    var showLegend: Bool
    private var parts: [(String, Int, Color)] {
        [
            ("输入", totals.input, Theme.colors[0]), ("输出", totals.output, Theme.colors[3]),
            ("缓存读取", totals.cacheRead, Theme.colors[1]), ("缓存写入", totals.cacheWrite, Theme.colors[4]),
        ]
    }
    var body: some View {
        let sum = parts.reduce(0.0) { $0 + Double($1.1) }
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                HStack(spacing: 0) {
                    ForEach(parts.indices, id: \.self) { i in
                        parts[i].2.frame(width: sum > 0 ? geo.size.width * Double(parts[i].1) / sum : 0)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).background(Theme.layer).clipShape(
                    Capsule())
            }.frame(height: 5)
            if showLegend {
                ForEach(parts.indices, id: \.self) { i in
                    HStack {
                        Circle().fill(parts[i].2).frame(width: 7, height: 7)
                        Text(parts[i].0)
                        Spacer()
                        Text(ShortFormat.tokens(parts[i].1)).help(parts[i].1.formatted())
                        Text(sum > 0 ? (Double(parts[i].1) / sum).formatted(.percent.precision(.fractionLength(0...1))) : "—")
                            .monospacedDigit().frame(minWidth: 48, alignment: .trailing)
                            .help("占四个已知分项合计的比例")
                    }
                }.font(Theme.small).foregroundStyle(Theme.muted)
            }
        }
    }
}

private struct DistributionCard: View {
    let title: String, groups: [LedgerGroup], dimension: LedgerDimension, total: Int
    let select: (LedgerGroup) -> Void
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 13) {
                SectionHeading(title: title)
                ForEach(groups.sorted { $0.totals.tokens > $1.totals.tokens }.prefix(5), id: \.key) {
                    group in
                    let ratio = total > 0 ? Double(group.totals.tokens) / Double(total) : 0
                    let color =
                        dimension == .source
                        ? Theme.toolColor(SourceKind(rawValue: group.key)) : Theme.modelColor(group.key)
                    Button {
                        select(group)
                    } label: {
                        VStack(spacing: 5) {
                            HStack {
                                Text(titleForGroup(group)).lineLimit(1)
                                Spacer()
                                Text(ratio.formatted(.percent.precision(.fractionLength(0...1)))).foregroundStyle(
                                    Theme.muted)
                            }.font(Theme.label)
                            GeometryReader { box in
                                Capsule().fill(Theme.layer).overlay(alignment: .leading) {
                                    Capsule().fill(color).frame(width: box.size.width * min(1, ratio))
                                }
                            }.frame(height: 4)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).help(group.totals.tokens.formatted() + " token")
                }
            }.frame(maxHeight: .infinity, alignment: .top)
        }
    }
    private func titleForGroup(_ row: LedgerGroup) -> String {
        switch dimension {
        case .source: SourceKind(rawValue: row.key)?.label ?? row.displayName
        case .project: ShortFormat.project(row.displayName)
        case .model: ShortFormat.model(row.displayName)
        case .provider: row.displayName
        }
    }
}

struct UsageSummaryBanner: View {
    @ObservedObject var moneyDisplay = MoneyDisplay.shared
    let data: LedgerDashboard
    @State private var showsSpeed = false
    @State private var showsExactTokens = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 5) {
                    Label("总 Token", systemImage: "waveform.path.ecg").font(Theme.label.weight(.semibold)).foregroundStyle(Theme.heroAccent)
                    Button { showsExactTokens.toggle() } label: {
                        Text(showsExactTokens && data.totals.known > 0 ? data.totals.tokens.formatted() : data.totals.tokenText)
                            .font(.system(size: 43, weight: .bold, design: .rounded))
                            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.5).foregroundStyle(Theme.onHero)
                    }.buttonStyle(.plain).help(showsExactTokens ? "切回自动单位" : "查看完整 Token 数")
                }
                Spacer(minLength: 8)
                if data.series.contains(where: { $0.totals.known > 0 }) {
                    VStack(alignment: .trailing, spacing: 4) {
                        Chart(data.series.indices, id: \.self) { index in
                            let p = data.series[index]
                            if p.totals.known > 0 {
                                AreaMark(x: .value("时间", p.date), y: .value("Token", p.totals.tokens))
                                    .interpolationMethod(.monotone)
                                    .foregroundStyle(LinearGradient(colors: [Theme.heroAccent.opacity(0.23), .clear], startPoint: .top, endPoint: .bottom))
                                LineMark(x: .value("时间", p.date), y: .value("Token", p.totals.tokens))
                                    .interpolationMethod(.monotone)
                                    .foregroundStyle(Theme.heroAccent).lineStyle(.init(lineWidth: 2))
                            }
                        }.chartXAxis(.hidden).chartYAxis(.hidden).frame(maxWidth: 230).frame(height: 42)
                        Text("\(data.totals.events.formatted()) 条用量记录").font(Theme.small).foregroundStyle(Theme.onHero.opacity(0.82))
                    }
                }
            }
            Rectangle().fill(Theme.onHero.opacity(0.17)).frame(height: 1)
            HStack(spacing: 14) {
                fact("API 等价值", data.totals.totalCostText(compact: true), detail: "已定价覆盖 " + data.totals.coverage,
                     help: data.totals.totalMoney.notes.joined(separator: " · "))
                fact("会话", ShortFormat.tokens(data.sessionCount), detail: "\(data.projectCount.formatted()) 个活跃项目", help: data.sessionCount.formatted())
                Button { showsSpeed.toggle() } label: {
                    fact("输出速度中位数 ›", ShortFormat.speed(data.medianSpeed), detail: "首 token " + ShortFormat.latency(data.medianFirstTokenMS))
                }.buttonStyle(.plain)
                    .accessibilityIdentifier("dashboard.speed")
                    .help("查看所选时段的加权速度、TPM 和计时覆盖")
                    .popover(isPresented: $showsSpeed) {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionHeading(title: "所选时段速度", detail: "按当前日期、工具、项目、模型与渠道筛选")
                            speedMetric("加权输出速度", value: ShortFormat.speed(data.totals.speed))
                            speedMetric("总消耗 · 按请求时长", value: data.totals.tpm.map { $0.formatted(.number.precision(.fractionLength(0))) + " TPM" } ?? "—")
                            speedMetric("首 token 中位数", value: ShortFormat.latency(data.medianFirstTokenMS))
                            Text("可计算输出速度的记录 \(data.totals.speedSamples) / \(data.totals.events)")
                                .font(Theme.small).foregroundStyle(Theme.muted)
                        }.padding(Theme.padding).frame(minWidth: 315).background(Theme.surface)
                    }
            }
        }.padding(.horizontal, 22).padding(.vertical, 17)
            .background(LinearGradient(colors: [Theme.heroStart, Theme.heroEnd], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: Theme.radius))
    }
    private func speedMetric(_ label: String, value: String) -> some View {
        HStack(spacing: 12) {
            Text(label).foregroundStyle(Theme.muted)
            Spacer(minLength: 8)
            Text(value).monospacedDigit().foregroundStyle(Theme.ink)
        }.accessibilityElement(children: .combine)
    }
    private func fact(_ title: String, _ value: String, detail: String, help: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Theme.small).foregroundStyle(Theme.onHero.opacity(0.83))
            Text(value).font(.system(size: 21, weight: .semibold, design: .rounded)).monospacedDigit().lineLimit(1)
                .minimumScaleFactor(0.65).foregroundStyle(Theme.onHero).help(help ?? value)
            Text(detail).font(Theme.small).foregroundStyle(Theme.onHero.opacity(0.78)).lineLimit(1).help(detail)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
