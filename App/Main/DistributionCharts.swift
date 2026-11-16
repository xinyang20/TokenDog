import Charts
import SwiftUI
import TokenDogCore

enum DistributionChart: String, CaseIterable {
    case bars, donut, treemap
    var title: String {
        switch self {
        case .bars: String(localized: "条形列表")
        case .donut: String(localized: "环形图")
        case .treemap: String(localized: "矩形树图")
        }
    }
    var icon: String {
        switch self {
        case .bars: "list.bullet"
        case .donut: "chart.pie"
        case .treemap: "square.grid.2x2"
        }
    }
}

enum CompositionChart: String, CaseIterable {
    case bar, donut, columns
    var title: String {
        switch self {
        case .bar: String(localized: "比例条")
        case .donut: String(localized: "环形图")
        case .columns: String(localized: "分项柱")
        }
    }
    var icon: String {
        switch self {
        case .bar: "rectangle.split.3x1"
        case .donut: "chart.pie"
        case .columns: "chart.bar"
        }
    }
}

struct DistributionSlice: Identifiable {
    let id: String
    let title: String
    let tokens: Int
    let ratio: Double
    let color: Color
    let group: LedgerGroup?
}

enum Treemap {
    static func layout(_ values: [Double], in rect: CGRect) -> [CGRect] {
        guard values.count > 1 else { return values.isEmpty ? [] : [rect] }
        let total = values.reduce(0, +)
        guard total > 0 else { return values.map { _ in .zero } }
        var running = 0.0, split = 1
        for (index, value) in values.enumerated() {
            running += value
            if running >= total / 2 { split = max(1, min(values.count - 1, index + 1)); break }
        }
        let first = Array(values[..<split]), second = Array(values[split...])
        let fraction = first.reduce(0, +) / total
        let parts = rect.width >= rect.height
            ? rect.divided(atDistance: rect.width * fraction, from: .minXEdge)
            : rect.divided(atDistance: rect.height * fraction, from: .minYEdge)
        return layout(first, in: parts.slice) + layout(second, in: parts.remainder)
    }
}

enum DonutHit {
    static func index(at point: CGPoint, in size: CGSize, inner: Double, fractions: [Double]) -> Int? {
        let radius = min(size.width, size.height) / 2
        let dx = point.x - size.width / 2, dy = point.y - size.height / 2
        let distance = (dx * dx + dy * dy).squareRoot()
        guard distance <= radius, distance >= radius * inner else { return nil }
        var angle = atan2(dx, -dy)
        if angle < 0 { angle += 2 * .pi }
        var start = 0.0
        for (index, fraction) in fractions.enumerated() {
            start += fraction * 2 * .pi
            if angle <= start { return index }
        }
        return fractions.indices.last
    }
}

private extension View {
    func withoutInheritedAnimation() -> some View { transaction { $0.animation = nil } }
}

struct DistributionCard: View {
    let title: String
    let groups: [LedgerGroup]
    let dimension: LedgerDimension
    let total: Int
    let select: (LedgerGroup) -> Void
    @AppStorage private var style: DistributionChart
    @State private var hovered: DistributionSlice?
    @State private var anchor: CGRect?
    @State private var donutOrigin = CGPoint.zero
    private static let bodyHeight: CGFloat = 172
    private var space: String { "distribution-" + dimension.rawValue }

