import Charts
import SwiftUI
import TokenDogCore

struct MenuUsageSection: View {
    @ObservedObject var moneyDisplay = MoneyDisplay.shared
    let window: MenuUsageWindow
    let service: TokenDogService?
    let revision: Int
    let retry: Int
    let phase: QueryPhase

    @State private var summary: MenuUsageSummary?
    @State private var queryFailed = false

    private struct Request: Equatable {
        let service: ObjectIdentifier?
        let revision: Int
        let retry: Int
    }

    private var status: String {
        if queryFailed || (service == nil && phase == .failed) || (DemoMode.isEnabled && DemoMode.state == .failed) { return String(localized: "用量读取失败") }
        if summary == nil { return String(localized: "正在读取用量…") }
        return summary?.events == 0 ? String(localized: "暂无用量记录") : String(localized: "暂无可用 Token 读数")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    metric(String(localized: "Token 用量"), value: ShortFormat.tokens(summary?.tokens))
                    Rectangle().fill(Theme.onHero.opacity(0.22)).frame(width: 1, height: 32)
                    metric(String(localized: "API 等价值"), value: summary.map { MoneyDisplay.shared.value($0.money, total: true).formatted } ?? "—")
                }
                Text(window.period == .today ? String(localized: "分时用量") : String(localized: "每日用量"))
                    .font(Theme.small.weight(.semibold)).foregroundStyle(Theme.onHero)
                if let summary, !summary.observedSegments.isEmpty {
                    MenuTrendChart(summary: summary, period: window.period)
                } else {
                    Text(summary?.tokens == nil ? status : (window.period == .today ? String(localized: "暂无可归入单个小时的读数") : String(localized: "暂无可归入单日的读数")))
                        .font(Theme.small).foregroundStyle(Theme.onHero.opacity(0.87))
                        .frame(maxWidth: .infinity, minHeight: 46, alignment: .center)
                }
            }
            .padding(13)
            .background(LinearGradient(colors: [Theme.heroStart, Theme.heroEnd], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 12))

            VStack(alignment: .leading, spacing: 7) {
                Text("工具用量前三").font(Theme.label.weight(.semibold))
                if let tools = summary?.tools, !tools.isEmpty {
                    ForEach(tools) { tool in
                        UsageShareRow(mark: .tool(tool.source, String(tool.id.prefix(2))), name: tool.source?.label ?? tool.id,
                                      tokens: tool.tokens, share: tool.share)
                    }
                } else {
                    Text(status).font(Theme.small).foregroundStyle(Theme.muted)
                }
            }
        }
        .task(id: Request(service: service.map(ObjectIdentifier.init), revision: revision, retry: retry)) {
            guard let service else { return }
            if DemoMode.isEnabled, DemoMode.state == .loading || DemoMode.state == .failed { return }
            do {
                let loaded = try await MenuUsageSummary.load(window, from: service)
                try Task.checkCancellation()
                summary = loaded
                queryFailed = false
            } catch is CancellationError {
                // SwiftUI cancels the old range or revision when the selection changes.
            } catch {
                guard !Task.isCancelled else { return }
                summary = nil
                queryFailed = true
            }
        }
    }

    private func metric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(Theme.small).foregroundStyle(Theme.onHero.opacity(0.86))
            Text(value).font(.system(size: 25, weight: .bold, design: Theme.numberDesign).monospacedDigit())
                .foregroundStyle(Theme.onHero).lineLimit(1).minimumScaleFactor(0.65)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct UsageShareRow: View {
    enum Mark {
        case tool(SourceKind?, String)
        case dot(Color)
    }
    let mark: Mark
    let name: String
    let tokens: Int
    let share: Double?
    var shareDigits = 0...1
    var shareWidth: CGFloat = 42

    var body: some View {
        HStack(spacing: 6) {
            switch mark {
            case let .tool(source, wordmark): SourceBrandMark(source: source, wordmark: wordmark, size: 16)
            case .dot(let color): Circle().fill(color).frame(width: 7, height: 7).frame(width: 16, height: 16)
            }
            Text(name).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            Text(ShortFormat.tokens(tokens)).monospacedDigit()
            Text(share?.formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(shareDigits))) ?? "—")
                .foregroundStyle(Theme.muted).monospacedDigit()
                .frame(minWidth: shareWidth, alignment: .trailing)
        }
        .font(Theme.label)
        .accessibilityElement(children: .combine)
    }
}

struct MenuTrendChart: View {
    let summary: MenuUsageSummary
    let period: MenuPeriod
    var height: CGFloat = 38

    private func tick(_ date: Date) -> String {
        if period == .today {
            return date.formatted(.dateTime.locale(AppLanguage.locale).hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
        }
        return date.formatted(.dateTime.locale(AppLanguage.locale).month(.twoDigits).day(.twoDigits))
    }

    var body: some View {
        let bins = summary.trend
        VStack(spacing: 3) {
            Chart {
                RuleMark(y: .value(String(localized: "基线"), 0)).foregroundStyle(Theme.onHero.opacity(0.25))
                ForEach(summary.observedSegments, id: \.startIndex) { segment in
                    ForEach(segment.indices, id: \.self) { index in
                        if let tokens = bins[index].tokens {
                            let x = PlottableValue.value(String(localized: "时段"), index)
                            let y = PlottableValue.value("Token", tokens)
                            if segment.count == 1 {
                                PointMark(x: x, y: y).symbolSize(18).foregroundStyle(Theme.heroAccent)
                                    .accessibilityLabel(tick(bins[index].date)).accessibilityValue("\(tokens) Token")
                            } else {
                                let series = PlottableValue.value(String(localized: "连续观测"), segment.startIndex)
                                AreaMark(x: x, y: y, series: series, stacking: .unstacked)
                                    .foregroundStyle(LinearGradient(colors: [Theme.heroAccent.opacity(0.36), .clear],
                                                                    startPoint: .top, endPoint: .bottom))
                                    .accessibilityHidden(true)
                                LineMark(x: x, y: y, series: series)
                                    .foregroundStyle(Theme.heroAccent).lineStyle(StrokeStyle(lineWidth: 1.8))
                                    .accessibilityLabel(tick(bins[index].date)).accessibilityValue("\(tokens) Token")
                            }
                        }
                    }
                }
            }
            .chartXScale(domain: 0...max(1, bins.count - 1))
            .chartYScale(domain: 0...max(1, bins.compactMap(\.tokens).max() ?? 1))
            .chartXAxis(.hidden).chartYAxis(.hidden).frame(height: height)
            if let first = bins.first, let last = bins.last {
                HStack {
                    Text(tick(first.date))
                    Spacer()
                    Text(tick(bins[bins.count / 2].date))
                    Spacer()
                    Text(tick(last.date))
                }.font(.system(size: 9).monospacedDigit()).foregroundStyle(Theme.onHero.opacity(0.83))
                    .accessibilityHidden(true)
            }
        }
    }
}
