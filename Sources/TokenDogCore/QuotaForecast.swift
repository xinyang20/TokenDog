import Foundation

public struct ForecastPoint: Equatable, Sendable {
    public var date: Date
    public var used: Double
    public init(_ date: Date, _ used: Double) { self.date = date; self.used = used }
}

public extension SubscriptionWindowSample {
    var forecastPercent: Double? {
        if let percentUsed { return percentUsed }
        guard let cap = resolvedCap?.value, cap > 0 else { return nil }
        let amount = used ?? remaining.map { cap - $0 }
        guard let amount, (0...cap).contains(amount) else { return nil }
        return amount / cap * 100
    }
}

public struct ForecastHistory: Equatable, Sendable {
    public var curve: [ForecastPoint]
    public var recent: [ForecastPoint]
    public init(curve: [ForecastPoint] = [], recent: [ForecastPoint] = []) {
        self.curve = curve; self.recent = recent
    }

    public init(points: [ForecastPoint], observed: Date) {
        let sorted = points.sorted { $0.date < $1.date }
        curve = sorted.count <= 300 ? sorted : (0..<300).map { sorted[$0 * (sorted.count - 1) / 299] }
        recent = sorted.filter { $0.date >= observed.addingTimeInterval(-3600) && $0.date <= observed }
    }
}

public enum QuotaForecast: Equatable, Sendable {
    public enum Unavailable: Equatable, Sendable {
        case nonPeriodic, missingBounds, unknownCap, starting, stale, expired, unused, exhausted
    }
    public struct Projection: Equatable, Sendable {
        /// Recent pace fades toward the window average with this half-life.
        public static let halfLife: TimeInterval = 7200
        private static let decay = halfLife / log(2)
        private let point: ForecastPoint
        private let rate: Double
        private let longRate: Double
        public let exhaustion: Date?
        public let remainingAtReset: Double
        public var hourlyRate: Double { rate * 3600 }

        init(rate: Double, longRate: Double? = nil, point: ForecastPoint, reset: Date) {
            self.point = point; self.rate = rate; self.longRate = longRate ?? rate
            let left = 100 - point.used, span = reset.timeIntervalSince(point.date)
            let total = Self.growth(rate, self.longRate, span)
            remainingAtReset = max(0, left - total)
            if rate == self.longRate {
                exhaustion = rate > 0 ? point.date.addingTimeInterval(left / rate) : nil
            } else if total >= left {
                var range = (0.0, span)
                for _ in 0..<60 {
                    let mid = (range.0 + range.1) / 2
                    range = Self.growth(rate, self.longRate, mid) >= left ? (range.0, mid) : (mid, range.1)
                }
                exhaustion = point.date.addingTimeInterval(range.1)
            } else { exhaustion = nil }
        }

        private static func growth(_ rate: Double, _ longRate: Double, _ seconds: Double) -> Double {
            longRate * seconds + (rate - longRate) * decay * (1 - exp(-seconds / decay))
        }

        public func used(at date: Date) -> Double {
            min(100, point.used + Self.growth(rate, longRate, max(0, date.timeIntervalSince(point.date))))
        }
    }
    public enum Recent: Equatable, Sendable { case insufficient, decreased, estimate(hourlyRate: Double) }
    public struct Pace: Equatable, Sendable {
        public let start: Date
        public let reset: Date
        public let observation: ForecastPoint
        public let expected: Double
        public var deviation: Double { observation.used - expected }
        public let average: Projection
        public let recent: Recent
        /// Recent pace blended into the window average, or the average alone without a usable recent pace.
        public let forecast: Projection
        public var blended: Bool { if case .estimate = recent { true } else { false } }
        public let dailyAllowance: Double?
    }
    case unavailable(Unavailable), pace(Pace)

    public static func calculate(sample: SubscriptionWindowSample?, record: SubscriptionWindowRecord? = nil,
                                 now: Date, refreshMinutes: Int, retained: Bool = false,
                                 history: ForecastHistory = .init()) -> Self {
        guard let sample, sample.pool != .prepaid else { return .unavailable(.nonPeriodic) }
        guard let reset = sample.resetsAt else { return .unavailable(.missingBounds) }
        guard reset > now else { return .unavailable(.expired) }
        let t = sample.observedAt
        guard !retained, now.timeIntervalSince(t) <= Double(max(15, 2 * refreshMinutes)) * 60 else { return .unavailable(.stale) }
        let cap = record?.resolvedCap
        let used = sample.forecastPercent ?? cap.flatMap { cap -> Double? in
            guard cap.unit == sample.unit, cap.value > 0, let value = sample.used ?? sample.remaining.map({ cap.value - $0 }),
                  (0...cap.value).contains(value) else { return nil }
            return 100 * value / cap.value
        }
        guard let used else { return .unavailable(.unknownCap) }
        if used == 0 { return .unavailable(.unused) }
        if used == 100 { return .unavailable(.exhausted) }
        guard let start = (record?.boundarySource == .firstObservation ? nil : record?.start) ?? sample.bounds.start,
              t >= start, t < reset, t <= now else { return .unavailable(.missingBounds) }
        let elapsed = t.timeIntervalSince(start)
        let duration = reset.timeIntervalSince(start)
        let expected = elapsed / duration * 100
        guard elapsed > 0, max(expected, used) >= 3 else { return .unavailable(.starting) }
        let point = ForecastPoint(t, used)
        let average = Projection(rate: used / elapsed, point: point, reset: reset)
        let hour = history.recent.filter { $0.date >= max(start, t.addingTimeInterval(-3600)) && $0.date < t } + [point]
        let recent: Recent
        var forecast = average
        if zip(hour, hour.dropFirst()).contains(where: { $0.used > $1.used }) {
            recent = .decreased
        } else if let first = hour.first, t.timeIntervalSince(first.date) >= 1200 {
            let rate = (used - first.used) / t.timeIntervalSince(first.date)
            recent = .estimate(hourlyRate: rate * 3600)
            forecast = Projection(rate: rate, longRate: used / elapsed, point: point, reset: reset)
        } else { recent = .insufficient }
        return .pace(.init(start: start, reset: reset, observation: point, expected: expected, average: average,
                           recent: recent, forecast: forecast, dailyAllowance: duration >= 172800 ? (100 - used) * 86400 / reset.timeIntervalSince(t) : nil))
    }
}
