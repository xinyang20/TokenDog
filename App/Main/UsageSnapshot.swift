import Foundation
import TokenDogCore

struct Entry: Sendable, Identifiable {
    let event: UsageEvent
    let estimate: MoneyEstimate?
    var id: String { event.source.rawValue + "/" + event.id }
    let project: String

    init(_ event: UsageEvent, aliases: [String: String] = [:]) {
        self.event = event
        if let original = event.project, !original.isEmpty { project = aliases[original] ?? original }
        else { project = "未归属" }
        estimate = PriceBook.estimate(event)
    }
}

struct Totals: Sendable {
    var events = 0
    var known = 0
    var tokens: Decimal = 0
    var costs: [String: Decimal] = [:]
    var priced = 0
    var pricedTokens: Decimal = 0
    var speedSamples = 0
    var outputTimed = 0.0
    var outputMS = 0.0
    var totalTimed = 0.0
    var totalMS = 0.0

    mutating func add(_ entry: Entry) {
        events += 1
        let event = entry.event
        if let total = event.total {
            tokens += Decimal(total)
            known += 1
        }
        if let estimate = entry.estimate {
            costs[estimate.currency, default: 0] += estimate.amount
            priced += 1
            if let total = event.total { pricedTokens += Decimal(total) }
        }
        guard let duration = event.durationMS, duration > 0, duration.isFinite else { return }
        if let output = event.output {
            outputMS += duration
            outputTimed += Double(output)
            speedSamples += 1
        }
        if let total = event.total {
            totalMS += duration
            totalTimed += Double(total)
        }
    }

    var speed: Double? { outputMS > 0 ? outputTimed * 1_000 / outputMS : nil }
    var tpm: Double? { totalMS > 0 ? totalTimed * 60_000 / totalMS : nil }
    var tokenText: String { known > 0 ? tokens.formatted(.number) : "—" }
    var priceCoverageText: String {
        tokens > 0 ? (pricedTokens / tokens).formatted(.percent.precision(.fractionLength(0...1))) : "—"
    }
    var costText: String {
        guard !costs.isEmpty else { return "—" }
        return costs.keys.sorted().map { currency in
            let amount = costs[currency, default: 0]
            return amount.formatted(.currency(code: currency).precision(.fractionLength(2...5)))
        }.joined(separator: " / ")
    }
}

enum DatePreset: String, CaseIterable {
    case today = "今日", week = "近 7 天", month = "近 30 天", year = "近一年", all = "全部", custom = "自定义"
}

enum Bucket: String, CaseIterable {
    case hour = "小时", day = "日", month = "月"
    var component: Calendar.Component {
        switch self { case .hour: .hour; case .day: .day; case .month: .month }
    }
}

struct UsageFilter: Equatable {
    var preset = DatePreset.month
    var bucket = Bucket.day
    var source: SourceKind?
    var model: String?
    var billingChannel: String?
    var project: String?
    var grokBotOnly = false
    var start = Date()
    var end = Date()
    var focusedDate: DateInterval?

    func interval(now: Date, calendar: Calendar) -> DateInterval? {
        if let focusedDate { return focusedDate }
        let today = calendar.startOfDay(for: now)
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) else { return nil }
        switch preset {
        case .all: return nil
        case .custom:
            let lower = calendar.startOfDay(for: min(start, end))
            let upper = calendar.startOfDay(for: max(start, end))
            return DateInterval(start: lower, end: calendar.date(byAdding: .day, value: 1, to: upper) ?? upper)
        case .today: return DateInterval(start: today, end: tomorrow)
        case .week, .month, .year:
            let days = preset == .week ? 7 : preset == .month ? 30 : 365
            let lower = calendar.date(byAdding: .day, value: -days + 1, to: today) ?? today
            return DateInterval(start: lower, end: tomorrow)
        }
    }
}

struct Report: Sendable {
    var totals = Totals()
    var wall: [Date: Totals] = [:]
    var bins: [Date: Totals] = [:]
    var projects: [String: Totals] = [:]
    var matched: [Entry] = []

    init() {}

