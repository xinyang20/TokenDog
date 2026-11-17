import SwiftUI
import Charts
import TokenDogCore

extension QuotaCenter {
    func forecast(_ line: QuotaDisplayLine, now: Date, retained: Bool, history: ForecastHistory = .init()) -> QuotaForecast {
        .calculate(sample: line.forecastSample, record: line.forecastSample.flatMap(forecastRecord),
                   now: now, refreshMinutes: minutes, retained: retained, history: history)
    }
}

private func number(_ value: Double) -> String {
    value.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(0...1)))
}

extension QuotaForecast {
    var exhaustsEarly: Bool {
        if case .pace(let pace) = self, let end = pace.average.exhaustion, end < pace.reset { return true }
        return false
    }
    @MainActor var color: Color { exhaustsEarly ? Theme.warning : Theme.muted }

    fileprivate static func summary(_ projection: Projection, reset: Date, now: Date) -> String {
        if let end = projection.exhaustion, end < reset {
            let lead = QuotaClock.remaining(until: reset, now: end)
            if end <= now { return String(localized: "预计已用完 · 比重置早 \(lead)") }
            let left = QuotaClock.remaining(until: end, now: now)
            return String(localized: "约 \(left)后用完 · 比重置早 \(lead)")
        }
        return String(localized: "可撑到重置 · 重置时约剩 \(number(projection.remainingAtReset))%")
    }

    func summary(now: Date) -> String {
        switch self {
        case .pace(let pace): Self.summary(pace.average, reset: pace.reset, now: now)
        case .unavailable(.nonPeriodic): String(localized: "非周期额度")
        case .unavailable(.missingBounds): String(localized: "窗口起止时间不完整")
        case .unavailable(.unknownCap): String(localized: "额度上限未知")
        case .unavailable(.starting): String(localized: "刚开始，暂不预测")
        case .unavailable(.stale): String(localized: "读数陈旧")
        case .unavailable(.expired): String(localized: "已重置，等待新数据")
        case .unavailable(.unused): String(localized: "尚无消耗")
        case .unavailable(.exhausted): String(localized: "已用完")
        }
    }

    func brief(now: Date) -> String {
        guard case .pace(let pace) = self, let end = pace.average.exhaustion, end < pace.reset else { return summary(now: now) }
        if end <= now { return String(localized: "已用完") }
        return String(localized: "约 \(QuotaClock.remaining(until: end, now: now))后用完")
    }
}
struct ForecastBar: View {
    let percent: Double
    let color: Color
    let forecast: QuotaForecast

    var body: some View {
        SignalBar(ratio: NumberDisplay.shared.quotaPercent(percent) / 100, color: color)
            .overlay {
                if case .pace(let pace) = forecast {
                    GeometryReader { area in
                        Rectangle().fill(pace.deviation > 3 ? Theme.warning : Theme.good)
                            .frame(width: 2, height: area.size.height + 4)
                            .position(x: area.size.width * NumberDisplay.shared.quotaPercent(pace.expected) / 100, y: area.size.height / 2)
                    }
                }
            }.accessibilityHidden(true)
    }
}

struct ForecastSummary: View {
    let line: QuotaDisplayLine
    let center: QuotaCenter
    let now: Date
    let retained: Bool
    @State private var show = false
    var body: some View {
        let forecast = center.forecast(line, now: now, retained: retained)
        Button { show.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(forecast.summary(now: now)).fixedSize(horizontal: false, vertical: true)
                Image(systemName: "info.circle")
            }.font(Theme.small).foregroundStyle(forecast.color)
        }.buttonStyle(.plain).popover(isPresented: $show) {
            ForecastDetails(line: line, center: center, now: now, retained: retained)
                .font(Theme.small).padding(12)
        }
    }
}

struct ForecastDetails: View {
    let line: QuotaDisplayLine
    let center: QuotaCenter
    let now: Date
    let retained: Bool
    @State private var loaded: SubscriptionWindowSample?
    @State private var history = ForecastHistory()
    @State private var failed = false

