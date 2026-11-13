import Foundation
import TokenDogCore

struct ShareRank: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let share: Double
    let tokens: Int
}

struct ShareRankGroup: Equatable, Sendable {
    var items: [ShareRank] = []
    var otherCount = 0
    var otherShare = 0.0
    var isEmpty: Bool { items.isEmpty }
}

struct ShareSlice: Equatable, Sendable {
    let label: String
    let share: Double
}

struct ShareCardData: Equatable, Sendable {
    var periodTitle = ""
    var periodRange = ""
    var periodCode = "all"
    var tokens: Int?
    var tokensShort = "—"
    var tokensExact = "—"
    var cost: String?
    var costNotes: [String] = []
    var coverage = "—"
    var cacheHitRate = "—"
    var composition: [ShareSlice] = []
    var models = ShareRankGroup()
    var tools = ShareRankGroup()
    var projects = ShareRankGroup()
    var trend: [Double] = []
    var trendBucket = LedgerBucket.day
    var sessions = "0"
    var requests = "0"
    var activeProjects = "0"
    var activeDays: Int?
    var spanDays: Int?
    var filters: [String] = []
    var projectFilter: String?
    var insight = ""
    var generatedAt = Date.distantPast

    var activeDaysText: String? {
        guard let activeDays, let spanDays else { return nil }
        return String(localized: "\(activeDays.formatted(.number.locale(AppLanguage.locale))) / \(spanDays.formatted(.number.locale(AppLanguage.locale))) 天")
    }
    var trendCaption: String {
        switch trendBucket {
        case .hour: String(localized: "按小时")
        case .day: String(localized: "按日")
        case .month: String(localized: "按月")
        }
    }
    var generatedText: String {
        generatedAt.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale))
    }
    var fileName: String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        return "TokenDog-\(day.string(from: generatedAt))-\(periodCode).png"
    }
    func filterLine(showsProjects: Bool) -> String? {
        var parts = filters
        if let projectFilter {
            parts.append(showsProjects ? projectFilter : String(localized: "已按项目筛选"))
        }
        return parts.isEmpty ? nil : String(localized: "仅含：\(parts.joined(separator: " · "))")
    }
}

enum SharePercent {
    static func text(_ value: Double) -> String {
        value.formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(0...1)))
    }
}

@MainActor enum ShareCardBuilder {
    static func make(dashboard: LedgerDashboard, filter: UsageFilter, daily: [Date: LedgerTotals],
                     earliest: Date?, projectName: String?, now: Date = .now,
                     calendar: Calendar = .current) -> ShareCardData {
        let totals = dashboard.totals
        let interval = filter.interval(now: now, calendar: calendar)
        var data = ShareCardData()
        data.generatedAt = now
        data.periodTitle = periodTitle(filter)
        data.periodCode = periodCode(filter)
        data.periodRange = periodRange(interval ?? earliest.map { DateInterval(start: min($0, now), end: now) }, calendar: calendar)
        if totals.known > 0 {
            data.tokens = totals.tokens
            data.tokensShort = ShortFormat.tokens(totals.tokens)
            data.tokensExact = totals.tokens.formatted(.number.locale(AppLanguage.locale))
        }
        if !totals.money.isEmpty || totals.usdEvents > 0 || totals.cnyEvents > 0 {
            let partial = totals.pricedEvents > 0 && totals.pricedEvents < totals.events ? "≥ " : ""
            if totals.money.isEmpty {
                data.cost = totals.costText(compact: true)
            } else {
                let money = totals.totalMoney
                data.cost = partial + money.formatted
                data.costNotes = money.fallbackMonths.sorted().map { String(localized: "暂用 \($0) 汇率") }
                if money.missingRate { data.costNotes.append(String(localized: "缺月汇率")) }
            }
        }
        if totals.tokens > 0 { data.coverage = SharePercent.text(Double(totals.pricedTokens) / Double(totals.tokens)) }
        data.cacheHitRate = totals.cacheHitRate
        let parts = [(String(localized: "输入"), totals.input), (String(localized: "输出"), totals.output),
                     (String(localized: "缓存读取"), totals.cacheRead), (String(localized: "缓存写入"), totals.cacheWrite)]
        let known = parts.reduce(0) { $0 + $1.1 }
        if known > 0 { data.composition = parts.map { ShareSlice(label: $0.0, share: Double($0.1) / Double(known)) } }
        data.models = rank(dashboard.models, total: totals.tokens) { ShortFormat.model($0.key) }
        data.tools = rank(dashboard.sources, total: totals.tokens) { SourceKind(rawValue: $0.key)?.label ?? $0.displayName }
        data.projects = rank(dashboard.projects, total: totals.tokens) { ShortFormat.project($0.displayName) }
        let bucket = filter.summaryBucket(now: now)
        data.trendBucket = bucket
        data.trend = trend(dashboard.series, bucket: bucket, interval: interval, now: now, calendar: calendar)
        data.sessions = dashboard.sessionCount.formatted(.number.locale(AppLanguage.locale))
        data.requests = totals.events.formatted(.number.locale(AppLanguage.locale))
        data.activeProjects = dashboard.projectCount.formatted(.number.locale(AppLanguage.locale))
        if let span = activeSpan(interval: interval, earliest: earliest, now: now, calendar: calendar) {
            let active = daily.filter { span.contains($0.key) && $0.key < span.end && $0.value.known > 0 }.count
            let days = calendar.dateComponents([.day], from: span.start, to: span.end).day ?? 0
            if days >= 2 { (data.activeDays, data.spanDays) = (active, days) }
        }
        if let source = filter.source { data.filters.append(source.label) }
        if let model = filter.model { data.filters.append(ShortFormat.model(model)) }
        if let channel = filter.billingChannel { data.filters.append(channelTitle(channel)) }
        if filter.grokBotOnly { data.filters.append("Grok Bot") }
        if let project = filter.project { data.projectFilter = ShortFormat.project(projectName ?? project) }
        data.insight = insight(data, totals: totals)
        return data
    }