    init(title: String, groups: [LedgerGroup], dimension: LedgerDimension, total: Int, select: @escaping (LedgerGroup) -> Void) {
        self.title = title
        self.groups = groups
        self.dimension = dimension
        self.total = total
        self.select = select
        _style = AppStorage(wrappedValue: .bars, "dashboard.chart." + dimension.rawValue, store: DemoMode.defaults)
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    SectionHeading(title: title)
                    Spacer()
                    SegmentStrip(options: DistributionChart.allCases, value: $style, icon: { $0.icon }) { $0.title }
                }
                Group {
                    switch style {
                    case .bars: bars
                    case .donut: donut
                    case .treemap: treemap
                    }
                }.frame(height: Self.bodyHeight, alignment: .top)
            }
            .coordinateSpace(.named(space))
            .hoverBubble(at: anchor) { if let hovered { bubble(hovered) } }
        }
        .zIndex(anchor == nil ? 0 : 1)
        .onChange(of: style) { clearHover() }
    }

    private var bars: some View {
        VStack(alignment: .leading, spacing: 13) {
            ForEach(slices(5, other: false)) { slice in
                Button { slice.group.map(select) } label: {
                    VStack(spacing: 5) {
                        HStack {
                            Text(slice.title).lineLimit(1)
                            Spacer()
                            Text(percent(slice.ratio)).foregroundStyle(Theme.muted)
                        }.font(Theme.label)
                        GeometryReader { box in
                            Capsule().fill(Theme.layer).overlay(alignment: .leading) {
                                Capsule().fill(slice.color).frame(width: box.size.width * min(1, slice.ratio))
                            }
                        }.frame(height: 4)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityValue(percent(slice.ratio))
                    .onContinuousHover(coordinateSpace: .named(space)) { track(slice, $0) }
            }
        }
    }

    private var donut: some View {
        let parts = slices(5, other: true)
        let sum = max(1, parts.reduce(0) { $0 + $1.tokens })
        let lead = parts.first
        return HStack(alignment: .center, spacing: 18) {
            Chart(parts) { slice in
                SectorMark(angle: .value("Token", slice.tokens), innerRadius: .ratio(0.62), angularInset: 1.2)
                    .foregroundStyle(slice.color).cornerRadius(2)
                    .opacity(hovered == nil || hovered?.id == slice.id ? 1 : 0.45)
            }
            .chartLegend(.hidden)
            .withoutInheritedAnimation()
            .frame(width: 150, height: 150)
            .overlay {
                if let lead {
                    VStack(spacing: 2) {
                        Text(percent(lead.ratio)).font(.system(size: 17, weight: .semibold, design: Theme.numberDesign)).monospacedDigit()
                        Text(lead.title).font(Theme.small).foregroundStyle(Theme.muted).lineLimit(1).frame(maxWidth: 82)
                    }.allowsHitTesting(false)
                }
            }
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named(space)).origin } action: { donutOrigin = $0 }
            .contentShape(Circle())
            .onContinuousHover(coordinateSpace: .named(space)) { phase in
                switch phase {
                case .active(let point):
                    let local = CGPoint(x: point.x - donutOrigin.x, y: point.y - donutOrigin.y)
                    let hit = DonutHit.index(at: local, in: CGSize(width: 150, height: 150), inner: 0.62,
                                             fractions: parts.map { Double($0.tokens) / Double(sum) })
                    if let hit { track(parts[hit], phase) } else { clearHover() }
                case .ended: clearHover()
                }
            }
            .onTapGesture { location in
                let fractions = parts.map { Double($0.tokens) / Double(sum) }
                if let hit = DonutHit.index(at: location, in: CGSize(width: 150, height: 150), inner: 0.62, fractions: fractions) {
                    parts[hit].group.map(select)
                }
            }
            VStack(alignment: .leading, spacing: 7) {
                ForEach(parts) { slice in
                    Button { slice.group.map(select) } label: {
                        HStack(spacing: 6) {
                            Circle().fill(slice.color).frame(width: 7, height: 7)
                            Text(slice.title).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 6)
                            Text(percent(slice.ratio)).foregroundStyle(Theme.muted).monospacedDigit()
                        }.font(Theme.label).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(slice.group == nil)
                        .onContinuousHover(coordinateSpace: .named(space)) { track(slice, $0) }
                }
            }.frame(maxWidth: .infinity)
        }.frame(maxHeight: .infinity)
    }

    private var treemap: some View {
        let parts = slices(7, other: true)
        return GeometryReader { area in
            let rects = Treemap.layout(parts.map { Double($0.tokens) }, in: CGRect(origin: .zero, size: area.size))
            ForEach(Array(zip(parts, rects)), id: \.0.id) { slice, rect in
                let tile = rect.insetBy(dx: 1.5, dy: 1.5)
                Button { slice.group.map(select) } label: {
                    RoundedRectangle(cornerRadius: min(Theme.radius / 3, 5)).fill(slice.color)
                        .opacity(hovered == nil || hovered?.id == slice.id ? 1 : 0.6)
                        .overlay(alignment: .topLeading) {
                            if tile.width > 58 && tile.height > 30 {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(slice.title).font(Theme.small.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                                    Text(percent(slice.ratio)).font(Theme.small).monospacedDigit()
                                }.foregroundStyle(Theme.surface).padding(6)
                            }
                        }
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(slice.group == nil)
                    .frame(width: max(0, tile.width), height: max(0, tile.height))
                    .position(x: tile.midX, y: tile.midY)
                    .accessibilityLabel(slice.title).accessibilityValue(percent(slice.ratio))
                    .onContinuousHover(coordinateSpace: .named(space)) { track(slice, $0) }
            }
        }
    }

    @ViewBuilder private func bubble(_ slice: DistributionSlice) -> some View {
        HStack(spacing: 6) {
            Circle().fill(slice.color).frame(width: 7, height: 7)
            Text(slice.title).font(Theme.small.weight(.semibold)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 240, alignment: .leading)
        }
        BubbleRow(color: nil, title: "Token", value: ShortFormat.tokens(slice.tokens), detail: percent(slice.ratio))
        if let group = slice.group {
            BubbleRow(color: nil, title: String(localized: "完整数值"), value: group.totals.tokens.formatted(.number.locale(AppLanguage.locale)))
            BubbleRow(color: nil, title: String(localized: "API 等价值"), value: group.totals.totalCostText(compact: true))
            if group.sessionCount > 0 {
                BubbleRow(color: nil, title: String(localized: "会话"), value: group.sessionCount.formatted(.number.locale(AppLanguage.locale)))
            }
        }
    }

    private func track(_ slice: DistributionSlice, _ phase: HoverPhase) {
        switch phase {
        case .active(let point):
            hovered = slice
            anchor = CGRect(x: point.x - 6, y: point.y - 6, width: 12, height: 12)
        case .ended:
            if hovered?.id == slice.id { clearHover() }
        }
    }

    private func clearHover() {
        hovered = nil
        anchor = nil
    }

    private func slices(_ limit: Int, other: Bool) -> [DistributionSlice] {
        let ranked = groups.sorted { $0.totals.tokens > $1.totals.tokens }
        let top = ranked.prefix(limit).map { group in
            DistributionSlice(id: group.key, title: name(group), tokens: group.totals.tokens,
                              ratio: total > 0 ? Double(group.totals.tokens) / Double(total) : 0, color: color(group), group: group)
        }
        let rest = max(0, total - top.reduce(0) { $0 + $1.tokens })
        guard other, ranked.count > limit, rest > 0 else { return Array(top) }
        return top + [DistributionSlice(id: "\u{1}other", title: String(localized: "其他"), tokens: rest,
                                        ratio: Double(rest) / Double(max(1, total)), color: Theme.muted.opacity(0.55), group: nil)]
    }

    private func color(_ group: LedgerGroup) -> Color {
        dimension == .source ? Theme.toolColor(SourceKind(rawValue: group.key)) : Theme.modelColor(group.key)
    }

    private func name(_ row: LedgerGroup) -> String {
        switch dimension {
        case .source: SourceKind(rawValue: row.key)?.label ?? row.displayName
        case .project: ShortFormat.project(row.displayName)
        case .model: ShortFormat.model(row.key)
        case .provider: row.displayName
        }
    }

    private func percent(_ ratio: Double) -> String {
        ratio.formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...1)))
    }
}