    var body: some View {
        let forecast = center.forecast(line, now: now, retained: retained,
            history: loaded == line.forecastSample ? history : .init())
        VStack(alignment: .leading, spacing: 6) {
            if case .pace(let pace) = forecast {
                Text("本窗口平均每小时 \(number(pace.average.hourlyRate))%")
                Text(deviation(pace.deviation))
                switch pace.recent {
                case .insufficient: Text("最近 1 小时：缺少相隔至少 20 分钟的读数")
                case .decreased: Text("最近 1 小时：读数曾下降")
                case .estimate(let projection):
                    Text("最近 1 小时：每小时 \(number(projection.hourlyRate))%")
                    Text(QuotaForecast.summary(projection, reset: pace.reset, now: now))
                }
                if let daily = pace.dailyAllowance { Text("每日可用 \(number(daily))%") }
                if failed { Text("历史读数未能读取") }
                ForecastChart(pace: pace, curve: loaded == line.forecastSample ? history.curve : [], now: now)
            } else { Text(forecast.summary(now: now)) }
        }.frame(width: 270, alignment: .leading)
         .task(id: HistoryRequest(sample: line.forecastSample, start: start(forecast))) {
             guard let sample = line.forecastSample, let start = start(forecast) else { return }
             do {
                 let result = try await center.forecastHistory(for: sample, start: start)
                 try Task.checkCancellation()
                 history = result; loaded = sample; failed = false
             } catch {
                 if !Task.isCancelled { failed = true; loaded = nil }
             }
         }
    }

    private struct HistoryRequest: Equatable { let sample: SubscriptionWindowSample?; let start: Date? }
    private func start(_ forecast: QuotaForecast) -> Date? {
        if case .pace(let pace) = forecast { return pace.start }
        return nil
    }

    private func deviation(_ d: Double) -> String {
        let magnitude = abs(d)
        let level: String
        switch magnitude {
        case ...2: level = String(localized: "与匀速持平")
        case ...6: level = d > 0 ? String(localized: "略快") : String(localized: "略慢")
        case ...12: level = d > 0 ? String(localized: "偏快") : String(localized: "偏慢")
        default: level = d > 0 ? String(localized: "明显偏快") : String(localized: "明显偏慢")
        }
        return String(localized: "\(level) · 偏差 \(number(d)) 个百分点")
    }
}

private struct ForecastChart: View {
    let pace: QuotaForecast.Pace
    let curve: [ForecastPoint]
    let now: Date

    var body: some View {
        let observed = curve.filter { $0.date < pace.observation.date } + [pace.observation]
        let end = min(pace.average.exhaustion ?? pace.reset, pace.reset)
        Chart {
            RuleMark(y: .value("100%", 100)).foregroundStyle(Theme.muted)
            RuleMark(x: .value(String(localized: "现在"), now)).foregroundStyle(Theme.muted.opacity(0.5))
            ForEach([ForecastPoint(pace.start, 0), ForecastPoint(pace.reset, 100)], id: \.date) { point in
                line(point, "baseline").lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3])).foregroundStyle(Theme.muted)
            }
            ForEach(observed, id: \.date) { point in
                line(point, "history").foregroundStyle(Theme.accent)
            }
            ForEach([pace.observation, ForecastPoint(end, 100 - pace.average.remainingAtReset)], id: \.date) { point in
                line(point, "forecast").lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 3])).foregroundStyle(Theme.accent)
            }
            PointMark(x: .value(String(localized: "时间"), pace.observation.date), y: .value(String(localized: "已用"), pace.observation.used)).foregroundStyle(Theme.accent)
        }.chartXScale(domain: pace.start...pace.reset).chartYScale(domain: 0...100)
         .frame(height: 125).accessibilityLabel("额度用量预测曲线")
    }

    private func line(_ point: ForecastPoint, _ series: String) -> LineMark {
        LineMark(x: .value(String(localized: "时间"), point.date), y: .value(String(localized: "已用"), point.used), series: .value("series", series))
    }
}