    static func periodTitle(_ filter: UsageFilter) -> String {
        guard let focused = filter.focusedDate else { return filter.preset.title }
        return focused.duration <= 3600 ? String(localized: "所选小时") : String(localized: "所选日期")
    }

    static func periodCode(_ filter: UsageFilter) -> String {
        if filter.focusedDate != nil { return "day" }
        switch filter.preset {
        case .today: return "today"
        case .week: return "7d"
        case .month: return "30d"
        case .thisWeek: return "this-week"
        case .thisMonth: return "this-month"
        case .year: return "year"
        case .all: return "all"
        case .custom: return "custom"
        }
    }

    static func periodRange(_ interval: DateInterval?, calendar: Calendar) -> String {
        guard let interval else { return "—" }
        let day = Date.FormatStyle(date: .numeric, time: .omitted, locale: AppLanguage.locale, calendar: calendar)
        if interval.duration <= 3600 {
            let time = Date.FormatStyle(date: .omitted, time: .shortened, locale: AppLanguage.locale, calendar: calendar)
            return interval.start.formatted(day) + " " + interval.start.formatted(time) + "–" + interval.end.formatted(time)
        }
        let last = interval.end.addingTimeInterval(-1)
        if calendar.isDate(interval.start, inSameDayAs: last) { return interval.start.formatted(day) }
        return interval.start.formatted(day) + " – " + last.formatted(day)
    }

    static func rank(_ groups: [LedgerGroup], total: Int, name: (LedgerGroup) -> String) -> ShareRankGroup {
        let rows = groups.filter { $0.totals.tokens > 0 }.sorted {
            $0.totals.tokens != $1.totals.tokens ? $0.totals.tokens > $1.totals.tokens : $0.key < $1.key
        }
        guard total > 0 else { return ShareRankGroup() }
        var result = ShareRankGroup()
        result.items = rows.prefix(3).map {
            ShareRank(id: $0.key, name: name($0), share: Double($0.totals.tokens) / Double(total), tokens: $0.totals.tokens)
        }
        let rest = rows.dropFirst(3)
        result.otherCount = rest.count
        result.otherShare = Double(rest.reduce(0) { $0 + $1.totals.tokens }) / Double(total)
        return result
    }

    static func trend(_ series: [LedgerSeriesPoint], bucket: LedgerBucket, interval: DateInterval?,
                      now: Date, calendar: Calendar) -> [Double] {
        let known = series.filter { $0.totals.known > 0 }
        guard !known.isEmpty else { return [] }
        let component: Calendar.Component = switch bucket {
        case .hour: .hour
        case .day: .day
        case .month: .month
        }
        let lower = interval?.start ?? known.map(\.date).min()!
        let upper = interval?.end ?? now
        guard var cursor = calendar.dateInterval(of: component, for: lower)?.start else { return [] }
        let values = Dictionary(known.map { ($0.date, Double($0.totals.tokens)) }, uniquingKeysWith: +)
        var bars = [Double]()
        while cursor < upper {
            bars.append(values[cursor] ?? 0)
            guard let next = calendar.date(byAdding: component, value: 1, to: cursor) else { break }
            cursor = next
        }
        bars = Array(bars.suffix(60))
        let peak = bars.max() ?? 0
        return peak > 0 ? bars.map { $0 / peak } : []
    }

    private static func activeSpan(interval: DateInterval?, earliest: Date?, now: Date, calendar: Calendar) -> DateInterval? {
        let today = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today),
              let oldest = calendar.date(byAdding: .day, value: -365, to: tomorrow) else { return nil }
        let start = calendar.startOfDay(for: interval?.start ?? earliest ?? today)
        let end = min(interval?.end ?? tomorrow, tomorrow)
        guard start >= oldest, start < end, interval.map({ $0.duration >= 86400 }) ?? true else { return nil }
        return DateInterval(start: start, end: end)
    }

    static func insight(_ data: ShareCardData, totals: LedgerTotals) -> String {
        guard data.tokens != nil else { return String(localized: "这段时间还没有可计量的用量") }
        let top = data.models.items.first
        if let top, top.share >= 0.6 {
            return String(localized: "\(SharePercent.text(top.share)) 的 token 来自 \(top.name)")
        }
        let prompt = totals.input + totals.cacheRead + totals.cacheWrite
        if prompt > 0, Double(totals.cacheRead) / Double(prompt) >= 0.7 {
            return String(localized: "缓存命中率 \(data.cacheHitRate)，大部分输入来自缓存")
        }
        if let active = data.activeDays, let span = data.spanDays, span >= 7, Double(active) / Double(span) >= 0.8 {
            return String(localized: "\(span.formatted(.number.locale(AppLanguage.locale))) 天里有 \(active.formatted(.number.locale(AppLanguage.locale))) 天在用 AI 编程")
        }
        if data.tools.items.count >= 2, let tool = data.tools.items.first {
            let count = data.tools.items.count + data.tools.otherCount
            return String(localized: "\(count.formatted(.number.locale(AppLanguage.locale))) 个工具并用，\(tool.name) 用量最多")
        }
        if let top, top.share >= 0.3 {
            return String(localized: "\(top.name) 领先，占 \(SharePercent.text(top.share))")
        }
        return String(localized: "\(data.sessions) 个会话，\(data.requests) 次请求")
    }
}
