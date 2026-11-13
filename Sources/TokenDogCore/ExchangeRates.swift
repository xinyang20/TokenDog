import Foundation

public enum MoneyMode: String, CaseIterable, Sendable {
    case automatic, usd, cny
    public var title: String {
        switch self {
        case .automatic: String(localized: "默认", bundle: .module)
        case .usd: String(localized: "强制美元", bundle: .module)
        case .cny: String(localized: "强制人民币", bundle: .module)
        }
    }
}

public struct MonthlyRate: Codable, Equatable, Sendable {
    public let month: String
    public let rate: Double
    public let days: Int
    public let first: String
    public let last: String
    public let source: URL
    public let fetched: Date
    public let backfilled: Bool
    public init(month: String, rate: Double, days: Int, first: String, last: String, source: URL, fetched: Date, backfilled: Bool) {
        self.month = month
        self.rate = rate
        self.days = days
        self.first = first
        self.last = last
        self.source = source
        self.fetched = fetched
        self.backfilled = backfilled
    }

}

public struct MoneyBucket: Codable, Equatable, Sendable {
    public let month: String
    public let channel: String
    public let preferred: String?
    public let tier: String
    public var usd: Double?
    public var cny: Double?
    public var pricedTokens: Int

    public init(month: String, source: SourceKind, channel: String, tier: String,
                usd: Double?, cny: Double?, pricedTokens: Int = 0) {
        self.month = month
        self.channel = channel
        self.preferred = UsageEvent.displayCurrency(source: source, channel: channel)
        self.tier = tier
        self.usd = usd
        self.cny = cny
        self.pricedTokens = pricedTokens
    }
}

public struct DisplayMoney: Sendable {
    public var usd: Double?
    public var cny: Double?
    public var notes: [String] = []
    public var converted = false
    public private(set) var fallbackMonths: Set<String> = []
    public private(set) var missingRate = false
    public private(set) var unknownChannel = false

    public init(_ buckets: [MoneyBucket], mode: MoneyMode, rates: [MonthlyRate], total: Bool = false) {
        let channels = Set(buckets.map(\.channel))
        let sorted = rates.sorted { $0.month > $1.month }
        var notes = Set<String>()
        for bucket in buckets {
            let target: String?
            switch mode {
            case .usd: target = "USD"
            case .cny: target = "CNY"
            case .automatic: target = total || channels.count > 1 ? "USD" : bucket.preferred
            }
            if bucket.preferred == nil {
                unknownChannel = true
                notes.insert(String(localized: "渠道未知", bundle: .module))
            }
            let rate = sorted.first { $0.month <= bucket.month }
            for (currency, native) in [("USD", bucket.usd), ("CNY", bucket.cny)] {
                guard let native else { continue }
                var value = native
                var display = currency
                if let target, target != currency {
                    if let rate {
                        value = target == "CNY" ? native * rate.rate : native / rate.rate
                        display = target
                        converted = true
                        let value = rate.rate.formatted(.number.precision(.fractionLength(4)))
                        let original = native.formatted(.number.precision(.significantDigits(1...10)))
                        if rate.month == bucket.month {
                            notes.insert(String(localized: "按 \(rate.month) 汇率 \(value) 换算 · 原币 \(currency) \(original)", bundle: .module))
                        } else {
                            fallbackMonths.insert(rate.month)
                            notes.insert(String(localized: "暂用 \(rate.month) 汇率 \(value) 换算 · 原币 \(currency) \(original)", bundle: .module))
                        }
                    } else {
                        missingRate = true
                        notes.insert(String(localized: "缺少月汇率，请开启汇率读取", bundle: .module))
                    }
                }
                if display == "USD" { usd = (usd ?? 0) + value } else { cny = (cny ?? 0) + value }
            }
        }
        self.notes = notes.sorted()
    }
}

public enum ExchangeRates {
    public static func month(_ date: Date, calendar: Calendar = .current) -> String {
        let p = calendar.dateComponents([.year,.month], from: date)
        return String(format: "%04d-%02d", p.year ?? 0, p.month ?? 0)
    }
    private static func day(_ date: Date, _ calendar: Calendar) -> String {
        month(date, calendar: calendar) + String(format: "-%02d", calendar.component(.day, from: date))
    }
    struct Quote: Codable { let date: String, base: String, quote: String, rate: Double }

