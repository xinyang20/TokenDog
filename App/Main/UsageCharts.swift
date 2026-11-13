import Charts
import SwiftUI
import TokenDogCore

struct ActivityWall: View {
    @ObservedObject var moneyDisplay = MoneyDisplay.shared
    let data: [Date: LedgerTotals]
    let dollars: Bool
    var threeD = false
    var service: TokenDogService?
    var filter = LedgerFilter()
    var revision = 0
    @State private var hoverCache: [Date: [LedgerGroup]] = [:]
    let selected: Date?
    let choose: (Date) -> Void
    @State private var hover: Date?
    @State private var viewportWidth: CGFloat = 0
    private let calendar = AppLanguage.calendar
    private let minimumSide: CGFloat = 11, gap: CGFloat = 3, monthHeader: CGFloat = 18
    private func amount(_ row: LedgerTotals?) -> Double? {
        guard let row else { return nil }
        return dollars
            ? row.comparableAmount : (row.known > 0 ? Double(row.tokens) : nil)
    }
    private func color(_ level: Int) -> Color {
        if level == 0 { return Theme.layer }
        return Theme.accent.opacity([0.17, 0.32, 0.51, 0.72, 0.96][level - 1])
    }
    var body: some View {
        let today = calendar.startOfDay(for: .now)
        let dates = (-364...0).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        let leading = ((calendar.component(.weekday, from: dates.first ?? today) - calendar.firstWeekday + 7) % 7)
        let columns = (leading + dates.count + 6) / 7
        let pitch = max(minimumSide + gap, viewportWidth / CGFloat(columns))
        let side = pitch - gap
        let positives = data.values.compactMap(amount).filter { $0 > 0 }.sorted()
        let cutoffs = (1..<5).compactMap { index in
            positives.isEmpty ? nil : positives[(positives.count - 1) * index / 5]
        }
        VStack(alignment: .leading, spacing: 8) {
            if threeD {
                let levels = data.compactMapValues { row in amount(row).map { value in value > 0 ? 1 + cutoffs.filter { value > $0 }.count : 0 } }
                ActivityWall3D(dates: dates, leading: leading, levels: levels, data: data, selected: selected, hover: $hover, choose: choose, color: color)
            } else {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: monthHeader)
                    ForEach(0..<7, id: \.self) { i in
                        Text(i < 5 && i.isMultiple(of: 2) ? calendar.veryShortStandaloneWeekdaySymbols[(calendar.firstWeekday - 1 + i) % 7] : "").frame(height: side).padding(.bottom, gap)
                    }
                }.frame(width: 15, alignment: .leading).font(Theme.small).foregroundStyle(Theme.muted)
                ScrollViewReader { scroll in
                  ScrollView(.horizontal) {
                    Canvas { ctx, _ in
                        var previousMonth: Int?
                        for (i, date) in dates.enumerated() {
                            let n = leading + i
                            let col = n / 7
                            let row = n % 7
                            let x = CGFloat(col) * pitch
                            let y = CGFloat(row) * pitch + monthHeader
                            let month = calendar.component(.month, from: date)
                            if month != previousMonth, col < columns - 1 {
                                ctx.draw(
                                    Text(calendar.shortStandaloneMonthSymbols[month - 1]).font(Theme.small).foregroundStyle(Theme.muted),
                                    at: CGPoint(x: x, y: 0), anchor: .topLeading)
                            }
                            previousMonth = month
                            let value = amount(data[date])
                            let level = value.map { v in v > 0 ? 1 + cutoffs.filter { v > $0 }.count : 0 } ?? 0
                            let rect = CGRect(x: x, y: y, width: side, height: side)
                            let path = Path(roundedRect: rect, cornerRadius: 2)
                            if data[date] != nil {
                                ctx.fill(path, with: .color(color(level)))
                            } else {
                                ctx.stroke(path, with: .color(Theme.border), lineWidth: 0.75)
                            }
                            if data[date] != nil && value == nil {
                                var mark = Path()
                                mark.move(to: CGPoint(x: x + 2, y: y + side - 2))
                                mark.addLine(to: CGPoint(x: x + side - 2, y: y + 2))
                                ctx.stroke(mark, with: .color(Theme.muted), lineWidth: 1)
                            }
                            if date == hover || date == selected {
                                ctx.stroke(path, with: .color(Theme.ink), lineWidth: 1.5)
                            }
                        }
                    }.frame(width: CGFloat(columns) * pitch, height: monthHeader + pitch * 7)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let point): hover = date(at: point, dates: dates, leading: leading, pitch: pitch)
                            case .ended: hover = nil
                            }
                        }
                        .onTapGesture { point in
                            if let d = date(at: point, dates: dates, leading: leading, pitch: pitch) { choose(d) }
                        }
                        .id("activity-year")
                  }
                  .scrollIndicators(.hidden)
                  .onChange(of: viewportWidth > 0 && viewportWidth < CGFloat(columns) * (minimumSide + gap), initial: true) { _, overflows in
                      if overflows { scroll.scrollTo("activity-year", anchor: .trailing) }
                  }
                }
                .frame(height: monthHeader + pitch * 7)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { viewportWidth = $0 }
            }
            }
            HStack {
                if let hover {
                    Text(
                        String(localized: "\(hover.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: AppLanguage.locale))) · \(data[hover]?.tokenText ?? "无观测") token · \(data[hover]?.costText ?? "—")")
                    )
                    if dollars, let t = data[hover] { Text(String(localized: "覆盖 \(t.coverage)")) }
                } else {
                    Text("空心表示没有观测，斜线表示指标缺失")
                }
                Spacer()
                Text("少")
                ForEach(1...5, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2).fill(color(i)).frame(width: minimumSide, height: minimumSide)
                }
                Text("多")
            }.font(Theme.small).foregroundStyle(Theme.muted)
            if let hover, let models = hoverCache[hover] { Text(breakdown(models)).font(Theme.small) }
        }
        .onChange(of: filter) { hoverCache = [:] }
        .onChange(of: revision) { hoverCache = [:] }
        .task(id: HoverRequest(date: hover, filter: filter, revision: revision, dollars: dollars)) {
            guard let hover, let interval = calendar.dateInterval(of: .day, for: hover), let service, hoverCache[hover] == nil else { return }
            var day = filter
            day.interval = interval
            guard let models = try? await service.groups(.model, filter: day), !Task.isCancelled else { return }
            hoverCache[hover] = models
        }
    }
    private func breakdown(_ models: [LedgerGroup]) -> String {
        let ranked = models.map { ($0.displayName, dollars ? $0.totals.comparableAmount ?? 0 : Double($0.totals.tokens)) }.sorted { $0.1 > $1.1 }
        let sum = ranked.reduce(0.0) { $0 + $1.1 }
        let parts = Array(ranked.prefix(5)) + (ranked.count > 5 ? [(String(localized: "其他"),ranked.dropFirst(5).reduce(0.0) { $0 + $1.1 })] : [])
        return sum > 0 ? parts.map { $0.0 + " " + ($0.1 / sum).formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...1))) }.joined(separator: " · ") : String(localized: "暂无可拆分用量")
    }
    private struct HoverRequest: Equatable {
        let date: Date?
        let filter: LedgerFilter
        let revision: Int
        let dollars: Bool
    }
    private func date(at point: CGPoint, dates: [Date], leading: Int, pitch: CGFloat) -> Date? {
        let y = point.y - monthHeader
        let side = pitch - gap
        guard point.x >= 0, y >= 0, y < pitch * 7,
              point.x.truncatingRemainder(dividingBy: pitch) < side,
              y.truncatingRemainder(dividingBy: pitch) < side else { return nil }
        let idx = Int(point.x / pitch) * 7 + Int(y / pitch) - leading
        return dates.indices.contains(idx) ? dates[idx] : nil
    }
}

