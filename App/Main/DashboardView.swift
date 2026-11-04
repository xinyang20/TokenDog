import Charts
import SwiftUI
import TokenDogCore

struct DashboardView: View {
    @ObservedObject var store: DesktopStore
    @ObservedObject private var query: ViewQueries
    @State private var dollars = false
    init(store: DesktopStore) {
        self.store = store
        query = store.query
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                HStack(alignment: .center) {
                    PageHeading(title: "用量总览", subtitle: "本地活动、模型成本与最近会话")
                    Spacer()
                    Label(store.filter.preset.rawValue, systemImage: "calendar")
                        .font(Theme.label).foregroundStyle(Theme.muted)
                }
                FilterChips(store: store)
                if query.phase != .ready || query.dashboard == nil {
                    QueryNotice(phase: query.phase, retry: retry)
                } else if let data = query.dashboard {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(minimum: 130), spacing: 10), count: 4),
                        spacing: 10
                    ) {
                        MetricTile(
                            label: "总 Token", value: data.totals.tokenText, icon: "square.3.layers.3d",
                            detail: "\(data.totals.events.formatted()) 条记录", help: data.totals.tokens.formatted()
                        ) {
                            TokenComposition(totals: data.totals, showLegend: false)
                        }
                        MetricTile(
                            label: "API 等价美元",
                            value: ShortFormat.money(data.totals.usdEvents > 0 ? data.totals.usd : nil),
                            icon: "dollarsign.circle", detail: "已定价 token 覆盖 \(data.totals.coverage)",
                            accent: true
                        ) {
                            if data.totals.cnyEvents > 0 {
                                Text("另有 \(ShortFormat.money(data.totals.cny, currency: "CNY"))").font(Theme.small)
                            }
                        }
                        MetricTile(
                            label: "会话数", value: ShortFormat.tokens(data.sessionCount),
                            icon: "bubble.left.and.bubble.right",
                            detail: "\(data.projectCount.formatted()) 个活跃项目", help: data.sessionCount.formatted()
                        ) { EmptyView() }
                        MetricTile(
                            label: "输出速度中位数", value: ShortFormat.speed(data.medianSpeed),
                            icon: "waveform.path.ecg",
                            detail: "首 token 中位数 \(ShortFormat.latency(data.medianFirstTokenMS))"
                        ) { EmptyView() }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 13) {
                            HStack {
                                SectionHeading(title: "用量墙", detail: "过去 365 天的活动")
                                Spacer()
                                Picker("指标", selection: $dollars) {
                                    Text("Token").tag(false)
                                    Text("美元").tag(true)
                                }
                                .labelsHidden().pickerStyle(.segmented).fixedSize()
                            }
                            ActivityWall(
                                data: query.daily, dollars: dollars, selected: store.filter.focusedDate?.start
                            ) { day in
                                store.filter.focusedDate = Calendar.current.dateInterval(of: .day, for: day)
                                store.filter.bucket = .hour
                            }
                        }
                    }
                    Card {
                        VStack(spacing: 12) {
                            HStack {
                                SectionHeading(title: "用量趋势", detail: "按\(store.filter.bucket.rawValue)汇总")
                                Spacer()
                                Picker("堆叠", selection: $query.stackBy) {
                                    Text("工具").tag(LedgerDimension.source)
                                    Text("模型").tag(LedgerDimension.model)
                                }
                                .labelsHidden().pickerStyle(.segmented).fixedSize()
                                .onChange(of: query.stackBy) { _, _ in retry() }
                                Picker("粒度", selection: $store.filter.bucket) {
                                    ForEach(Bucket.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                                }.labelsHidden().pickerStyle(.segmented).fixedSize()
                            }
                            StackedTrend(
                                points: query.stacks, bucket: store.filter.bucket, by: query.stackBy,
                                dollars: dollars
                            ) { date in
                                store.filter.focusedDate = Calendar.current.dateInterval(
                                    of: store.filter.bucket.component, for: date)
                                if store.filter.bucket == .month {
                                    store.filter.bucket = .day
                                } else if store.filter.bucket == .day {
                                    store.filter.bucket = .hour
                                }
                            }
                        }
                    }
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 2), spacing: 12
                    ) {
                        DistributionCard(
                            title: "项目分布", groups: data.projects, dimension: .project, total: data.totals.tokens
                        ) { row in
                            store.selectedProject = row.key
                            store.page = .projects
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
                                Button("查看全部") { store.page = .sessions }.buttonStyle(.link)
                            }
                            ForEach(data.recentSessions.prefix(6), id: \.stableID) { session in
                                Button {
                                    store.selectedSession = SessionSelection(
                                        source: session.metadata.source, id: session.metadata.id)
                                    store.page = .sessions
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

struct MetricTile<Footer: View>: View {
    let label: String, value: String, icon: String, detail: String
    var help: String = ""
    var accent = false
    @ViewBuilder var footer: () -> Footer
    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Label(label, systemImage: icon).font(Theme.small.weight(.medium)).foregroundStyle(
                    Theme.muted)
                Text(value).font(Theme.bigNumber).foregroundStyle(accent ? Theme.accent : Theme.ink)
                    .lineLimit(1).minimumScaleFactor(0.55).help(help.isEmpty ? value : help)
                Text(detail).font(Theme.small).foregroundStyle(Theme.muted).lineLimit(1)
                footer()
            }.frame(maxWidth: .infinity, minHeight: 86, maxHeight: 86, alignment: .topLeading)
        }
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
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                let sum = parts.reduce(0.0) { $0 + Double($1.1) }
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