    static func missingMonths(earliest: Date, now: Date, cached: [MonthlyRate], calendar: Calendar) -> [Date] {
        guard var date = calendar.dateInterval(of: .month, for: min(earliest,now))?.start else { return [] }
        let known = Set(cached.map(\.month))
        var months: [Date] = []
        while date <= now {
            if !known.contains(month(date, calendar: calendar)) { months.append(date) }
            guard let next = calendar.date(byAdding: .month, value: 1, to: date) else { break }
            date = next
        }
        return months
    }

    static func averages(_ quotes: [Quote], months: [Date], calendar: Calendar, url: URL, now: Date) throws -> [MonthlyRate] {
        try months.map { start in
            let lower = day(calendar.date(byAdding: .day, value: -30, to: start)!, calendar)
            let upper = day(start, calendar)
            let selected = quotes.filter { $0.date >= lower && $0.date < upper && $0.base == "USD" && $0.quote == "CNY" }
                .sorted { $0.date < $1.date }
            guard let first = selected.first, let last = selected.last, selected.allSatisfy({ $0.rate.isFinite && $0.rate > 0 }),
                  Set(selected.map(\.date)).count == selected.count else { throw URLError(.cannotParseResponse) }
            let key = month(start, calendar: calendar)
            return MonthlyRate(month: key, rate: selected.map(\.rate).reduce(0,+) / Double(selected.count), days: selected.count,
                               first: first.date, last: last.date, source: url, fetched: now, backfilled: key < month(now, calendar: calendar))
        }
    }

    static func networkConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 30
        return config
    }

    static let byteLimit = 2 * 1024 * 1024
    static func validate(_ response: URLResponse, url: URL) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == url else {
            throw URLError(.badServerResponse)
        }
        guard http.expectedContentLength <= byteLimit else { throw URLError(.dataLengthExceedsMaximum) }
    }

    static func fetch(_ months: [Date], now: Date, calendar: Calendar) async throws -> [MonthlyRate] {
        guard let start = months.first, let end = months.last else { return [] }
        let lower = day(calendar.date(byAdding: .day, value: -30, to: start)!, calendar)
        let upper = day(calendar.date(byAdding: .day, value: -1, to: end)!, calendar)
        let url = URL(string: "https://api.frankfurter.dev/v2/providers/ecb/rates?base=USD&quotes=CNY&from=" + lower + "&to=" + upper)!
        let config = networkConfiguration()
        let session = URLSession(configuration: config, delegate: PriceNetworkPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        try validate(response, url: url)
        var data = Data()
        for try await byte in bytes {
            guard data.count < byteLimit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return try averages(JSONDecoder().decode([Quote].self, from: data), months: months, calendar: calendar, url: url, now: now)
    }
}

extension TokenDogService {
    public func monthlyRates() throws -> [MonthlyRate] {
        try ledger.read {
            let rows = try ledger.readDB.statement("SELECT payload FROM monthly_fx ORDER BY month DESC")
            var result: [MonthlyRate] = []
            while try rows.next() {
                if let json = rows.text(0) { result.append(try JSONDecoder().decode(MonthlyRate.self, from: Data(json.utf8))) }
            }
            return result
        }
    }

    public func updateRates(earliest: Date, now: Date = .now) async throws -> [MonthlyRate] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let months = ExchangeRates.missingMonths(earliest: earliest, now: now, cached: try monthlyRates(), calendar: calendar)
        let result = try await ExchangeRates.fetch(months, now: now, calendar: calendar)
        try Task.checkCancellation()
        try ledger.saveRates(result)
        return try monthlyRates()
    }
}

extension UsageLedger {
    public func saveRates(_ rates: [MonthlyRate]) throws {
        try lock.withLock {
            try db.transaction {
                for rate in rates {
                    let json = try JSONEncoder().encode(rate)
                    try db.run("INSERT OR IGNORE INTO monthly_fx(month,payload) VALUES(?,?)",
                               [.text(rate.month), .text(String(decoding: json, as: UTF8.self))])
                }
            }
        }
    }
}
