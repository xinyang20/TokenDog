import AppKit
import SwiftUI
import TokenDogCore

struct MenuStatusReading {
    let short: String
    let description: String
    let scope: String

    static func labels(for metrics: [MenuMetricChoice], readings: [Self]) -> [String] {
        let values = readings.map(\.short)
        guard metrics.count == 2, readings.count == 2, metrics[0] != metrics[1] else { return values }
        guard metrics[0].menuFamily == metrics[1].menuFamily else {
            return values == ["—", "—"] ? metrics.map { Bundle.main.localizedString(forKey: $0.menuFamily.rawValue, value: nil, table: nil) + " —" } : values
        }
        let names = readings.map { $0.scope.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
        if names[0] == names[1] {
            // Same tool, different ledger periods: the numeric labels already carry 今 or 7日.
            switch metrics[0] {
            case .tokens, .dollars:
                return zip(metrics, values).map { metric, value in
                    guard value == "—" else { return value }
                    switch metric {
                    case .tokens(let period, _), .dollars(let period, _): return period.title + " —"
                    default: return value
                    }
                }
            default: return ["① " + values[0], "② " + values[1]]
            }
        }
        let differingIndex = zip(names[0], names[1]).prefix { $0 == $1 }.count
        let scopes = names.map { compactScope($0, differingAt: differingIndex) }
        if scopes[0] == scopes[1] {
            // Repeated characters can abbreviate identically even when the full lengths differ.
            return ["① " + values[0], "② " + values[1]]
        }
        return zip(scopes, values).map { $0 + " " + $1 }
    }

    static func fullDescription(for readings: [Self]) -> String {
        (["TokenDog"] + readings.map(\.description)).joined(separator: "，")
    }

    private static func compactScope(_ name: String, differingAt index: Int) -> String {
        let limit = 10
        guard name.count > limit else { return name }
        let chars = Array(name)
        // Keep the actual difference even when two long names share both their prefix and suffix.
        let count = limit - 2
        let start = min(max(0, index - 2), chars.count - count)
        let end = start + count
        return (start > 0 ? "…" : "") + String(chars[start..<end]) + (end < chars.count ? "…" : "")
    }
}

/// Redraw at the reported deadlines. Only a visible countdown needs intervening minute ticks.
struct MenuQuotaTimeline: TimelineSchedule, Hashable {
    let resets: [Date]
    let lastCountdownReset: Date?

    init(countdownDates: [Date]) {
        resets = Array(Set(countdownDates)).sorted()
        lastCountdownReset = resets.last
    }

    init(metrics: [MenuMetricChoice], options: [MenuQuotaOption]) {
        var dates = Set<Date>()
        var countdowns = [Date]()
        for metric in metrics {
            switch metric {
            case .percent(let id), .reset(let id):
                guard let end = options.first(where: { $0.id == id })?.resetsAt else { continue }
                dates.insert(end)
                if case .reset = metric { countdowns.append(end) }
            default: continue
            }
        }
        resets = dates.sorted()
        lastCountdownReset = countdowns.max()
    }

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
        AnySequence(sequence(first: startDate) { date in
            let nextReset = resets.first { $0 > date }
            guard let lastCountdownReset, date < lastCountdownReset else { return nextReset }
            let minute = floor(date.timeIntervalSinceReferenceDate / 60) + 1
            let nextMinute = Date(timeIntervalSinceReferenceDate: minute * 60)
            return min(nextReset ?? lastCountdownReset, nextMinute)
        })
    }
}

struct MenuLabel: View {
    @ObservedObject var store: DesktopStore
    @ObservedObject var quotas: QuotaCenter = .shared
    @ObservedObject var updates: UpdateCenter = .shared

    var body: some View {
        if updates.isRequired { Image(nsImage: TokenDogMark.image).accessibilityLabel("需要更新 TokenDog") } else { status }
    }

    @ViewBuilder private var status: some View {
        let date = Date.now
        let metrics = store.menuConfiguration.metrics
        let usesAccount = metrics.contains { metric in
            switch metric { case .percent, .reset, .balance: true; default: false }
        }
        let options = usesAccount ? quotas.menuQuotaOptions(at: date) : []
        let timeline = MenuQuotaTimeline(metrics: metrics, options: options)
        if timeline.resets.contains(where: { $0 > date }) {
            TimelineView(timeline) { context in
                let tick = max(context.date, .now)
                label(at: tick, options: quotas.menuQuotaOptions(at: tick))
            }.id(timeline)
        } else {
            label(at: date, options: options)
        }
    }

    private func label(at date: Date, options: [MenuQuotaOption]) -> some View {
        let config = store.menuConfiguration
        let metrics = config.metrics
        let readings = metrics.map { store.metricReading($0, options: options, at: date, paired: metrics.count > 1) }
        let labels = MenuStatusReading.labels(for: metrics, readings: readings)
        let description = MenuStatusReading.fullDescription(for: readings)
        let icon = MenuStatusArtwork.image(icon: config.icon, readings: labels, stacked: config.stacked)
        return Image(nsImage: icon).accessibilityLabel(description).help(description)
    }
}

