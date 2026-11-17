import Foundation
import TokenDogCore

struct MenuUsageWindow: Hashable {
    let period: MenuPeriod
    let interval: DateInterval
    let calendar: Calendar

    init?(_ period: MenuPeriod, now: Date, calendar: Calendar) {
        guard let interval = period.interval(at: now, calendar: calendar) else { return nil }
        self.period = period
        self.interval = interval
        self.calendar = calendar
    }

    var bucket: Bucket { period == .today ? .hour : .day }

    var bins: [DateInterval] {
        TrendRange(bucket: bucket, focus: interval).periods(now: interval.start, calendar: calendar)
    }
}

struct MenuUsageSummary {
    struct Tool: Identifiable {
        let id: String
        let tokens: Int
        let share: Double?
        var source: SourceKind? { SourceKind(rawValue: id) }
    }

    struct Bin: Identifiable {
        let date: Date
        let tokens: Int?
        var id: Date { date }
    }

    let tokens: Int?
    let money: [MoneyBucket]
    let usd: Double?
    let events: Int
    let trend: [Bin]
    let tools: [Tool]

    var observedSegments: [ArraySlice<Bin>] {
        trend.split { $0.tokens == nil }
    }

    init(window: MenuUsageWindow, usage: LedgerPeriodUsage) {
        // A bounded session observation can fit the full period while spanning multiple chart bins.
        let known = usage.sources.filter { $0.totals.known > 0 }
        let totalTokens = known.reduce(0) { $0 + $1.totals.tokens }
        money = usage.sources.flatMap { $0.totals.money }
        let priced = usage.sources.filter { $0.totals.usdEvents > 0 }
        events = usage.sources.reduce(0) { $0 + $1.totals.events }
        tokens = known.isEmpty ? nil : totalTokens
        usd = priced.isEmpty ? nil : priced.reduce(0) { $0 + $1.totals.usd }
        tools = known.prefix(3).map {
            Tool(id: $0.key, tokens: $0.totals.tokens, share: totalTokens > 0 ? Double($0.totals.tokens) / Double(totalTokens) : nil)
        }
        let byDate = Dictionary(uniqueKeysWithValues: usage.series.filter { $0.totals.known > 0 }.map { ($0.date, $0.totals.tokens) })
        trend = window.bins.map { Bin(date: $0.start, tokens: byDate[$0.start]) }
    }
}

extension MenuUsageSummary {
    static func load(_ window: MenuUsageWindow, from service: TokenDogService) async throws -> Self {
        let usage = try await service.periodUsage(.init(interval: window.interval), bucket: window.bucket.ledger,
                                                  timeZone: window.calendar.timeZone)
        return Self(window: window, usage: usage)
    }
}
