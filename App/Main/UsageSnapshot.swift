import Foundation
import TokenDogCore

enum DatePreset: String, CaseIterable {
    case today, week, month, thisWeek, thisMonth, year, all, custom
    var title: String {
        switch self {
        case .today: String(localized: "今日")
        case .week: String(localized: "近 7 天")
        case .month: String(localized: "近 30 天")
        case .thisWeek: String(localized: "本周")
        case .thisMonth: String(localized: "本月")
        case .year: String(localized: "今年")
        case .all: String(localized: "全部")
        case .custom: String(localized: "自定义")
        }
    }

    var toolbarSlot: Self {
        switch self {
        case .thisWeek: .week
        case .thisMonth: .month
        default: self
        }
    }

    func selecting(from current: Self) -> Self {
        if self == .week && current == .week { return .thisWeek }
        if self == .month && current == .month { return .thisMonth }
        return self
    }
}

enum Bucket: String, CaseIterable {
    case hour, day, month
    var title: String {
        switch self {
        case .hour: String(localized: "小时")
        case .day: String(localized: "日")
        case .month: String(localized: "月")
        }
    }
    var component: Calendar.Component {
        switch self {
        case .hour: .hour
        case .day: .day
        case .month: .month
        }
    }
}

struct UsageFilter: Equatable {
    var preset = DatePreset.month
    var source: SourceKind?
    var model: String? { didSet { includesModelVariants = false } }
    var includesModelVariants = false
    var billingChannel: String?
    var project: String?
    var grokBotOnly = false
    var start = Date()
    var end = Date()
    var focusedDate: DateInterval?

    func summaryBucket(now: Date) -> LedgerBucket {
        guard let range = interval(now: now, calendar: .current) else { return .month }
        if range.duration <= 25 * 3600 { return .hour }
        return range.duration > 90 * 86400 ? .month : .day
    }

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
        case .year: return DateInterval(start: calendar.dateInterval(of: .year, for: now)?.start ?? today, end: tomorrow)
        case .thisWeek:
            var weekCalendar = calendar
            weekCalendar.firstWeekday = 2
            return DateInterval(start: weekCalendar.dateInterval(of: .weekOfYear, for: today)?.start ?? today, end: tomorrow)
        case .thisMonth:
            return DateInterval(start: calendar.dateInterval(of: .month, for: today)?.start ?? today, end: tomorrow)
        case .week, .month:
            let days = preset == .week ? 7 : 30
            let lower = calendar.date(byAdding: .day, value: -days + 1, to: today) ?? today
            return DateInterval(start: lower, end: tomorrow)
        }
    }
}