extension DesktopStore {
    func metricReading(_ metric: MenuMetricChoice, options: [MenuQuotaOption], at now: Date, paired: Bool) -> MenuStatusReading {
        let source = metric.tool?.label ?? String(localized: "全部工具")
        switch metric {
        case let .tokens(period, tool), let .dollars(period, tool):
            let key = MenuStatusTotals.Key(period, source: tool, now: now, calendar: .current)
            let totals = key.flatMap { menuTotals.values[$0] }
            let isDollars: Bool
            if case .dollars = metric { isDollars = true } else { isDollars = false }
            let text: String
            if isDollars {
                text = totals.flatMap { $0.pricedEvents > 0 ? "≈" + $0.totalMoney.formatted : nil } ?? "—"
            } else {
                text = totals?.tokenText ?? "—"
            }
            let periodLabel = period == .week ? String(localized: "7日 ") : (paired ? String(localized: "今 ") : "")
            let full = source + " " + period.title + (isDollars ? String(localized: " API 等价值 ") : String(localized: " Token 用量 ")) + text
            return .init(short: text == "—" ? text : periodLabel + text, description: full, scope: source)
        case .speed(let tool):
            let rates = scans.harnessMonitor.menuRates
            let active = rates.filter { tool == nil || $0.key.tool == tool?.tool }.values.max { $0.date < $1.date }
            let value = ShortFormat.speed(active?.value)
            return .init(short: value, description: String(localized: "\(source) 当前输出速度 \(value)"), scope: source)
        case let .percent(id), let .reset(id), let .balance(id):
            let option = options.first { $0.id == id }
            let name: String
            let value: String
            switch metric {
            case .percent:
                name = NumberDisplay.shared.quotaLabel
                value = option?.percentText ?? "—"
            case .reset:
                name = String(localized: "重置倒计时")
                value = option?.countdownText ?? "—"
            default:
                name = String(localized: "账户余额")
                value = option?.balanceText ?? "—"
            }
            let title = option?.title ?? id.unavailableTitle
            return .init(short: value, description: title + " " + name + " " + value, scope: title)
        }
    }
}

private extension MenuMetricChoice {
    enum Family: String {
        case tokens = "Token", dollars = "美元", rate = "速度", percent = "额度", countdown = "重置", balance = "余额"
    }
    var menuFamily: Family {
        switch self {
        case .tokens: .tokens
        case .dollars: .dollars
        case .speed: .rate
        case .percent: .percent
        case .reset: .countdown
        case .balance: .balance
        }
    }
}

/// MenuBarExtra consumes one native image. Draw in points so both label rows fit within
/// the system status item, including when an attached display uses another backing scale.
@MainActor enum MenuStatusArtwork {
    static func image(icon: MenuIconChoice, readings: [String], stacked: Bool) -> NSImage {
        let rows = stacked && readings.count > 1 ? readings : [readings.joined(separator: " · ")]
        let twoRows = rows.count == 2
        let font = NSFont.monospacedDigitSystemFont(ofSize: twoRows ? 9 : 12, weight: twoRows ? .semibold : .regular)
        let mark: NSImage?
        var fallback: String?
        switch icon {
        case .dog: mark = TokenDogMark.image
        case .paw: mark = NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: nil)
        case .hidden: mark = nil
        case let .tool(source):
            mark = SourceBrandMark.installedImage(for: source)
            if mark == nil { fallback = String(source.label.prefix(2)) }
        }
        let isBranded: Bool
        if case .tool = icon { isBranded = mark != nil } else { isBranded = false }
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: isBranded ? NSColor.labelColor : NSColor.black]
        let textWidth = ceil(rows.map { ($0 as NSString).size(withAttributes: attrs).width }.max() ?? 0)
        let iconWidth: CGFloat = (mark != nil || fallback != nil) ? 18 : 0
        let inset = iconWidth + (iconWidth > 0 && textWidth > 0 ? 4 : 0)
        let size = NSSize(width: max(1, inset + textWidth), height: twoRows ? 22 : 18)
        let replacement = fallback
        let image = NSImage(size: size, flipped: false) { bounds in
            let iconRect = NSRect(x: 0, y: floor((bounds.height - 18) / 2), width: 18, height: 18)
            if let mark {
                mark.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1)
            } else if let replacement {
                (replacement as NSString).draw(at: NSPoint(x: 1, y: (bounds.height - 15) / 2), withAttributes: attrs)
            }
            for (index, text) in rows.enumerated() {
                let height = (text as NSString).size(withAttributes: attrs).height
                let mid = twoRows ? bounds.height * (index == 0 ? 0.75 : 0.25) : bounds.midY
                (text as NSString).draw(at: NSPoint(x: inset, y: mid - height / 2), withAttributes: attrs)
            }
            return true
        }
        image.isTemplate = !isBranded
        return image
    }
}
