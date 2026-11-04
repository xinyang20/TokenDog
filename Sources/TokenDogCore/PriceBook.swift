import Foundation

public struct MoneyEstimate: Equatable, Sendable {
    public let amount: Decimal
    public let currency: String
    public let sourceURL: URL
    public let effectiveFrom: Date
    public let inputPerMillion: Decimal
    public let outputPerMillion: Decimal
    public let cacheReadPerMillion: Decimal?
    public let cacheWritePerMillion: Decimal?
}

struct PriceRow: Codable, Equatable, Sendable {
    let models: [String]
    let currency: String
    let source: URL
    let since: Date
    let input: Decimal
    let output: Decimal
    let read: Decimal?
    let write: Decimal?
    let rule: String?
}

public enum PriceBook {
    private static let prices: [PriceRow] = {
        guard let url = Bundle.module.url(forResource: "prices", withExtension: "json") else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([PriceRow].self, from: Data(contentsOf: url))) ?? []
    }()

    /// Equivalent cost at standard API rates. Never backfills dates older than the verified price.
    static let updates = PriceUpdates(official: prices, url: URL.applicationSupportDirectory
        .appending(path: "TokenDog/price-updates.json"))

    public static func estimate(_ event: UsageEvent) -> MoneyEstimate? {
        guard let model = event.model?.lowercased() else { return nil }
        if let official = updates.official[model] { return estimate(event, using: official) }
        return estimate(event, using: updates.candidates(model: model, provider: event.provider))
    }

    static func estimate(_ event: UsageEvent, using rows: [PriceRow]) -> MoneyEstimate? {
        guard let model = event.model?.lowercased(), let time = event.timestamp,
              let input = event.input, let output = event.output, let read = event.cacheRead,
              input >= 0, output >= 0, read >= 0,
              let row = rows.filter({ ($0.models.contains(model) || $0.models.contains("\(event.provider?.lowercased() ?? "")/\(model)")) && $0.since <= time })
                .max(by: { $0.since < $1.since }) else { return nil }
        let write = event.cacheWrite ?? 0
        guard write >= 0, write == 0 || row.write != nil, read == 0 || row.read != nil else { return nil }
        let prompt = Decimal(input) + Decimal(read) + Decimal(write)
        if let total = event.reportedTotal, prompt + Decimal(output) != Decimal(total) { return nil }
        var inputFactor = Decimal(1)
        var outputFactor = Decimal(1)
        switch row.rule {
        case "long272k" where prompt > 272_000:
            inputFactor = 2
            outputFactor = 1.5
        case "deepseek":
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(secondsFromGMT: 0)!
            let parts = utc.dateComponents([.year, .month, .weekday, .hour], from: time)
            // This snapshot covers Nov–Dec 2026, with no Chinese public holidays in that interval.
            guard parts.year == 2026, let month = parts.month, month >= 11 else { return nil }
            if let day = parts.weekday, (2...6).contains(day), let hour = parts.hour,
               (1..<4).contains(hour) || (6..<10).contains(hour) {
                inputFactor = 2
                outputFactor = 2
            }
        default: break
        }
        let promptCost = Decimal(input) * row.input + Decimal(read) * (row.read ?? 0) + Decimal(write) * (row.write ?? 0)
        let amount = (promptCost * inputFactor + Decimal(output) * row.output * outputFactor) / 1_000_000
        return MoneyEstimate(amount: amount, currency: row.currency, sourceURL: row.source, effectiveFrom: row.since,
                             inputPerMillion: row.input * inputFactor, outputPerMillion: row.output * outputFactor,
                             cacheReadPerMillion: row.read.map { $0 * inputFactor }, cacheWritePerMillion: row.write.map { $0 * inputFactor })
    }
}