struct StackedTrend: View {
    @ObservedObject var moneyDisplay = MoneyDisplay.shared
    let points: [LedgerSeriesPoint]
    let periods: [DateInterval]
    let bucket: Bucket
    let by: LedgerDimension
    let dollars: Bool
    let choose: (DateInterval) -> Void
    @State private var selection: String?
    @State private var plotWidth: CGFloat = 320

    private func label(_ key: String) -> String {
        by == .source ? SourceKind(rawValue: key)?.label ?? key : ShortFormat.model(key)
    }

    private func value(_ item: LedgerSeriesPoint) -> Double? {
        dollars
            ? item.totals.comparableAmount
            : (item.totals.known > 0 ? Double(item.totals.tokens) : nil)
    }

    private func tick(_ date: Date) -> String {
        switch bucket {
        case .hour: date.formatted(.dateTime.locale(AppLanguage.locale).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        case .day: date.formatted(.dateTime.locale(AppLanguage.locale).month(.twoDigits).day(.twoDigits))
        case .month: date.formatted(.dateTime.locale(AppLanguage.locale).month(.abbreviated))
        }
    }

    var body: some View {
        let keys = Array(Set(points.map(\.key))).sorted()
        let colors = keys.map {
            by == .source ? Theme.toolColor(SourceKind(rawValue: $0)) : Theme.modelColor($0)
        }
        // A categorical domain gives every civil period one slot, even empty or short months.
        // Bars, ticks, hover and drill-down all address the centre of that same slot.
        let slots = periods.map { String(Int($0.start.timeIntervalSince1970)) }
        let bins = Dictionary(uniqueKeysWithValues: zip(slots, periods))
        let selected = selection.flatMap { bins[$0] }
        let widestLabel = periods.map { (tick($0.start) as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11)]).width }.max() ?? 32
        let capacity = max(1, Int(plotWidth / (widestLabel + 16)))
        let step = max(1, Int(ceil(Double(periods.count) / Double(capacity))))
        let ticks = slots.indices.compactMap { $0.isMultiple(of: step) ? slots[$0] : nil }
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                    if let amount = value(point) {
                        BarMark(x: .value(String(localized: "时段"), String(Int(point.date.timeIntervalSince1970))),
                                y: .value(String(localized: "用量"), amount), width: bucket == .month ? .fixed(24) : .ratio(0.72))
                            .foregroundStyle(by: .value(String(localized: "系列"), point.key))
                            .accessibilityLabel(label(point.key) + " · " + tick(point.date))
                    }
                }
                if selected != nil, let selection {
                    RuleMark(x: .value(String(localized: "时段"), selection))
                        .foregroundStyle(Theme.ink).lineStyle(StrokeStyle(lineWidth: 1, dash: [3]))
                }
            }
            .chartXScale(domain: slots)
            .chartForegroundStyleScale(domain: keys, range: colors)
            .chartLegend(.hidden)
            .chartXAxis {
                AxisMarks(values: ticks) { mark in
                    if let id = mark.as(String.self), ticks.contains(id), let period = bins[id] {
                        AxisValueLabel(centered: false, anchor: .top, collisionResolution: .greedy) { Text(tick(period.start)).lineLimit(1) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks { tick in
                    AxisGridLine().foregroundStyle(Theme.border)
                    AxisValueLabel {
                        if let n = tick.as(Double.self) {
                            Text(dollars ? ShortFormat.money(n, currency: MoneyDisplay.shared.usesYuan ? "CNY" : "USD") : ShortFormat.tokens(Int(n)))
                        }
                    }
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    let slot: (CGPoint) -> String? = { point in
                        guard let frame = proxy.plotFrame, geo[frame].contains(point) else { return nil }
                        return proxy.value(atX: point.x - geo[frame].minX, as: String.self)
                    }
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onGeometryChange(for: CGFloat.self) { _ in proxy.plotFrame.map { geo[$0].width } ?? geo.size.width } action: { plotWidth = $0 }
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let point): selection = slot(point)
                            case .ended: selection = nil
                            }
                        }
                        .onTapGesture { point in
                            selection = slot(point)
                            if let selection, let bin = bins[selection] { choose(bin) }
                        }
                }
            }
            .frame(height: 152)
            .overlay {
                if !points.contains(where: { value($0) != nil }) {
                    Text(dollars ? String(localized: "此时段没有可核对的估值") : String(localized: "此时段没有可按时间归属的记录"))
                        .font(Theme.label).foregroundStyle(Theme.muted).allowsHitTesting(false)
                }
            }
            if let selected {
                let amounts = points.filter { $0.date == selected.start }.compactMap { p in
                    value(p).map { label(p.key) + " " + (dollars ? ShortFormat.money($0, currency: MoneyDisplay.shared.usesYuan ? "CNY" : "USD") : ShortFormat.tokens(Int($0))) }
                }
                Text(tick(selected.start) + "  ·  " + (amounts.isEmpty ? String(localized: "无可用观测") : amounts.joined(separator: "   ·   ")))
                    .lineLimit(2).font(Theme.small).foregroundStyle(Theme.muted)
            } else {
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        ForEach(keys, id: \.self) { key in
                            HStack(spacing: 4) {
                                Circle().fill(
                                    by == .source ? Theme.toolColor(SourceKind(rawValue: key)) : Theme.modelColor(key)
                                ).frame(width: 7, height: 7)
                                Text(label(key)).font(Theme.small).foregroundStyle(Theme.muted)
                            }
                        }
                    }
                }.scrollIndicators(.hidden)
            }
        }
    }
}
