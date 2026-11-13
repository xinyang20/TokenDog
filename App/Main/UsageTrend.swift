import SwiftUI
import TokenDogCore

struct TrendRange: Equatable {
    var bucket: Bucket = .day
    var focus: DateInterval?

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        return calendar
    }

    func periods(now: Date, calendar: Calendar) -> [DateInterval] {
        guard var period = bucket.ledger.period(containing: focus?.start ?? now, calendar: calendar) else { return [] }
        var result = [period]
        if let focus {
            while period.end < focus.end {
                guard let next = bucket.ledger.period(containing: period.end, calendar: calendar), next.end > period.end else { break }
                result.append(next)
                period = next
            }
        } else {
            let limit = bucket == .month ? 12 : bucket == .day ? 30 : 24
            while result.count < limit {
                guard let prior = bucket.ledger.period(containing: period.start.addingTimeInterval(-1), calendar: calendar),
                      prior.start < period.start else { break }
                result.append(prior)
                period = prior
            }
            result.reverse()
        }
        return result
    }

    func visiblePeriods(_ periods: [DateInterval], earliest: Date?) -> [DateInterval] {
        guard bucket == .month, focus == nil else { return periods }
        let first = earliest.flatMap { date in periods.firstIndex { date < $0.end } }
        return Array(periods.dropFirst(min(first ?? periods.count, max(0, periods.count - 4))))
    }
}

struct UsageTrendCard: View {
    let service: TokenDogService?
    let filter: UsageFilter
    let revision: Int
    let dollars: Bool
    @Binding var range: TrendRange
    let openHour: (DateInterval) -> Void
    @State private var grouping = LedgerDimension.source
    @State private var loaded: Request?
    @State private var points: [LedgerSeriesPoint] = []
    @State private var failed = false
    @State private var retry = 0

    private struct Request: Equatable {
        let service: ObjectIdentifier?
        let revision: Int
        let filter: LedgerFilter
        let bucket: Bucket
        let grouping: LedgerDimension
        let retry: Int
    }

    var body: some View {
        // This period is owned by the chart. Only non-date filters are shared with the dashboard.
        let periods = range.periods(now: .now, calendar: TrendRange.calendar)
        let bounds = periods.first.flatMap { first in periods.last.map { DateInterval(start: first.start, end: $0.end) } }
        let query = filter.ledger(interval: bounds)
        let request = Request(service: service.map(ObjectIdentifier.init), revision: revision,
                              filter: query, bucket: range.bucket, grouping: grouping, retry: retry)
        let current = loaded == request
        let visible = range.visiblePeriods(periods, earliest: current ? points.first?.date : nil)
        return Card {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    SectionHeading(title: String(localized: "用量趋势"), detail: detail(visible))
                    Spacer()
                    if range.focus != nil {
                        Button("回到最近") { range.focus = nil }.buttonStyle(.link)
                    }
                    SegmentStrip(options: [LedgerDimension.source, .model], value: $grouping) { $0 == .source ? String(localized: "工具") : String(localized: "模型") }
                    SegmentStrip(options: Bucket.allCases, value: Binding(get: { range.bucket }, set: { range = TrendRange(bucket: $0) })) { $0.title }
                }
                if current && failed {
                    QueryNotice(phase: .failed, noun: String(localized: "用量趋势")) { retry += 1 }
                } else if current {
                    StackedTrend(points: points, periods: visible, bucket: range.bucket, by: grouping, dollars: dollars) { bin in
                        switch range.bucket {
                        case .month: range = TrendRange(bucket: .day, focus: bin)
                        case .day: range = TrendRange(bucket: .hour, focus: bin)
                        case .hour: openHour(bin)
                        }
                    }
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 170)
                }
            }
        }
        .task(id: request) {
            guard let service, bounds != nil else { return }
            do {
                let series = try await service.series(request.filter, bucket: request.bucket.ledger, by: request.grouping)
                try Task.checkCancellation()
                points = series
                failed = false
                loaded = request
            } catch {
                if !Task.isCancelled { failed = true; loaded = request }
            }
        }
    }

    private func detail(_ periods: [DateInterval]) -> String {
        if let focus = range.focus {
            return range.bucket == .hour
                ? String(localized: "\(focus.start.formatted(.dateTime.locale(AppLanguage.locale).year().month().day())) · 逐小时")
                : focus.start.formatted(.dateTime.locale(AppLanguage.locale).year().month()) + String(localized: " · 逐日")
        }
        switch range.bucket {
        case .hour: return String(localized: "最近 24 小时")
        case .day: return String(localized: "最近 30 个自然日")
        case .month: return String(localized: "最近 \(periods.count) 个自然月")
        }
    }
}
