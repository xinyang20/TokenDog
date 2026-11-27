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
        public let hourlyRate: Double
        public let exhaustion: Date?
        public let remainingAtReset: Double

        init(rate: Double, point: ForecastPoint, reset: Date) {
            hourlyRate = rate * 3600
            exhaustion = rate > 0 ? point.date.addingTimeInterval((100 - point.used) / rate) : nil
            remainingAtReset = max(0, 100 - point.used - rate * reset.timeIntervalSince(point.date))
        }
    }
    public enum Recent: Equatable, Sendable { case insufficient, decreased, estimate(Projection) }
    public struct Pace: Equatable, Sendable {
        public let start: Date
        public let reset: Date
        public let observation: ForecastPoint
        public let expected: Double
        public var deviation: Double { observation.used - expected }
        public let average: Projection
        public let recent: Recent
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
        if zip(hour, hour.dropFirst()).contains(where: { $0.used > $1.used }) {
            recent = .decreased
        } else if let first = hour.first, t.timeIntervalSince(first.date) >= 1200 {
            recent = .estimate(.init(rate: (used - first.used) / t.timeIntervalSince(first.date), point: point, reset: reset))
        } else { recent = .insufficient }
        return .pace(.init(start: start, reset: reset, observation: point, expected: expected, average: average,
                           recent: recent, dailyAllowance: duration >= 172800 ? (100 - used) * 86400 / reset.timeIntervalSince(t) : nil))
    }
}
