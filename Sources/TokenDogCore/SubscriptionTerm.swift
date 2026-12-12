import Foundation

/// A day on the user's wall calendar. Subscription dates are calendar squares rather than
/// instants, so "12 days left" does not shift when the time zone changes.
public struct CalendarDay: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    public init?(year: Int, month: Int, day: Int) {
        guard (1...12).contains(month), (1...Self.days(year, month)).contains(day) else { return nil }
        self.year = year; self.month = month; self.day = day
    }

    public init(_ date: Date, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        year = parts.year ?? 1970; month = parts.month ?? 1; day = parts.day ?? 1
    }

    public init?(_ text: String) {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard text.count == 10, parts.count == 3 else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    public init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let value = Self(text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid calendar day"))
        }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }

    public var description: String { String(format: "%04d-%02d-%02d", year, month, day) }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    static func days(_ year: Int, _ month: Int) -> Int {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let first = utc.date(from: DateComponents(year: year, month: month, day: 1)) ?? .distantPast
        return utc.range(of: .day, in: .month, for: first)?.count ?? 28
    }

    /// The anchor day is always the original day of month, so a 31st reads 1/31 → 2/28 → 3/31.
    public func addingMonths(_ count: Int, anchorDay: Int) -> Self {
        let total = year * 12 + (month - 1) + count
        let year = Int((Double(total) / 12).rounded(.down)), month = total - year * 12 + 1
        return Self(year: year, month: month, day: min(anchorDay, Self.days(year, month)))!
    }

    public func addingDays(_ count: Int) -> Self {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let from = utc.date(from: DateComponents(year: year, month: month, day: day)) ?? .distantPast
        return Self(utc.date(byAdding: .day, value: count, to: from) ?? from, calendar: utc)
    }

    public func days(until other: Self) -> Int {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let from = utc.date(from: DateComponents(year: year, month: month, day: day)) ?? .distantPast
        let to = utc.date(from: DateComponents(year: other.year, month: other.month, day: other.day)) ?? .distantPast
        return Int((to.timeIntervalSince(from) / 86_400).rounded())
    }

    public func start(in calendar: Calendar = .current) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? .distantPast
    }
}

public enum BillingInterval: String, Codable, CaseIterable, Sendable {
    case month, quarter, year
    public var months: Int { switch self { case .month: 1; case .quarter: 3; case .year: 12 } }
    public var days: Int { switch self { case .month: 30; case .quarter: 90; case .year: 365 } }
}

/// How a period is measured. Calendar periods renew on the same day of month as the first charge
/// (Stripe, Apple and Google Play bill this way); fixed periods last 30, 90 or 365 days.
public enum BillingBasis: String, Codable, CaseIterable, Sendable {
    case calendar, fixedDays
}

public struct SubscriptionPrice: Codable, Equatable, Sendable {
    /// Only currencies with monthly exchange rates can be compared with API-equivalent amounts.
    public static let currencies = ["USD", "CNY"]
    public var effective: CalendarDay
    public var amount: Decimal
    public var currency: String

    public init(effective: CalendarDay, amount: Decimal, currency: String) {
        self.effective = effective; self.amount = amount; self.currency = currency
    }

    private enum CodingKeys: String, CodingKey { case effective, amount, currency }

    /// Amounts are stored as decimal text so a price such as 19.99 survives a round trip exactly.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        let text = try values.decode(String.self, forKey: .amount)
        guard let amount = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else {
            throw DecodingError.dataCorruptedError(forKey: .amount, in: values, debugDescription: "Invalid amount")
        }
        self.init(effective: try values.decode(CalendarDay.self, forKey: .effective), amount: amount,
                  currency: try values.decode(String.self, forKey: .currency))
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(effective, forKey: .effective)
        try values.encode(NSDecimalNumber(decimal: amount).description(withLocale: Locale(identifier: "en_US_POSIX")), forKey: .amount)
        try values.encode(currency, forKey: .currency)
    }
}

/// Which quota card and, once a card can hold several sign-ins, which account the record belongs to.
/// A nil account applies to every account shown on the card.
public struct SubscriptionBinding: Codable, Hashable, Sendable {
    public var card: String
    public var account: String?

