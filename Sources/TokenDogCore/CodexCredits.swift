import Foundation

public enum CodexCredits: Sendable, Equatable {
    case remaining(Decimal), unlimited

    public var balance: Decimal? {
        if case .remaining(let value) = self { return value }
        return nil
    }

    static func parse(_ raw: String) -> Decimal? {
        guard raw.utf8.count <= 39, raw.wholeMatch(of: /[0-9]+(?:\.[0-9]+)?/) != nil,
              let value = Decimal(string: raw, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN else { return nil }
        return value
    }

    init?(_ fields: LogFields) {
        if fields["unlimited"] as? Bool == true { self = .unlimited; return }
        guard let raw = fields.string("balance"), let value = Self.parse(raw) else { return nil }
        self = .remaining(value)
    }
}

public struct CodexCreditHistory: Sendable, Equatable {
    public struct Point: Sendable, Equatable {
        public let at: Date
        public let balance: Decimal
        public let change: Decimal?
    }
    public internal(set) var points: [Point] = []
    public internal(set) var exclusions: [DateInterval] = []
    public init() {}

    mutating func exclude(from start: Date, to end: Date) {
        guard end > start else { return }
        if let last = exclusions.last, last.end == start {
            exclusions[exclusions.count - 1] = DateInterval(start: last.start, end: end)
        } else {
            exclusions.append(DateInterval(start: start, end: end))
        }
    }

    public func spent(since start: Date, through end: Date) -> Decimal? {
        var total: Decimal?
        for point in points.reversed() {
            if point.at < start { break }
            guard point.at <= end, let change = point.change else { continue }
            total = (total ?? 0) + max(0, -change)
        }
        return total
    }

    // Use only complete pairs within the trailing week. Top-ups never cancel spend.
    public var exhaustion: Date? {
        guard let last = points.last else { return nil }
        if last.balance == 0 { return last.at }
        var start = last.at
        var used: Decimal = 0
        for index in points.indices.dropFirst().reversed() {
            let earlier = points[index - 1], later = points[index]
            guard let change = later.change, last.at.timeIntervalSince(earlier.at) <= 7 * 86400 else { break }
            start = earlier.at
            used += max(0, -change)
        }
        let span = last.at.timeIntervalSince(start)
        guard span >= 3600, used > 0 else { return nil }
        let seconds = NSDecimalNumber(decimal: last.balance / used).doubleValue * span
        guard seconds.isFinite, seconds < Date.distantFuture.timeIntervalSince(last.at) else { return nil }
        return last.at.addingTimeInterval(seconds)
    }
}
