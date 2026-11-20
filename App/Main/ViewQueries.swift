import SwiftUI
import TokenDogCore

enum QueryPhase: String { case loading, ready, empty, failed }
struct SessionSelection: Hashable {
    let source: SourceKind
    let id: String
}
struct CompactPoint: Identifiable {
    let date: Date
    let tokens: Double
    var id: Date { date }
}

extension LedgerTotals {
    @MainActor var tokenText: String { ShortFormat.tokens(known == 0 ? nil : tokens) }
    var displayMoney: DisplayMoney { MoneyDisplay.shared.value(money) }
    var totalMoney: DisplayMoney { MoneyDisplay.shared.value(money, total: true) }
    var totalCostText: String { totalCostText(compact: false) }
    func totalCostText(compact: Bool) -> String {
        guard !money.isEmpty else { return costText }
        return (pricedEvents > 0 && pricedEvents < events ? "≥ " : "") + totalMoney.marked(compact: compact)
    }
    var costText: String { costText(compact: false) }
    func costText(compact: Bool) -> String {
        let parts = [usdEvents > 0 ? ShortFormat.money(usd) : nil, cnyEvents > 0 ? ShortFormat.money(cny, currency: "CNY") : nil].compactMap { $0 }
        let text = money.isEmpty ? (parts.isEmpty ? "—" : parts.joined(separator: " / ")) : displayMoney.marked(compact: compact)
        return (pricedEvents > 0 && pricedEvents < events ? "≥ " : "") + text
    }
    var priceComposition: String {
        var parts = Dictionary(grouping: money, by: \.tier).sorted { $0.key < $1.key }.map { tier, buckets in
            CoreLanguage.display(tier) + " " + MoneyDisplay.shared.value(buckets, total: Set(money.map(\.channel)).count > 1).formatted
        }
        if tokens > pricedTokens { parts.append(String(localized: "未估值 \((tokens - pricedTokens).formatted(.number.locale(AppLanguage.locale))) token")) }
        return parts.joined(separator: " · ")
    }
    var comparableAmount: Double? {
        if money.isEmpty { return usdEvents > 0 ? usd : nil }
        let value = totalMoney
        return MoneyDisplay.shared.usesYuan ? value.cny : value.usd
    }
    var coverage: String {
        guard tokens > 0 else { return "—" }
        return (Double(pricedTokens) / Double(tokens)).formatted(
            .percent.precision(.fractionLength(0...1)))
    }
    var cacheHitRate: String {
        let prompt = input + cacheRead + cacheWrite
        guard prompt > 0 else { return "—" }
        return (Double(cacheRead) / Double(prompt)).formatted(.percent.locale(AppLanguage.locale).precision(.fractionLength(1)))
    }
}

struct CompactSnapshot {
    var today = LedgerTotals(), week = LedgerTotals(), month = LedgerTotals(), all = LedgerTotals()
    var latestTimed: (Date, Double, SourceKind)?
    var trend: [CompactPoint] = []
    var updated: Date?
}

extension UsageFilter {
    func ledger(now: Date = .now) -> LedgerFilter {
        ledger(interval: interval(now: now, calendar: .current))
    }
    func ledger(interval: DateInterval?) -> LedgerFilter {
        LedgerFilter(
            interval: interval, source: source, project: project,
            model: includesModelVariants ? nil : model, modelFamily: includesModelVariants ? model : nil,
            provider: billingChannel, grokBotOnly: grokBotOnly, includesToolSources: true)
    }
}
extension Bucket {
    var ledger: LedgerBucket {
        switch self {
        case .hour: .hour
        case .day: .day
        case .month: .month
        }
    }
}

@MainActor final class ViewQueries: ObservableObject {
    struct ReportKey: Equatable {
        let filter: LedgerFilter
        let generation: Int
    }
    private let demonstrationPhase: QueryPhase?
    init(demonstrationPhase: QueryPhase? = nil) { self.demonstrationPhase = demonstrationPhase }
    @Published private(set) var phase: QueryPhase = .loading
    @Published private(set) var dashboard: LedgerDashboard?
    private(set) var completedReport: ReportKey?
    @Published private(set) var daily: [Date: LedgerTotals] = [:]
    @Published private(set) var compact = CompactSnapshot()
    @Published private(set) var choices: [LedgerDimension: [LedgerChoice]] = [:]
    private(set) var choicesInterval: DateInterval?
    private var generation = 0
    private var compactGeneration = 0

    func failedToOpen() {
        generation += 1
        phase = .failed
    }

    func reload(service: TokenDogService, filter: UsageFilter) async {
        generation += 1
        let version = generation
        if dashboard == nil { phase = .loading }
        if let forced = demonstrationPhase ?? (DemoMode.isEnabled ? QueryPhase(rawValue: DemoMode.state.rawValue) : nil), forced != .ready
        {
            phase = forced
            return
        }
        do {
            let q = filter.ledger()
            let end = Calendar.current.date(
                byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: .now))!
            var yearQuery = q
            yearQuery.interval = DateInterval(
                start: Calendar.current.date(byAdding: .day, value: -365, to: end)!, end: end)
            let result = try await service.dashboard(q, bucket: filter.summaryBucket(now: .now))
            try Task.checkCancellation()
            let days = try await service.series(yearQuery, bucket: .day)
            guard version == generation, !Task.isCancelled else { return }
            completedReport = ReportKey(filter: q, generation: version)
            dashboard = result
            daily = Dictionary(days.map { ($0.date, $0.totals) }, uniquingKeysWith: { first, _ in first })
            phase = result.totals.events == 0 ? .empty : .ready
        } catch is CancellationError {} catch {
            if version == generation { phase = .failed }
        }
    }

    func loadChoices(service: TokenDogService, interval: DateInterval?) async {
        do {
            let values = try await service.filterChoices(in: interval)
            try Task.checkCancellation()
            choicesInterval = interval
            choices = values
        } catch {
            if !Task.isCancelled { choices = [:] }
        }
    }

    func reloadCompact(service: TokenDogService) async {
        compactGeneration += 1
        let version = compactGeneration
        let now = Date()
        do {
            var snap = CompactSnapshot()
            var filter = UsageFilter()
            filter.preset = .today
            snap.today = try await service.totals(filter.ledger(now: now))
            filter.preset = .week
            snap.week = try await service.totals(filter.ledger(now: now))
            filter.preset = .month
            snap.month = try await service.totals(filter.ledger(now: now))
            snap.all = try await service.totals(.init())
            snap.latestTimed = try await service.latestTimed()
            let window = DateInterval(start: now.addingTimeInterval(-86400), end: now)
            snap.trend = try await service.series(.init(interval: window), bucket: .hour).compactMap {
                guard $0.totals.known > 0 else { return nil }
                return CompactPoint(date: $0.date, tokens: Double($0.totals.tokens))
            }
            snap.updated = now
            if version == compactGeneration, !Task.isCancelled { compact = snap }
        } catch { /* Keep the original timestamp on the last successful compact snapshot. */  }
    }
}

func speedLabel(_ value: Double?, _ unit: String) -> String {
    value.map { $0.formatted(.number.locale(AppLanguage.locale).precision(.fractionLength(0))) + " " + unit } ?? "—"
}