    public init(card: String, account: String? = nil) {
        self.card = card; self.account = account
    }

    public func matches(card: String, account: String?) -> Bool {
        self.card == card && (self.account == nil || self.account == account)
    }
}

public struct BillingPeriod: Hashable, Sendable {
    public let index: Int
    public let start: CalendarDay
    public let end: CalendarDay

    public func interval(in calendar: Calendar = .current) -> DateInterval {
        let from = start.start(in: calendar), to = end.start(in: calendar)
        return DateInterval(start: from, end: max(from, to))
    }

    public func elapsedFraction(at now: Date, calendar: Calendar = .current) -> Double {
        let span = interval(in: calendar)
        guard span.duration > 0 else { return 1 }
        return min(1, max(0, now.timeIntervalSince(span.start) / span.duration))
    }
}

public enum SubscriptionRenewal: Equatable, Sendable {
    case renews(CalendarDay, days: Int)
    case expires(CalendarDay, days: Int)
    case expired(CalendarDay)

    public var reminder: ExpiryReminder {
        switch self {
        case .renews(_, let days), .expires(_, let days): ExpiryReminder(days: days)
        case .expired: .none
        }
    }
}

/// Reminders appear only inside the last seven days: four to seven days ahead is a warning,
/// three days or fewer is urgent.
public enum ExpiryReminder: Equatable, Sendable {
    case none, soon, urgent
    public static let soonInterval: TimeInterval = 7 * 86_400
    public static let urgentInterval: TimeInterval = 3 * 86_400

    public init(days: Int) {
        switch days {
        case 0...3: self = .urgent
        case 4...7: self = .soon
        default: self = .none
        }
    }

    public init(remaining: TimeInterval) {
        self = remaining > 0 ? Self(days: Int((remaining / 86_400).rounded(.up))) : .none
    }
}

