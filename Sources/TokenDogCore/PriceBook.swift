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
    public let isCarriedForward: Bool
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
    var isManual: Bool { source.absoluteString == "tokendog://prices/manual" }
}

public enum PriceBook {
    private static let prices: [PriceRow] = {
        guard let url = Bundle.module.url(forResource: "prices", withExtension: "json") else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([PriceRow].self, from: Data(contentsOf: url))) ?? []
    }()

    static let historyURL: URL = {
        let process = ProcessInfo.processInfo
        let temporary = FileManager.default.temporaryDirectory
        if process.arguments.contains("-TokenDogDemo") {
            return temporary.appending(path: "TokenDogDemo-\(process.processIdentifier)/prices.json")
        }
        let testHost = process.environment.keys.contains { $0.hasPrefix("XCTest") }
            || process.arguments.contains { $0 == "--testing-library" || $0.contains(".xctest") }
            || Bundle.main.bundleURL.pathExtension == "xctest"
            || Bundle.allBundles.contains { $0.bundleURL.pathExtension == "xctest" }
            || NSClassFromString("XCTestCase") != nil
        if testHost { return temporary.appending(path: "TokenDogTestPrices-\(UUID().uuidString)/prices.json") }
        return URL.applicationSupportDirectory.appending(path: "TokenDog/price-updates.json")
    }()
    static let updates = PriceUpdates(official: prices, url: historyURL)
    public static var catalogVersion: String { "2026.11.r3.1/" + updates.version }
    public static var catalogModels: [String] { updates.models }
    public static func rates(model: String, asOf time: Date = .now, provider: String? = nil, source recordedSource: SourceKind? = nil) -> MoneyEstimate? {
        let name = canonicalModel(model)
        let candidate = name.split(separator: "/", maxSplits: 1)
        let scoped = candidate.count == 2 && ["cursor", "devin", "opencode-go"].contains(String(candidate[0]))
        let route = provider?.lowercased() ?? (scoped ? String(candidate[0]) : nil)
        let source: SourceKind = switch route {
        case "cursor": .cursor
        case "devin": .devinCLI
        case "opencode-go": .openCode
        default: .codex
        }
        return estimate(UsageEvent(id: "", source: recordedSource ?? source, sessionID: "", model: name, provider: route,
                                   timestamp: time, input: 0, output: 0, cacheRead: 0, cacheWrite: 0))
    }

    public static func canonicalModel(_ value: String) -> String {
        var name = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["openai/", "deepseek/", "z-ai/", "zhipuai/", "xiaomi/"] where name.hasPrefix(prefix) {
            name.removeFirst(prefix.count); break
        }
        if name.last?.isNumber == true, let suffix = name.range(of: #"-\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) {
            name.removeSubrange(suffix)
        }
        return name
    }

    public static func estimate(_ event: UsageEvent) -> MoneyEstimate? {
        valuation(event).estimate
    }

    static func valuation(_ event: UsageEvent) -> (estimate: MoneyEstimate?, reason: String) {
        guard let raw = event.model, !raw.isEmpty else { return (nil, "缺模型") }
        let model = canonicalModel(raw)
        guard model != "codex-auto-review" else { return (nil, "自动审查未报告实际模型") }
        // Qualify a harness's rate card by the recorded route. Cursor's published
        // cache-write tariff applies only to its own usage observations.
        if let provider = event.provider?.lowercased() {
            switch (event.source, provider) {
            case (.cursor, "cursor"), (.devinCLI, "devin"), (.openCode, "opencode-go"), (.dsh, "opencode-go"):
                let key = model.hasPrefix(provider + "/") ? model : provider + "/" + model
                if let routed = updates.official[key] { return valuation(event, model: model, using: routed) }
            default: break
            }
        }
        if let official = updates.official[model] {
            // A qualified key in raw usage data must not opt a different tool into that tariff.
            guard !model.contains("/") else { return (nil, "价目与计费渠道不符") }
            return valuation(event, model: model, using: official)
        }
        return valuation(event, model: model, using: updates.candidates(model: model, provider: event.provider))
    }

    /// A provider-scoped feed may have a different rate from an unscoped feed.
    /// Manual prices apply from their own effective dates without shadowing
    /// valid public history before the user's first override.
    private static func rate(for model: String, provider: String?, at time: Date, rows: [PriceRow]) -> PriceRow? {
        if rows.count == 1, let only = rows.first, only.models.contains(model) { return only }
        let routed = provider.map { $0.lowercased() + "/" + model }
        func isRouted(_ row: PriceRow) -> Bool {
            guard let routed else { return false }
            return row.models.contains { PriceUpdates.key($0) == routed }
        }
        let applicable = rows.filter { row in
            row.models.contains(model) || isRouted(row) || row.models.contains { PriceUpdates.key($0) == model }
        }
        let active = applicable.filter { $0.since <= time }
        let eligible: [PriceRow]
        if !active.isEmpty { eligible = active }
        else if let earliest = applicable.map(\.since).min() { eligible = applicable.filter { $0.since == earliest } }
        else { return nil }
        func newest(_ list: [PriceRow]) -> PriceRow? { list.max { $0.since < $1.since } }
        return newest(eligible.filter(\.isManual)) ?? newest(eligible.filter(isRouted)) ?? newest(eligible)
    }

    static func estimate(_ event: UsageEvent, using rows: [PriceRow]) -> MoneyEstimate? {
        guard let model = event.model else { return nil }
        return valuation(event, model: canonicalModel(model), using: rows).estimate
    }

    private static func valuation(_ event: UsageEvent, model: String, using rows: [PriceRow]) -> (estimate: MoneyEstimate?, reason: String) {
        guard let time = event.timestamp else { return (nil, "缺请求时间") }
        guard let row = rate(for: model, provider: event.provider, at: time, rows: rows) else {
            switch model {
            case "cursor auto", "adaptive", "summarizer", "compactor", "grok-bot-default", "grok-bot-automation", "grok-bot-cua":
                return (nil, "路由记录缺少实际模型或适用单价")
            case "deepseek-v4.1-flash-expires-on-0910": return (nil, "预览模型当期单价未核实")
            case "swe-2-max", "swe-2-high", "swe-1-6-slow": return (nil, "未核实该模型的每 token 公开单价")
            default: return (nil, "缺该模型与渠道的适用价目")
            }
        }
        if event.isDroidAggregate && event.total == nil { return (nil, "累计分项是否重叠尚未确认") }
        if event.isDroidAggregate, let start = event.observationStart {
            if rate(for: model, provider: event.provider, at: start, rows: rows)?.since != row.since {
                return (nil, "观测区间跨越价目生效时间")
            }
            if ["deepseek", "deepseek-go"].contains(row.rule), floor(start.timeIntervalSince1970 / 3600) != floor(time.timeIntervalSince1970 / 3600) {
                return (nil, "跨小时汇总缺少分时计价明细")
            }
        }
        guard let input = event.input, let output = event.output, input >= 0, output >= 0 else { return (nil, "缺有效输入或输出计数") }
        let write = event.cacheWrite ?? 0
        // When the independent total is exhausted by known categories, an omitted
        // cache-read count is provably zero. A missing total cannot establish that.
        let read: Int
        if let count = event.cacheRead { read = count }
        else if let total = event.reportedTotal, Decimal(total) == Decimal(input) + Decimal(output) + Decimal(write) { read = 0 }
        else { return (nil, "缺缓存读取计数") }
        // Devin can report metered writes for GPT-6 as well as Claude. Without
        // an independent total, an omitted count is not proof of zero writes.
        let meteredWrites = row.rule == "claude-cache" || (event.source == .devinCLI && model.hasPrefix("gpt-6"))
        if meteredWrites, event.cacheWrite == nil, event.reportedTotal == nil { return (nil, "缺缓存写入计数") }
        guard write >= 0, read >= 0 else { return (nil, "缓存计数无效") }
        guard write == 0 || row.write != nil else { return (nil, "缺适用的缓存写入单价或时长") }
        guard read == 0 || row.read != nil else { return (nil, "缺缓存读取单价") }
        let prompt = Decimal(input) + Decimal(read) + Decimal(write)
        if let total = event.reportedTotal, prompt + Decimal(output) != Decimal(total) { return (nil, "分项之和与来源总数不符") }
        var inputFactor = Decimal(1)
        var outputFactor = Decimal(1)
        switch row.rule {
        // A Cursor usage record can sum several inference calls. When their *total*
        // prompt is below the threshold, each call used the base tariff. Above it
        // we cannot recover which calls paid the long-context rate.
        case "grok47-aggregate" where prompt > 256_000:
            return (nil, "汇总记录缺少单次上下文档位")
        case "long272k" where prompt > 272_000:
            guard event.source != .cursor && !event.isDroidAggregate else { return (nil, "汇总记录缺少单次上下文档位") }
            inputFactor = 2
            outputFactor = 1.5
        case "deepseek", "deepseek-go":
            var utc = Calendar(identifier: .gregorian)
            utc.timeZone = TimeZone(secondsFromGMT: 0)!
            let parts = utc.dateComponents([.year, .month, .day, .weekday, .hour], from: time)
            if let day = parts.weekday, (2...6).contains(day), let hour = parts.hour,
               (1..<4).contains(hour) || (6..<10).contains(hour), row.rule == "deepseek-go" || !PriceCalendar.isHoliday(parts) {
                inputFactor = 2
                outputFactor = 2
            }
        default: break
        }
        let promptCost = Decimal(input) * row.input + Decimal(read) * (row.read ?? 0) + Decimal(write) * (row.write ?? 0)
        let amount = (promptCost * inputFactor + Decimal(output) * row.output * outputFactor) / 1_000_000
        return (MoneyEstimate(amount: amount, currency: row.currency, sourceURL: row.source, effectiveFrom: row.since,
                             inputPerMillion: row.input * inputFactor, outputPerMillion: row.output * outputFactor,
                             cacheReadPerMillion: row.read.map { $0 * inputFactor }, cacheWritePerMillion: row.write.map { $0 * inputFactor },
                             isCarriedForward: row.since > time), "")
    }
}

private enum PriceCalendar {
    // State Council annual holiday ranges; peak hours are specified in UTC on weekdays.
    static let ranges: [Int: [ClosedRange<Int>]] = [
        2025: [101...101, 128...204, 404...406, 501...505, 531...602, 1001...1008],
        2026: [101...103, 215...223, 404...406, 501...505, 619...621, 925...927, 1001...1007]
    ]
    static func isHoliday(_ date: DateComponents) -> Bool {
        guard let year = date.year, let month = date.month, let day = date.day else { return false }
        return ranges[year]?.contains { $0.contains(month * 100 + day) } ?? false
    }
}