    init(_ entries: [Entry], filter: UsageFilter, now: Date = .now, calendar: Calendar = .current) {
        let interval = filter.interval(now: now, calendar: calendar)
        let today = calendar.startOfDay(for: now)
        let wallStart = calendar.date(byAdding: .day, value: -364, to: today) ?? today
        let botSessions = filter.grokBotOnly ? CursorActivity.grokBotSessions(in: entries.map(\.event)) : []
        for entry in entries {
            if Task.isCancelled { break }
            let event = entry.event
            if filter.grokBotOnly && (event.source != .cursor || !botSessions.contains(event.sessionID)) { continue }
            if let source = filter.source, event.source != source { continue }
            if let model = filter.model, event.model != model { continue }
            if let channel = filter.billingChannel, event.billingChannelLabel != channel { continue }
            if let project = filter.project, entry.project != project { continue }
            if let stamp = event.timestamp {
                let day = calendar.startOfDay(for: stamp)
                if day >= wallStart && day <= today {
                    wall[day, default: Totals()].add(entry)
                }
                if let interval, !(interval.start..<interval.end).contains(stamp) { continue }
                if let bin = calendar.dateInterval(of: filter.bucket.component, for: stamp)?.start {
                    bins[bin, default: Totals()].add(entry)
                }
            } else if interval != nil { continue }
            totals.add(entry)
            projects[entry.project, default: Totals()].add(entry)
            matched.append(entry)
        }
    }
}

struct Overview: Sendable {
    struct Coverage: Sendable {
        var records = 0
        var first: Date?
        var last: Date?

        mutating func add(_ date: Date?) {
            records += 1
            guard let date else { return }
            first = min(date, first ?? date)
            last = max(date, last ?? date)
        }
    }
    var entries: [Entry] = []
    var models: [String] = []
    var billingChannels: [String] = []
    var projects: [String] = []
    var botSessions: Set<String> = []
    var today = Totals()
    var week = Totals()
    var month = Totals()
    var all = Totals()
    var latestTimed: (Date, Double, SourceKind)?
    var bySource: [SourceKind: Coverage] = [:]
    var day: Date = Calendar.current.startOfDay(for: .now)

    init(events: [UsageEvent] = [], aliases: [String: String] = [:], now: Date = .now, calendar: Calendar = .current) {
        let names = ProjectGrouping.displayNames(for: Set(events.compactMap(\.project)), aliases: aliases)
        self.init(entries: events.map { Entry($0, aliases: names) }, now: now, calendar: calendar)
    }

    init(entries: [Entry], now: Date, calendar: Calendar = .current) {
        self.entries = entries
        botSessions = CursorActivity.grokBotSessions(in: entries.map(\.event))
        day = calendar.startOfDay(for: now)
        let weekStart = calendar.date(byAdding: .day, value: -6, to: day) ?? day
        let monthStart = calendar.date(byAdding: .day, value: -29, to: day) ?? day
        var names = Set<String>()
        var channels = Set<String>()
        var paths = Set<String>()
        for entry in entries {
            all.add(entry)
            bySource[entry.event.source, default: Coverage()].add(entry.event.timestamp)
            if let model = entry.event.model { names.insert(model) }
            channels.insert(entry.event.billingChannelLabel)
            paths.insert(entry.project)
            guard let stamp = entry.event.timestamp, stamp <= now else { continue }
            if stamp >= day { today.add(entry) }
            if stamp >= weekStart { week.add(entry) }
            if stamp >= monthStart { month.add(entry) }
            if latestTimed == nil || stamp > latestTimed!.0 {
                let speed: Double?
                if let native = entry.event.reportedSpeed { speed = native }
                else if let duration = entry.event.durationMS, duration > 0, let output = entry.event.output {
                    speed = Double(output) * 1_000 / duration
                } else { speed = nil }
                if let speed, speed.isFinite, speed >= 0 { latestTimed = (stamp, speed, entry.event.source) }
            }
        }
        models = names.sorted()
        billingChannels = channels.sorted()
        projects = paths.sorted()
    }
}