public struct SubscriptionTerm: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var binding: SubscriptionBinding
    public var planName: String
    public var interval: BillingInterval
    public var intervalCount: Int
    public var basis: BillingBasis
    /// The first real charge, not a trial start. Every period boundary is derived from it.
    public var start: CalendarDay
    public var autoRenew: Bool
    /// The boundary where coverage stops when the plan does not renew. Without it, a plan that
    /// does not renew covers one period from the first charge.
    public var end: CalendarDay?
    public var prices: [SubscriptionPrice]
    public var updatedAt: Date

    public static let counts = 1...36

    public init(id: UUID = UUID(), binding: SubscriptionBinding, planName: String, interval: BillingInterval = .month,
                intervalCount: Int = 1, basis: BillingBasis = .calendar, start: CalendarDay, autoRenew: Bool = true,
                end: CalendarDay? = nil, prices: [SubscriptionPrice] = [], updatedAt: Date = .now) {
        self.id = id; self.binding = binding; self.planName = planName; self.interval = interval
        self.intervalCount = min(Self.counts.upperBound, max(1, intervalCount)); self.basis = basis
        self.start = start; self.autoRenew = autoRenew; self.end = autoRenew ? nil : end
        self.prices = Self.normalized(prices); self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, binding, planName, interval, intervalCount, basis, start, autoRenew, end, prices, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(UUID.self, forKey: .id), binding: try values.decode(SubscriptionBinding.self, forKey: .binding),
                  planName: try values.decode(String.self, forKey: .planName), interval: try values.decode(BillingInterval.self, forKey: .interval),
                  intervalCount: try values.decode(Int.self, forKey: .intervalCount),
                  basis: try values.decodeIfPresent(BillingBasis.self, forKey: .basis) ?? .calendar,
                  start: try values.decode(CalendarDay.self, forKey: .start), autoRenew: try values.decode(Bool.self, forKey: .autoRenew),
                  end: try values.decodeIfPresent(CalendarDay.self, forKey: .end), prices: try values.decode([SubscriptionPrice].self, forKey: .prices),
                  updatedAt: try values.decode(Date.self, forKey: .updatedAt))
    }

    static func normalized(_ prices: [SubscriptionPrice]) -> [SubscriptionPrice] {
        var byDay = [CalendarDay: SubscriptionPrice]()
        for price in prices where SubscriptionPrice.currencies.contains(price.currency) && price.amount >= 0 {
            byDay[price.effective] = price
        }
        return byDay.values.sorted { $0.effective < $1.effective }
    }

    public func boundary(_ index: Int) -> CalendarDay {
        switch basis {
        case .calendar: start.addingMonths(index * intervalCount * interval.months, anchorDay: start.day)
        case .fixedDays: start.addingDays(index * intervalCount * interval.days)
        }
    }

    public var stop: CalendarDay? { autoRenew ? nil : end ?? boundary(1) }

    private func index(containing day: CalendarDay) -> Int {
        let estimate = switch basis {
        case .calendar: ((day.year - start.year) * 12 + (day.month - start.month)) / (intervalCount * interval.months)
        case .fixedDays: start.days(until: day) / (intervalCount * interval.days)
        }
        var index = max(0, estimate)
        while boundary(index + 1) <= day { index += 1 }
        while index > 0 && boundary(index) > day { index -= 1 }
        return index
    }

    private func period(_ index: Int) -> BillingPeriod {
        let next = boundary(index + 1)
        return BillingPeriod(index: index, start: boundary(index), end: stop.map { min($0, next) } ?? next)
    }

    /// The paid period that covers the day, or nil before the first charge and after coverage stops.
    public func period(containing day: CalendarDay) -> BillingPeriod? {
        guard day >= start, stop.map({ day < $0 }) ?? true else { return nil }
        return period(index(containing: day))
    }

    /// Periods that have started by the day, newest first, ending with the first charge.
    public func periods(through day: CalendarDay) -> [BillingPeriod] {
        guard day >= start else { return [] }
        var last = index(containing: day)
        if let stop { last = min(last, index(containing: max(start, stop.previousDay))) }
        return (0...last).reversed().map(period)
    }

    public func renewal(on today: CalendarDay) -> SubscriptionRenewal {
        if let stop {
            return today < stop ? .expires(stop, days: today.days(until: stop)) : .expired(stop)
        }
        guard today > start else { return .renews(start, days: today.days(until: start)) }
        let current = index(containing: today)
        let next = boundary(current) == today ? today : boundary(current + 1)
        return .renews(next, days: today.days(until: next))
    }

    /// The price in force when the period began. Periods before the earliest recorded price have none.
    public func price(for period: BillingPeriod) -> SubscriptionPrice? {
        prices.last { $0.effective <= period.start }
    }

    public var currentPrice: SubscriptionPrice? { prices.last }
}

extension CalendarDay {
    var previousDay: Self {
        if day > 1 { return Self(year: year, month: month, day: day - 1)! }
        let prior = addingMonths(-1, anchorDay: 1)
        return Self(year: prior.year, month: prior.month, day: Self.days(prior.year, prior.month))!
    }
}

/// API-equivalent value of one billing period, in the currency the user pays in.
/// The value is an estimate at public API prices, never an amount owed, so it is only ever
/// compared with the subscription price as a ratio and never added to it.
public struct SubscriptionValue: Equatable, Sendable {
    public let value: Double
    public let price: Double
    public let currency: String
    public let missingRate: Bool
    public let notes: [String]
    public var ratio: Double? { price > 0 ? value / price : nil }

    public init(money: [MoneyBucket], price: SubscriptionPrice, rates: [MonthlyRate]) {
        let display = DisplayMoney(money, mode: price.currency == "CNY" ? .cny : .usd, rates: rates)
        currency = price.currency
        self.price = NSDecimalNumber(decimal: price.amount).doubleValue
        value = (price.currency == "CNY" ? display.cny : display.usd) ?? 0
        missingRate = display.missingRate
        notes = display.notes
    }
}

public struct SubscriptionTermDocument: Codable, Equatable, Sendable {
    public var version = 1
    public var terms: [SubscriptionTerm]
    public init(terms: [SubscriptionTerm]) { self.terms = terms }
}
