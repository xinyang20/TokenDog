import Charts
import SwiftUI
import TokenDogCore

struct ActivityWall: View {
    let data: [Date: LedgerTotals]
    let dollars: Bool
    let selected: Date?
    let choose: (Date) -> Void
    @State private var hover: Date?
    private let calendar = Calendar.current
    private let side: CGFloat = 11, pitch: CGFloat = 14
    private func amount(_ row: LedgerTotals?) -> Double? {
        guard let row else { return nil }
        return dollars
            ? (row.usdEvents > 0 ? row.usd : nil) : (row.known > 0 ? Double(row.tokens) : nil)
    }
    private func color(_ level: Int) -> Color {
        if level == 0 { return Theme.layer }
        return Theme.accent.opacity([0.17, 0.32, 0.51, 0.72, 0.96][level - 1])
    }
    var body: some View {
        let today = calendar.startOfDay(for: .now)
        let dates = (-364...0).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        let leading = ((calendar.component(.weekday, from: dates.first ?? today) + 5) % 7)
        let columns = (leading + dates.count + 6) / 7
        let positives = data.values.compactMap(amount).filter { $0 > 0 }.sorted()
        let cutoffs = (1..<5).compactMap { index in
            positives.isEmpty ? nil : positives[(positives.count - 1) * index / 5]
        }
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.frame(height: 18)
                    ForEach(0..<7, id: \.self) { i in
                        Text(["一", "", "三", "", "五", "", ""][i]).frame(height: pitch)
                    }
                }.frame(width: 15, alignment: .leading).font(Theme.small).foregroundStyle(Theme.muted)
                GeometryReader { geometry in
                    let columnPitch = max(pitch, geometry.size.width / CGFloat(columns))
                    ScrollView(.horizontal) {
                    Canvas { ctx, _ in
                        var previousMonth: Int?
                        for (i, date) in dates.enumerated() {
                            let n = leading + i
                            let col = n / 7
                            let row = n % 7
                            let x = CGFloat(col) * columnPitch
                            let y = CGFloat(row) * pitch + 18
                            let month = calendar.component(.month, from: date)
                            if month != previousMonth, col < columns - 1 {
                                ctx.draw(
                                    Text("\(month)月").font(Theme.small).foregroundStyle(Theme.muted),
                                    at: CGPoint(x: x, y: 0), anchor: .topLeading)
                            }
                            previousMonth = month
                            let value = amount(data[date])
                            let level = value.map { v in v > 0 ? 1 + cutoffs.filter { v > $0 }.count : 0 } ?? 0
                            let rect = CGRect(x: x, y: y, width: columnPitch - (pitch - side), height: side)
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
                    }.frame(width: CGFloat(columns) * columnPitch, height: 18 + pitch * 7)
                        .contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let point): hover = date(at: point, dates: dates, leading: leading, columnPitch: columnPitch)
                            case .ended: hover = nil
                            }
                        }
                        .onTapGesture { point in
                            if let d = date(at: point, dates: dates, leading: leading, columnPitch: columnPitch) { choose(d) }
                        }
                        .frame(minWidth: geometry.size.width, alignment: .leading)
                    }.scrollIndicators(.hidden).defaultScrollAnchor(.trailing)
                }.frame(height: 18 + pitch * 7)
            }
            HStack {
                if let hover {
                    Text(
                        "\(hover.formatted(date: .abbreviated,time: .omitted)) · \(data[hover]?.tokenText ?? "无观测") token · \(data[hover]?.costText ?? "—")"
                    )
                } else {
                    Text("空心表示没有观测，斜线表示指标缺失")
                }
                Spacer()
                Text("少")
                ForEach(1...5, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2).fill(color(i)).frame(width: side, height: side)
                }
                Text("多")
            }.font(Theme.small).foregroundStyle(Theme.muted)
        }
    }
    private func date(at point: CGPoint, dates: [Date], leading: Int, columnPitch: CGFloat) -> Date? {
        guard point.x >= 0, point.y >= 18, point.y < 18 + pitch * 7 else { return nil }
        let idx = Int(point.x / columnPitch) * 7 + Int((point.y - 18) / pitch) - leading
        return dates.indices.contains(idx) ? dates[idx] : nil
    }
}

struct StackedTrend: View {
    let points: [LedgerSeriesPoint]
    let bucket: Bucket
    let by: LedgerDimension
    let dollars: Bool
    let choose: (Date) -> Void
    @State private var selection: Date?
    private func label(_ key: String) -> String {
        by == .source ? SourceKind(rawValue: key)?.label ?? key : ShortFormat.model(key)
    }
    private func value(_ item: LedgerSeriesPoint) -> Double? {
        dollars
            ? (item.totals.usdEvents > 0 ? item.totals.usd : nil)
            : (item.totals.known > 0 ? Double(item.totals.tokens) : nil)
    }
    var body: some View {
        let keys = Array(Set(points.map(\.key))).sorted()
        let colors = keys.map {
            by == .source ? Theme.toolColor(SourceKind(rawValue: $0)) : Theme.modelColor($0)
        }
        let selectedBin = selection.flatMap {
            Calendar.current.dateInterval(of: bucket.component, for: $0)?.start
        }
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(Array(points.enumerated()), id: \.offset) { _, point in
                    if let amount = value(point) {
                        BarMark(x: .value("时间", point.date, unit: bucket.component), y: .value("用量", amount))
                            .foregroundStyle(by: .value("系列", label(point.key)))
                    }
                }
                if let selectedBin {
                    RuleMark(x: .value("选中", selectedBin)).foregroundStyle(Theme.muted).lineStyle(
                        StrokeStyle(lineWidth: 1, dash: [3]))
                }
            }
            .chartForegroundStyleScale(domain: keys.map(label), range: colors)
            .chartLegend(.hidden)
            .chartYAxis {
                AxisMarks { tick in
                    AxisGridLine().foregroundStyle(Theme.border)
                    AxisValueLabel {
                        if let n = tick.as(Double.self) {
                            Text(dollars ? ShortFormat.money(n) : ShortFormat.tokens(Int(n)))
                        }
                    }
                }
            }
            .chartXSelection(value: $selection)
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            switch phase {
                            case .active(let point):
                                if let frame = proxy.plotFrame, geo[frame].contains(point) {
                                    selection = proxy.value(atX: point.x - geo[frame].minX)
                                } else {
                                    selection = nil
                                }
                            case .ended: selection = nil
                            }
                        }
                        .onTapGesture { point in
                            if let frame = proxy.plotFrame, geo[frame].contains(point),
                                let d: Date = proxy.value(atX: point.x - geo[frame].minX)
                            {
                                choose(d)
                            }
                        }
                }
            }
            .frame(height: 152)
            .overlay {
                if !points.contains(where: { value($0) != nil }) {
                    Text(dollars ? "当前范围没有可核对的美元估值" : "当前范围没有可按时间归属的记录")
                        .font(Theme.label).foregroundStyle(Theme.muted)
                }
            }
            if let selectedBin {
                Text(
                    points.filter { $0.date == selectedBin }.compactMap { p in
                        value(p).map {
                            label(p.key) + " " + (dollars ? ShortFormat.money($0) : ShortFormat.tokens(Int($0)))
                        }
                    }.joined(separator: "   ·   ")
                )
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
