import SwiftUI
import Charts
import TokenDogCore

enum DisplayMetric: String, CaseIterable {
    case tokens = "Token", usd = "美元估值"
    func value(_ totals: Totals) -> Double? {
        switch self {
        case .tokens: totals.known > 0 ? NSDecimalNumber(decimal: totals.tokens).doubleValue : nil
        case .usd: totals.costs["USD"].map { NSDecimalNumber(decimal: $0).doubleValue }
        }
    }
}

struct DashboardView: View {
    @ObservedObject var store: DesktopStore
    @State private var metric = DisplayMetric.tokens

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("用量总览").font(.largeTitle.bold())
                        Text("按项目、会话与模型查看本地观测").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { store.refresh() } label: { Label("刷新", systemImage: "arrow.clockwise") }
                        .disabled(store.isScanning || store.enabled.isEmpty)
                }
                FilterBar(store: store)
                if store.overview.entries.isEmpty {
                    ContentUnavailableView {
                        Label("暂无用量", systemImage: "chart.bar")
                    } description: {
                        Text(store.enabled.isEmpty ? "选择本地数据来源后开始统计。" : "已启用的来源暂未提供可读取的用量。")
                    } actions: {
                        Button("查看数据来源") { store.page = .sources }
                    }
                }
                HStack(spacing: 14) {
                    MetricCard("观测 Token", store.report.totals.tokenText, "\(store.report.totals.events - store.report.totals.known) 条总量未知")
                    MetricCard("API 等价值", store.report.totals.costText, "已定价 Token 覆盖 \(store.report.totals.priceCoverageText)")
                    MetricCard("输出速度", speedLabel(store.report.totals.speed, "tok/s"), "\(store.report.totals.speedSamples) 条有效 · \(store.report.totals.events - store.report.totals.speedSamples) 条缺失")
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("用量墙").font(.headline)
                            Text("连续活跃 \(currentStreak) 天").foregroundStyle(.secondary).font(.caption)
                            Spacer()
                            Picker("显示指标", selection: $metric) {
                                ForEach(DisplayMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }.pickerStyle(.segmented).fixedSize()
                        }
                        YearWall(data: store.report.wall, metric: metric) { day in
                            store.filter.focusedDate = Calendar.current.dateInterval(of: .day, for: day)
                            store.filter.bucket = .hour
                        }
                        Text("近 365 天 · 无记录为空心，有记录但当前指标未知为斜纹。选择日期查看小时与项目。")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(6)
                }
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("用量趋势").font(.headline)
                            Spacer()
                            Picker("粒度", selection: $store.filter.bucket) {
                                ForEach(Bucket.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                            }.pickerStyle(.segmented).fixedSize()
                        }
                        TrendChart(bins: store.report.bins, bucket: store.filter.bucket, metric: metric) { interval in
                            store.filter.focusedDate = interval
                            if store.filter.bucket == .month { store.filter.bucket = .day }
                            else if store.filter.bucket == .day { store.filter.bucket = .hour }
                        }
                    }.padding(6)
                }
                GroupBox("项目排名") {
                    ProjectList(store: store)
                }
            }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("总览")
    }

    private var currentStreak: Int {
        let calendar = Calendar.current
        var day = calendar.startOfDay(for: .now)
        if (store.report.wall[day]?.tokens ?? 0) == 0 {
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { return 0 }
            day = previous
        }
        var length = 0
        while (store.report.wall[day]?.tokens ?? 0) > 0 {
            length += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { break }
            day = previous
        }
        return length
    }
}

func speedLabel(_ value: Double?, _ unit: String) -> String {
    value.map { $0.formatted(.number.precision(.fractionLength(1))) + " " + unit } ?? "—"
}

struct MetricCard: View {
    let name: String
    let value: String
    let detail: String
    init(_ name: String, _ value: String, _ detail: String) {
        self.name = name; self.value = value; self.detail = detail
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.bold()).monospacedDigit().lineLimit(1).minimumScaleFactor(0.65)
            Text(detail).font(.caption2).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(.quaternary.opacity(0.28), in: RoundedRectangle(cornerRadius: 9))
    }
}

struct FilterBar: View {
    @ObservedObject var store: DesktopStore

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker("范围", selection: $store.filter.preset) {
                    ForEach(DatePreset.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.frame(maxWidth: 155)
                Picker("工具", selection: $store.filter.source) {
                    Text("全部").tag(nil as SourceKind?)
                    ForEach(SourceKind.allCases, id: \.self) { Text($0.label).tag(Optional($0)) }
                }.frame(maxWidth: 180)
                Picker("项目", selection: $store.filter.project) {
                    Text("全部").tag(nil as String?)
                    ForEach(store.overview.projects, id: \.self) { Text($0).tag(Optional($0)) }
                }.frame(maxWidth: 200)
            }
            .onChange(of: store.filter.preset) { _, preset in
                store.filter.focusedDate = nil
                store.filter.bucket = preset == .today ? .hour : (preset == .all || preset == .year ? .month : .day)
            }
            HStack {
                Picker("模型", selection: $store.filter.model) {
                    Text("全部").tag(nil as String?)
                    ForEach(store.overview.models, id: \.self) { Text($0).tag(Optional($0)) }
                }.frame(maxWidth: 230)
                Picker("计费渠道", selection: $store.filter.billingChannel) {
                    Text("全部").tag(nil as String?)
                    ForEach(store.overview.billingChannels, id: \.self) { Text($0).tag(Optional($0)) }
                }.frame(maxWidth: 260)
            }
            if !store.overview.botSessions.isEmpty || store.filter.grokBotOnly {
                Toggle("只看 Grok Bot 活动", isOn: $store.filter.grokBotOnly)
                    .toggleStyle(.checkbox).font(.caption)
            }
            if store.filter.preset == .custom {
                HStack {
                    DatePicker("开始", selection: $store.filter.start, displayedComponents: .date)
                    DatePicker("结束", selection: $store.filter.end, displayedComponents: .date)
                }.fixedSize()
            }
            if let interval = store.filter.focusedDate {
                HStack {
                    Text("\(interval.start.formatted(date: .abbreviated, time: .shortened)) – \(interval.end.formatted(date: .abbreviated, time: .shortened))")
                        .foregroundStyle(.secondary)
                    Button("返回范围") { store.filter.focusedDate = nil }
                }.font(.caption)
            }
        }
    }
}