struct CompositionCard: View {
    let totals: LedgerTotals
    @AppStorage("dashboard.chart.composition", store: DemoMode.defaults) private var style = CompositionChart.bar

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .top) {
                    SectionHeading(title: String(localized: "Token 构成"), detail: String(localized: "缓存命中率仅基于已知输入"))
                    Spacer()
                    SegmentStrip(options: CompositionChart.allCases, value: $style, icon: { $0.icon }) { $0.title }
                }
                Text(totals.cacheHitRate).font(Theme.bigNumber).foregroundStyle(Theme.ink)
                Group {
                    switch style {
                    case .bar: TokenComposition(totals: totals, showLegend: true)
                    case .donut: donut
                    case .columns: columns
                    }
                }.frame(height: 104, alignment: .top)
            }
        }
    }

    private var parts: [(String, Int, Color)] { TokenComposition.parts(totals) }
    private var sum: Double { parts.reduce(0.0) { $0 + Double($1.1) } }
    private func share(_ value: Int) -> String {
        sum > 0 ? (Double(value) / sum).formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...1))) : "—"
    }

    private var donut: some View {
        HStack(spacing: 18) {
            Chart(parts, id: \.0) { part in
                SectorMark(angle: .value("Token", part.1), innerRadius: .ratio(0.6), angularInset: 1).foregroundStyle(part.2).cornerRadius(2)
            }.chartLegend(.hidden).withoutInheritedAnimation().frame(width: 100, height: 100)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(parts, id: \.0) { part in
                    HStack {
                        Circle().fill(part.2).frame(width: 7, height: 7)
                        Text(part.0)
                        Spacer()
                        Text(ShortFormat.tokens(part.1)).help(part.1.formatted(.number.locale(AppLanguage.locale)))
                        Text(share(part.1)).monospacedDigit().frame(minWidth: 48, alignment: .trailing)
                    }
                }
            }.font(Theme.small).foregroundStyle(Theme.muted)
        }
    }

    private var columns: some View {
        Chart(parts, id: \.0) { part in
            BarMark(x: .value(String(localized: "分项"), part.0), y: .value("Token", part.1), width: .ratio(0.5))
                .foregroundStyle(part.2).cornerRadius(3)
                .annotation(position: .top, spacing: 3) {
                    Text(ShortFormat.tokens(part.1) + " · " + share(part.1)).font(Theme.small).foregroundStyle(Theme.muted).monospacedDigit()
                }
        }
        .chartYAxis(.hidden)
        .chartXAxis { AxisMarks { AxisValueLabel().font(Theme.small) } }
    }
}
