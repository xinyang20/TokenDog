import SwiftUI
import Charts
import TokenDogCore

extension QuotaCenter {
    func forecast(_ line: QuotaDisplayLine, now: Date, retained: Bool) -> QuotaForecast {
        .calculate(sample: line.forecastSample, record: line.forecastSample.flatMap(forecastRecord),
                   now: now, refreshMinutes: minutes, retained: retained,
                   history: cachedForecastHistory(line.forecastSample)?.history ?? .init())
    }
}

extension View {
    func loadsForecastHistory(_ line: QuotaDisplayLine, center: QuotaCenter) -> some View {
        task(id: line.forecastSample) { await center.loadForecastHistory(for: line.forecastSample) }
    }
}

private func number(_ value: Double) -> String {
    value.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(0...1)))
}

extension QuotaForecast {
    var exhaustsEarly: Bool {
        if case .pace(let pace) = self, let end = pace.forecast.exhaustion, end < pace.reset { return true }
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
        case .pace(let pace):
            Self.summary(pace.forecast, reset: pace.reset, now: now) + (pace.blended ? "" : " · " + String(localized: "按全窗口平均"))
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
        guard case .pace(let pace) = self, let end = pace.forecast.exhaustion, end < pace.reset else { return summary(now: now) }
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
    @ObservedObject var center: QuotaCenter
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
        }.buttonStyle(.plain).loadsForecastHistory(line, center: center).popover(isPresented: $show) {
            ForecastDetails(line: line, center: center, now: now, retained: retained)
                .font(Theme.small).padding(12)
        }
    }
}

struct ForecastDetails: View {
    let line: QuotaDisplayLine
    @ObservedObject var center: QuotaCenter
    let now: Date
    let retained: Bool

    var body: some View {
        let forecast = center.forecast(line, now: now, retained: retained)
        let cached = center.cachedForecastHistory(line.forecastSample)
        VStack(alignment: .leading, spacing: 6) {
            if case .pace(let pace) = forecast {
                switch pace.recent {
                case .insufficient: Text("最近 1 小时：缺少相隔至少 20 分钟的读数")
                case .decreased: Text("最近 1 小时：读数曾下降")
                case .estimate(let rate): Text("最近 1 小时：每小时 \(number(rate))%")
                }
                Text("本窗口平均每小时 \(number(pace.average.hourlyRate))%")
                Text(pace.blended ? String(localized: "预测从最近 1 小时速度出发，其影响每 2 小时减半，逐渐回到本窗口平均")
                     : String(localized: "近期读数不可用，按本窗口平均预测"))
                    .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                Text(deviation(pace.deviation))
                if let daily = pace.dailyAllowance { Text("每日可用 \(number(daily))%") }
                if cached != nil, cached?.history == nil { Text("历史读数未能读取") }
                ForecastChart(pace: pace, curve: cached?.history?.curve ?? [], now: now)
            } else { Text(forecast.summary(now: now)) }
        }.frame(width: 270, alignment: .leading)
         .loadsForecastHistory(line, center: center)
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
        let observed = curve.filter { $0.date >= pace.start && $0.date < pace.observation.date } + [pace.observation]
        let end = min(pace.forecast.exhaustion ?? pace.reset, pace.reset)
        let projected = (0...24).map { step in
            let date = pace.observation.date.addingTimeInterval(end.timeIntervalSince(pace.observation.date) * Double(step) / 24)
            return ForecastPoint(date, pace.forecast.used(at: date))
        }
        Chart {
            RuleMark(y: .value("100%", 100)).foregroundStyle(Theme.muted)
            RuleMark(x: .value(String(localized: "现在"), now)).foregroundStyle(Theme.muted.opacity(0.5))
            ForEach([ForecastPoint(pace.start, 0), ForecastPoint(pace.reset, 100)], id: \.date) { point in
                line(point, "baseline").lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3])).foregroundStyle(Theme.muted)
            }
            ForEach(observed, id: \.date) { point in
                line(point, "history").foregroundStyle(Theme.accent)
            }
            ForEach(projected, id: \.date) { point in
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
