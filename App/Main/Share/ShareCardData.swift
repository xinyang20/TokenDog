import Foundation
import TokenDogCore

struct ShareRank: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let share: Double
    let tokens: Int
    var cost: String?
    var detail: String?
}

struct ShareToolBreakdown: Equatable, Identifiable, Sendable {
    let tool: ShareRank
    var models: [ShareRank] = []
    var otherCount = 0
    var id: String { tool.id }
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
    var costModels = ShareRankGroup()
    var costTools = ShareRankGroup()
    var costProjects = ShareRankGroup()
    var toolBreakdown: [ShareToolBreakdown] = []
    var costToolBreakdown: [ShareToolBreakdown] = []
    var streakDays: Int?
    var dailyAverage: String?
    var peakDay: String?
    var unpricedRequests = 0
    var failedRequests: Int?
    var outcomesPartial = false
    var medianSpeed: String?
    var inputTokens = "—"
    var outputTokens = "—"
    var cacheReadTokens = "—"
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
                     earliest: Date?, projectName: String?, toolModels: [String: [LedgerGroup]] = [:],
                     outcomes: LedgerOutcomeCounts? = nil, now: Date = .now,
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
        let modelTitle: (LedgerGroup) -> String = { ShortFormat.model($0.key) }
        let toolTitle: (LedgerGroup) -> String = { SourceKind(rawValue: $0.key)?.label ?? $0.displayName }
        let projectTitle: (LedgerGroup) -> String = { ShortFormat.project($0.displayName) }
        data.models = rank(dashboard.models, total: totals, by: .tokens, name: modelTitle)
        data.tools = rank(dashboard.sources, total: totals, by: .tokens, name: toolTitle)
        data.projects = rank(dashboard.projects, total: totals, by: .tokens, name: projectTitle)
        data.costModels = rank(dashboard.models, total: totals, by: .cost, name: modelTitle)
        data.costTools = rank(dashboard.sources, total: totals, by: .cost, name: toolTitle)
        data.costProjects = rank(dashboard.projects, total: totals, by: .cost, name: projectTitle)
        let toolGroups = Dictionary(dashboard.sources.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        for basis in ShareRankBasis.allCases {
            let ranked = (basis == .tokens ? data.tools : data.costTools).items.map { tool -> ShareToolBreakdown in
                guard let models = toolModels[tool.id], let whole = toolGroups[tool.id]?.totals else { return ShareToolBreakdown(tool: tool) }
                let group = rank(models, total: whole, by: basis, name: modelTitle, limit: 3)
                return ShareToolBreakdown(tool: tool, models: group.items, otherCount: group.otherCount)
            }
            if basis == .tokens { data.toolBreakdown = ranked } else { data.costToolBreakdown = ranked }
        }
        if totals.known > 0 {
            data.inputTokens = ShortFormat.tokens(totals.input)
            data.outputTokens = ShortFormat.tokens(totals.output)
            data.cacheReadTokens = ShortFormat.tokens(totals.cacheRead)
        }
        data.unpricedRequests = max(0, totals.events - totals.pricedEvents)
        if let outcomes, outcomes.reported > 0 {
            data.failedRequests = outcomes.failed
            data.outcomesPartial = outcomes.reported < totals.events
        }
        data.medianSpeed = dashboard.medianSpeed.map(ShortFormat.speed)
        let bucket = filter.summaryBucket(now: now)
        data.trendBucket = bucket
        data.trend = trend(dashboard.series, bucket: bucket, interval: interval, now: now, calendar: calendar)
        data.sessions = dashboard.sessionCount.formatted(.number.locale(AppLanguage.locale))
        data.requests = totals.events.formatted(.number.locale(AppLanguage.locale))
        data.activeProjects = dashboard.projectCount.formatted(.number.locale(AppLanguage.locale))
        if let span = activeSpan(interval: interval, earliest: earliest, now: now, calendar: calendar) {
            let active = daily.filter { span.contains($0.key) && $0.key < span.end && $0.value.known > 0 }.count
            let days = calendar.dateComponents([.day], from: span.start, to: span.end).day ?? 0
            if days >= 2 {
                (data.activeDays, data.spanDays) = (active, days)
                var run = 0, longest = 0, peak: (Date, Int)?
                var day = span.start
                while day < span.end {
                    if let row = daily[day], row.known > 0 {
                        run += 1
                        longest = max(longest, run)
                        if row.tokens > peak?.1 ?? 0 { peak = (day, row.tokens) }
                    } else { run = 0 }
                    guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
                    day = next
                }
                if longest > 0 { data.streakDays = longest }
                if let peak {
                    data.peakDay = peak.0.formatted(.dateTime.locale(AppLanguage.locale).month(.twoDigits).day(.twoDigits))
                        + " · " + ShortFormat.tokens(peak.1)
                }
                if active > 0 {
                    let partial = totals.pricedEvents > 0 && totals.pricedEvents < totals.events ? "≥ " : ""
                    if let amount = totals.comparableAmount, amount > 0 {
                        data.dailyAverage = partial + ShortFormat.money(amount / Double(active), currency: MoneyDisplay.shared.usesYuan ? "CNY" : "USD")
                    } else if totals.known > 0 {
                        data.dailyAverage = ShortFormat.tokens(totals.tokens / active) + " token"
                    }
                }
            }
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

    static func rank(_ groups: [LedgerGroup], total: LedgerTotals, by basis: ShareRankBasis = .tokens,
                     name: (LedgerGroup) -> String, limit: Int = 3) -> ShareRankGroup {
        let measure: (LedgerTotals) -> Double = { basis == .tokens ? Double($0.tokens) : $0.comparableAmount ?? 0 }
        let whole = measure(total)
        let rows = groups.filter { measure($0.totals) > 0 }.sorted {
            measure($0.totals) != measure($1.totals) ? measure($0.totals) > measure($1.totals) : $0.key < $1.key
        }
        guard whole > 0 else { return ShareRankGroup() }
        var result = ShareRankGroup()
        result.items = rows.prefix(limit).map {
            ShareRank(id: $0.key, name: name($0), share: measure($0.totals) / whole, tokens: $0.totals.tokens,
                      cost: $0.totals.money.isEmpty && $0.totals.usdEvents == 0 && $0.totals.cnyEvents == 0 ? nil : $0.totals.totalCostText(compact: true))
        }
        let rest = rows.dropFirst(limit)
        result.otherCount = rest.count
        result.otherShare = rest.reduce(0) { $0 + measure($1.totals) } / whole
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
        if let streak = data.streakDays, streak >= 5 {
            return String(localized: "连续 \(streak.formatted(.number.locale(AppLanguage.locale))) 天使用 AI 编程")
        }
        if data.tools.items.count >= 2, let tool = data.tools.items.first {
            let count = data.tools.items.count + data.tools.otherCount
            return String(localized: "\(count.formatted(.number.locale(AppLanguage.locale))) 个工具并用，\(tool.name) 用量最多")
        }
        if let top, top.share >= 0.3 {
            return String(localized: "\(top.name) 领先，占 \(SharePercent.text(top.share))")
        }
        if let peak = data.peakDay { return String(localized: "用量峰值出现在 \(peak)") }
        return String(localized: "\(data.sessions) 个会话，\(data.requests) 次请求")
    }
}