struct YearWall: View {
    let data: [Date: Totals]
    let metric: DisplayMetric
    let select: (Date) -> Void
    @State private var hover: Date?
    private let calendar = Calendar.current
    private var days: [Date] {
        let today = calendar.startOfDay(for: Date())
        return (-364...0).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
    }

    var body: some View {
        let dates = days
        let leading = dates.first.map { calendar.component(.weekday, from: $0) - 1 } ?? 0
        let columns = (leading + dates.count + 6) / 7
        let peak = data.values.compactMap(metric.value).max() ?? 0
        GeometryReader { geo in
            let cell = max(1, (geo.size.width - CGFloat(columns - 1) * 2) / CGFloat(columns))
            let row = min(cell, 12)
            Canvas { context, _ in
                for (index, date) in dates.enumerated() {
                    let offset = index + leading
                    let x = CGFloat(offset / 7) * (cell + 2)
                    let y = CGFloat(offset % 7) * (row + 2)
                    let rect = CGRect(x: x, y: y, width: cell, height: row)
                    let path = Path(roundedRect: rect, cornerRadius: 1.5)
                    if let totals = data[date], let value = metric.value(totals) {
                        let intensity = value > 0 && peak > 0 ? 0.25 + 0.75 * log1p(value) / log1p(peak) : 0.13
                        context.fill(path, with: .color(.green.opacity(intensity)))
                    } else {
                        context.stroke(path, with: .color(.secondary.opacity(0.25)), lineWidth: 0.7)
                        if data[date] != nil {
                            var hatch = Path()
                            hatch.move(to: CGPoint(x: rect.minX + 1, y: rect.maxY - 1))
                            hatch.addLine(to: CGPoint(x: rect.maxX - 1, y: rect.minY + 1))
                            context.stroke(hatch, with: .color(.secondary), lineWidth: 1)
                        }
                    }
                    if hover == date { context.stroke(path, with: .color(.primary), lineWidth: 1.2) }
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let loc): hover = day(at: loc, cell: cell, row: row, dates: dates, leading: leading)
                case .ended: hover = nil
                }
            }
            .onTapGesture { loc in
                if let day = day(at: loc, cell: cell, row: row, dates: dates, leading: leading) { select(day) }
            }
        }.frame(height: 97)
        if let first = dates.first, let last = dates.last {
            HStack {
                Text(first.formatted(date: .abbreviated, time: .omitted))
                Spacer()
                Text(last.formatted(date: .abbreviated, time: .omitted))
            }.font(.caption2).foregroundStyle(.secondary)
        }
        if let hover {
            let total = data[hover]
            Text("\(hover.formatted(date: .long, time: .omitted)) · \(total?.tokenText ?? "无观测") token · \(total?.costText ?? "—")")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func day(at loc: CGPoint, cell: CGFloat, row: CGFloat, dates: [Date], leading: Int) -> Date? {
        guard loc.x >= 0, loc.y >= 0, loc.y < (row + 2) * 7 else { return nil }
        let index = Int(loc.x / (cell + 2)) * 7 + Int(loc.y / (row + 2)) - leading
        return dates.indices.contains(index) ? dates[index] : nil
    }
}

struct TrendChart: View {
    let bins: [Date: Totals]
    let bucket: Bucket
    let metric: DisplayMetric
    let select: (DateInterval) -> Void
    private var dates: [Date] { bins.keys.sorted() }

    var body: some View {
        if dates.isEmpty {
            Text("此范围暂无分时记录").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 130)
        } else {
            Chart(dates, id: \.self) { date in
                if let amount = bins[date].flatMap(metric.value) {
                    BarMark(x: .value("时间", date, unit: bucket.component), y: .value(metric.rawValue, amount))
                        .foregroundStyle(.green.gradient)
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onTapGesture { position in
                            guard let frame = proxy.plotFrame else { return }
                            let rect = geo[frame]
                            guard rect.contains(position),
                                  let date: Date = proxy.value(atX: position.x - rect.minX),
                                  let interval = Calendar.current.dateInterval(of: bucket.component, for: date) else { return }
                            select(interval)
                        }
                }
            }
            .frame(height: 155)
        }
    }
}
