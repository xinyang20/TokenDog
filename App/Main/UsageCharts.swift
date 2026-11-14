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
    @State private var hoverPoint: CGPoint?
    @State private var canvasOrigin = CGPoint.zero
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
                ActivityWall3D(dates: dates, leading: leading, levels: levels, data: data, selected: selected, hover: $hover,
                               hoverPoint: $hoverPoint, choose: choose, color: color)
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
                        .onGeometryChange(for: CGPoint.self) { $0.frame(in: .named("activity-wall")).origin } action: { canvasOrigin = $0 }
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
                Text("空心表示没有观测，斜线表示指标缺失")
                Spacer()
                Text("少")
                ForEach(1...5, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2).fill(color(i)).frame(width: minimumSide, height: minimumSide)
                }
                Text("多")
            }.font(Theme.small).foregroundStyle(Theme.muted)
        }
        .coordinateSpace(.named("activity-wall"))
        .hoverBubble(at: hover.flatMap { day in anchor(for: day, dates: dates, leading: leading, pitch: pitch) }) {
            if let hover { bubble(for: hover) }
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
    private func anchor(for day: Date, dates: [Date], leading: Int, pitch: CGFloat) -> CGRect? {
        if threeD { return hoverPoint.map { CGRect(x: $0.x - 6, y: $0.y - 6, width: 12, height: 12) } }
        guard let index = dates.firstIndex(of: day) else { return nil }
        let n = leading + index
        return CGRect(x: canvasOrigin.x + CGFloat(n / 7) * pitch, y: canvasOrigin.y + monthHeader + CGFloat(n % 7) * pitch,
                      width: pitch - gap, height: pitch - gap)
    }

    @ViewBuilder func bubble(for day: Date) -> some View {
        let totals = data[day]
        Text(day.formatted(.dateTime.locale(AppLanguage.locale).year().month().day().weekday(.abbreviated))).font(Theme.small.weight(.semibold))
        BubbleRow(color: nil, title: "Token", value: totals?.tokenText ?? String(localized: "无观测"))
        BubbleRow(color: nil, title: String(localized: "API 等价值"), value: totals?.totalCostText(compact: true) ?? "—", detail: dollars ? totals.map { String(localized: "覆盖 \($0.coverage)") } : nil)
        if totals != nil {
            Rectangle().fill(Theme.border).frame(height: 1)
            if let models = hoverCache[day] {
                let parts = breakdown(models)
                if parts.isEmpty { Text("暂无可拆分用量").foregroundStyle(Theme.muted) }
                ForEach(parts, id: \.0) { name, share in
                    BubbleRow(color: name == String(localized: "其他") ? Theme.muted : Theme.modelColor(name), title: ShortFormat.model(name),
                              value: share.formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...1))))
                }
            } else {
                Text("读取中…").foregroundStyle(Theme.muted)
            }
        }
    }

    private func breakdown(_ models: [LedgerGroup]) -> [(String, Double)] {
        let ranked = models.map { ($0.key, dollars ? $0.totals.comparableAmount ?? 0 : Double($0.totals.tokens)) }.sorted { $0.1 > $1.1 }
        let sum = ranked.reduce(0.0) { $0 + $1.1 }
        guard sum > 0 else { return [] }
        let rest = ranked.dropFirst(3).reduce(0.0) { $0 + $1.1 }
        return (ranked.prefix(3) + (rest > 0 ? [(String(localized: "其他"), rest)] : [])).map { ($0.0, $0.1 / sum) }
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
    @State private var anchor: CGRect?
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

    @ViewBuilder func bubble(for period: DateInterval) -> some View {
        let rows = points.filter { $0.date == period.start }.compactMap { p in value(p).map { (p.key, $0) } }.sorted { $0.1 > $1.1 }
        let total = rows.reduce(0) { $0 + $1.1 }
        let shown = rows.count > 6 ? Array(rows.prefix(5)) + [(String(localized: "其他"), rows.dropFirst(5).reduce(0) { $0 + $1.1 })] : rows
        let format = { (amount: Double) in dollars ? ShortFormat.money(amount, currency: MoneyDisplay.shared.usesYuan ? "CNY" : "USD") : ShortFormat.tokens(Int(amount)) }
        HStack {
            Text(heading(period)).font(Theme.small.weight(.semibold))
            Spacer(minLength: 16)
            Text(rows.isEmpty ? "—" : format(total)).font(Theme.small.weight(.semibold)).monospacedDigit()
        }
        if rows.isEmpty {
            Text("无可用观测").foregroundStyle(Theme.muted)
        } else {
            Rectangle().fill(Theme.border).frame(height: 1)
            ForEach(shown, id: \.0) { key, amount in
                let other = key == String(localized: "其他") && !rows.contains { $0.0 == key }
                BubbleRow(color: other ? Theme.muted : by == .source ? Theme.toolColor(SourceKind(rawValue: key)) : Theme.modelColor(key),
                          title: other ? key : label(key), value: format(amount),
                          detail: total > 0 ? (amount / total).formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...1))) : nil)
            }
        }
    }

    private func heading(_ period: DateInterval) -> String {
        switch bucket {
        case .hour: period.start.formatted(.dateTime.locale(AppLanguage.locale).month().day().hour().minute())
        case .day: period.start.formatted(.dateTime.locale(AppLanguage.locale).year().month().day().weekday(.abbreviated))
        case .month: period.start.formatted(.dateTime.locale(AppLanguage.locale).year().month(.wide))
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
                            case .active(let point):
                                selection = slot(point)
                                anchor = selection.flatMap { id -> CGRect? in
                                    guard let frame = proxy.plotFrame, let x = proxy.position(forX: id), let period = bins[id] else { return nil }
                                    let plot = geo[frame]
                                    let total = points.filter { $0.date == period.start }.compactMap(value).reduce(0, +)
                                    let top = proxy.position(forY: total).map { plot.minY + $0 } ?? point.y
                                    return CGRect(x: plot.minX + x - 4, y: min(top, point.y), width: 8, height: 4)
                                }
                            case .ended: selection = nil; anchor = nil
                            }
                        }
                        .onTapGesture { point in
                            selection = slot(point)
                            if let selection, let bin = bins[selection] { choose(bin) }
                        }
                }
            }
            .frame(height: 152)
            .hoverBubble(at: selected == nil ? nil : anchor) {
                if let selected { bubble(for: selected) }
            }
            .overlay {
                if !points.contains(where: { value($0) != nil }) {
                    Text(dollars ? String(localized: "此时段没有可核对的估值") : String(localized: "此时段没有可按时间归属的记录"))
                        .font(Theme.label).foregroundStyle(Theme.muted).allowsHitTesting(false)
                }
            }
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
