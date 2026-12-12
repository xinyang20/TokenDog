import Foundation

public enum CacheWriteDefault: Int, Codable, CaseIterable, Sendable {
    case fiveMinutes = 5, thirtyMinutes = 30

    fileprivate var tierCode: String { "official_cache_\(rawValue)m" }
    public var label: String { String(localized: "缓存写入按默认 \(rawValue) 分钟估算", bundle: .module) }

    public static func notes(in money: [MoneyBucket]) -> [String] {
        let tiers = Set(money.map { LedgerVocabulary.tierCodes[$0.tier] ?? $0.tier })
        return allCases.filter { tiers.contains($0.tierCode) || tiers.contains($0.tierCode + SpeedDefault.suffix) }.map(\.label)
    }
}

/// A Fast request whose tariff publishes no Fast rate is estimated at twice the standard rate.
public enum SpeedDefault {
    static let suffix = "_fast_2x"
    public static var label: String { String(localized: "快速模式按标准价 2 倍推算", bundle: .module) }
}

/// Antigravity records no cache creation count, so an estimate on a tariff that meters cache writes prices none.
public enum UnrecordedWrite {
    static let suffix = "_unrecorded_write"
    public static var label: String { String(localized: "缓存写入未记录，按 0 估算", bundle: .module) }
}

/// Estimates that rest on a default tariff tier because the source did not record the tier it used.
public enum TariffDefault {
    static let baseContextTier = "official_base_context"
    public static var baseContextLabel: String { String(localized: "汇总记录按基础上下文档估算", bundle: .module) }

    public static func notes(in money: [MoneyBucket]) -> [String] {
        let codes = money.map { LedgerVocabulary.tierCodes[$0.tier] ?? $0.tier }
        let base = codes.contains(baseContextTier)
        let speed = codes.contains { $0.hasSuffix(SpeedDefault.suffix) }
        let write = codes.contains { $0.hasSuffix(UnrecordedWrite.suffix) }
        return CacheWriteDefault.notes(in: money) + (base ? [baseContextLabel] : []) + (speed ? [SpeedDefault.label] : [])
            + (write ? [UnrecordedWrite.label] : [])
    }

    public static func applies(to tier: String) -> Bool {
        (LedgerVocabulary.tierCodes[tier] ?? tier).hasPrefix("official_")
    }
}

public struct MoneyEstimate: Equatable, Sendable {
    public var tier: String { LedgerVocabulary.tierLabel(tierCode) }
    var tierCode: String {
        let code: String
        if sourceURL.scheme == "tokendog" { code = sourceURL.lastPathComponent == "free" ? "free" : "manual" } else {
            switch PriceFeed.allCases.first(where: { $0.url == sourceURL }) {
            case .liteLLM: code = "public_litellm"
            case .modelsDev: code = "public_modelsdev"
            case .openRouter: code = "public_openrouter"
            case nil: code = usesBaseContext ? TariffDefault.baseContextTier : cacheWriteDefault?.tierCode ?? "official"
            }
        }
        return code + (speedDefault ? SpeedDefault.suffix : "") + (unrecordedWrite ? UnrecordedWrite.suffix : "")
    }
    public let amount: Decimal
    public let currency: String
    public let sourceURL: URL
    public let effectiveFrom: Date
    public let inputPerMillion: Decimal
    public let outputPerMillion: Decimal
    public let cacheReadPerMillion: Decimal?
    public let cacheWritePerMillion: Decimal?
    public let isCarriedForward: Bool
    public let cacheWriteDefault: CacheWriteDefault?
    public let usesBaseContext: Bool
    /// The rates are twice the standard tariff because no Fast rate is published for it.
    public var speedDefault = false
    /// The tariff meters cache writes but the source recorded none, so none are priced.
    public var unrecordedWrite = false
}

/// A matching entry replaces only its published fields. Later matches win per field.
struct ContextPriceTier: Codable, Equatable, Sendable {
    let above: Int
    let input: Decimal?
    let output: Decimal?
    let read: Decimal?
    let write: Decimal?
}

struct SpeedRates: Codable, Equatable, Sendable {
    let input: Decimal
    let output: Decimal
    let read: Decimal?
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
    var defaultWriteDuration: CacheWriteDefault?
    /// Published Fast and Ultrafast rates as multiples of every standard rate of the row.
    var fast: Decimal?
    var ultrafast: Decimal?
    /// Published Fast rates that are no finite multiple of the standard rates.
    var fastRates: SpeedRates?
    /// The tariff publishes no Fast rate above its long-context threshold.
    var fastShortContext: Bool?
    var contextTiers: [ContextPriceTier]?

    func rates(forPrompt prompt: Decimal) -> (input: Decimal, output: Decimal, read: Decimal?, write: Decimal?) {
        var rates = (input: input, output: output, read: read, write: write)
        for tier in contextTiers ?? [] where prompt > Decimal(tier.above) {
            rates.input = tier.input ?? rates.input
            rates.output = tier.output ?? rates.output
            rates.read = tier.read ?? rates.read
            rates.write = tier.write ?? rates.write
        }
        return rates
    }

    enum CodingKeys: String, CodingKey {
        case models, currency, source, since, input, output, read, write, rule, fast, ultrafast, fastRates, fastShortContext, contextTiers
        // Retain the key used by bundled and persisted catalogs.
        case defaultWriteDuration = "droidWriteDefault"
    }
    var isManual: Bool { source.absoluteString == "tokendog://prices/manual" }
}

struct PriceVendor: Decodable, Sendable {
    enum Kind: String, Decodable, Sendable { case vendor, channel, free }
    let id: String
    let name: String
    let kind: Kind
    let checked: String?
    let pages: [URL]
    let domains: [String]
    let aliases: [String]
    var feeds: [String]?
    let prices: [PriceRow]

    static func decode(_ data: Data) throws -> PriceVendor {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(PriceVendor.self, from: data)
    }
}

public struct PriceVendorSummary: Identifiable, Sendable {
    public let id: String
    public let name: String
    public let checked: String
    public let page: URL?
    public let models: Int
}

public enum PriceBook {
    static let vendorFiles: [URL] = (Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: nil) ?? [])
        .filter { $0.lastPathComponent.hasPrefix("prices-") }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    static let vendors: [PriceVendor] = vendorFiles.compactMap { try? PriceVendor.decode(Data(contentsOf: $0)) }
    private static let prices: [PriceRow] = vendors.flatMap(\.prices)
    static let aliasPrefixes: [String] = vendors.flatMap(\.aliases).sorted { $0.count > $1.count }
    public static var officialVendors: [PriceVendorSummary] {
        vendors.filter { $0.kind == .vendor }.map {
            PriceVendorSummary(id: $0.id, name: $0.name, checked: $0.checked ?? "", page: $0.pages.first,
                               models: Set($0.prices.flatMap(\.models)).count)
        }
    }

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
    static let rulesVersion = "2026.12.r5.9"
    public static var catalogVersion: String { rulesVersion + "/" + updates.version }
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
        return valuation(UsageEvent(id: "", source: recordedSource ?? source, sessionID: "", model: model, provider: route,
                                   timestamp: time, input: 0, output: 0, cacheRead: 0, cacheWrite: 0), referenceRate: true).estimate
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

    /// Google exposes model resources as models/<id>. Some clients use google/<id>.
    /// Preview identifiers and dated releases can carry their own tariffs.
    private static func geminiID(_ name: String) -> String? {
        if name.hasPrefix("gemini-") { return name }
        for prefix in ["models/", "google/"] where name.hasPrefix(prefix + "gemini-") {
            return String(name.dropFirst(prefix.count))
        }
        return nil
    }

    public static func estimate(_ event: UsageEvent) -> MoneyEstimate? {
        valuation(event).estimate
    }

    static func valuation(_ event: UsageEvent, catalog: PriceUpdates = updates, referenceRate: Bool = false) -> (estimate: MoneyEstimate?, reason: String) {
        let result = codedValuation(event, catalog: catalog.snapshot(), referenceRate: referenceRate)
        return (result.estimate, LedgerVocabulary.reasonLabel(result.reason))
    }

    static func codedValuation(_ event: UsageEvent, catalog: PriceCatalog, referenceRate: Bool = false) -> (estimate: MoneyEstimate?, reason: String) {
        guard let raw = event.model, !raw.isEmpty else {
            // The project owner prices Factory deltas observed before a reply names its model as free.
            guard event.source == .droid else { return (nil, "missing_model") }
            return (freeEstimate(currency: "USD", since: freeSince, time: event.timestamp ?? event.observationEnd), "")
        }
        let exactGeminiID = geminiID(raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        var model = canonicalModel(raw)
        if catalog.official[model] == nil, catalog.candidates(model: model, provider: event.provider).isEmpty,
           let prefix = aliasPrefixes.first(where: model.hasPrefix), catalog.official[String(model.dropFirst(prefix.count))] != nil {
            model = String(model.dropFirst(prefix.count))
        }
        // Keep the custom route as the ledger identity. For price lookup alone,
        // recognize a catalog model optionally followed by Factory's numeric slot.
        if event.source == .droid, model.hasPrefix("custom:"),
           catalog.official[model] == nil, catalog.candidates(model: model, provider: event.provider).isEmpty {
            let name = String(model.dropFirst("custom:".count))
            var candidates = [name]
            if let slot = name.range(of: #"-[0-9]+$"#, options: .regularExpression) {
                candidates.append(String(name[..<slot.lowerBound]))
            }
            if let known = candidates.first(where: { !$0.contains("/") && catalog.official[$0] != nil }) { model = known }
            else if let known = candidates.compactMap({ $0.hasSuffix("-fast") ? String($0.dropLast("-fast".count)) : nil })
                .first(where: { !$0.contains("/") && catalog.official[$0] != nil }) { model = known + "-fast" }
        }
        let route = event.billingProvider ?? (event.source == .devinDesktop ? "devin" : nil)
        let allowed: String?
        switch (event.source, route) {
        case (.cursor,"cursor"), (.devinCLI,"devin"), (.devinDesktop,"devin"), (.openCode,"opencode-go"), (.dsh,"opencode-go"), (.zcode,"opencode-go"):
            allowed = route
        default: allowed = nil
        }
        let pieces = model.split(separator: "/", maxSplits: 1)
        if pieces.count == 2, ["cursor","devin","opencode-go"].contains(String(pieces[0])), String(pieces[0]) != allowed {
            return (nil, "wrong_channel")
        }
        let base = (pieces.count == 2 && String(pieces[0]) == allowed) ? String(pieces[1]) : model
        if ["auto","adaptive"].contains(base) {
            return (nil, "unresolved_route")
        }
        // Codex records the service tier a request ran at, Claude Code its speed.
        var speed: SpeedRequest?
        switch event.source {
        case .codex:
            switch event.serviceMode {
            case nil: break
            case "fast": speed = SpeedRequest(tier: .fast, inferable: true)
            case "ultrafast": speed = SpeedRequest(tier: .ultrafast, inferable: false)
            default: return (nil, "unknown_service_tier")
            }
        case .claude where event.serviceMode?.split(separator: "+").contains("fast") == true:
            speed = SpeedRequest(tier: .fast, inferable: true)
        default: break
        }
        // Devin appends the reasoning effort to the model it ran, and Antigravity its routing
        // variant. These change how many tokens a request uses, not what a token costs, so the
        // bare model's tariff applies when the full name has none of its own. The ledger keeps the full name.
        let variants = allowed == "devin" || event.source == .antigravity
        func names(_ name: String) -> [String] { [name] + (variants ? [withoutEffort(name)].compactMap { $0 } : []) }
        let preferred = event.displayCurrency ?? "USD"
        func search(_ names: [String], speed: SpeedRequest?) -> (estimate: MoneyEstimate?, reason: String, matched: Bool) {
            var firstReason: String?
            func tryRows(_ rows: [PriceRow], _ name: String) -> (estimate: MoneyEstimate?, reason: String, matched: Bool)? {
                guard !rows.isEmpty else { return nil }
                let result = valuation(event, model: name, provider: route, using: rows, referenceRate: referenceRate, speed: speed)
                if result.estimate != nil { return (result.estimate, result.reason, true) }
                if firstReason == nil { firstReason = result.reason }
                switch result.reason {
                case "missing_write_rate", "missing_read_rate", "missing_rate": return nil
                default: return (result.estimate, result.reason, true)
                }
            }
            for candidate in names {
                let name = (candidate == model ? exactGeminiID : nil) ?? candidate
                for key in [allowed.map { $0 + "/" + name }, name].compactMap({ $0 }) {
                    guard let official = catalog.official[key] else { continue }
                    for currency in [preferred, preferred == "USD" ? "CNY" : "USD"] {
                        if let result = tryRows(official.filter { $0.currency == currency }, name) { return result }
                    }
                }
            }
            let provider = ["cursor","devin","opencode-go"].contains(route ?? "") ? allowed : route
            let extra = names.map { (name: $0, rows: catalog.candidates(model: $0, provider: provider)) }
            for (name, rows) in extra {
                if let result = tryRows(rows.filter(\.isManual), name) { return result }
            }
            for feed in PriceFeed.allCases {
                for (name, rows) in extra {
                    if let result = tryRows(rows.filter { $0.source == feed.url }, name) { return result }
                }
            }
            return (nil, firstReason ?? valuation(event, model: names[0], provider: route, using: []).reason, firstReason != nil)
        }
        let direct = search(names(base), speed: speed)
        // Factory and Devin name a Fast variant by appending "-fast". Without a tariff of its
        // own, the variant uses the standard model's Fast rate, or twice its standard rate.
        if direct.estimate == nil, !direct.matched, [.droid, .devinCLI, .devinDesktop].contains(event.source),
           base.hasSuffix("-fast"), base.count > "-fast".count {
            let standard = search(names(String(base.dropLast("-fast".count))), speed: SpeedRequest(tier: .fast, inferable: true))
            if standard.matched { return (standard.estimate, standard.reason) }
        }
        return (direct.estimate, direct.reason)
    }

    struct SpeedRequest {
        enum Tier { case fast, ultrafast }
        let tier: Tier
        /// Whether twice the standard rate stands in for a Fast rate the tariff does not publish.
        let inferable: Bool
    }

    /// Strips every trailing reasoning effort or routing variant, as in `-tiered-high`.
    static func withoutEffort(_ model: String) -> String? {
        guard let effort = model.range(of: #"(-(tiered|thinking|minimal|low|medium|high|xhigh|max))+$"#, options: .regularExpression),
              effort.lowerBound > model.startIndex else { return nil }
        return String(model[..<effort.lowerBound])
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

    private static let freeSource = URL(string: "tokendog://prices/free")!
    private static let freeSince = Date(timeIntervalSince1970: 1_577_836_800)

    private static func freeEstimate(currency: String, since: Date, time: Date?, source: URL = freeSource) -> MoneyEstimate {
        MoneyEstimate(amount: 0, currency: currency, sourceURL: source, effectiveFrom: since, inputPerMillion: 0,
                      outputPerMillion: 0, cacheReadPerMillion: 0, cacheWritePerMillion: 0, isCarriedForward: time.map { since > $0 } ?? true,
                      cacheWriteDefault: nil, usesBaseContext: false)
    }

    static func estimate(_ event: UsageEvent, using rows: [PriceRow]) -> MoneyEstimate? {
        guard let model = event.model else { return nil }
        return valuation(event, model: canonicalModel(model), provider: event.billingProvider, using: rows).estimate
    }

    private static func valuation(_ event: UsageEvent, model: String, provider: String?, using rows: [PriceRow], referenceRate: Bool = false,
                                  speed: SpeedRequest? = nil) -> (estimate: MoneyEstimate?, reason: String) {
        // An undated record, such as Claude Code's cumulative cache totals or a Factory window
        // without a known start, uses the end of its window, or else carries the earliest tariff.
        let time = event.timestamp ?? event.observationEnd
        guard let row = rate(for: model, provider: provider, at: time ?? .distantPast, rows: rows) else {
            return (nil, model == "adaptive" ? "unresolved_route" : "missing_rate")
        }
        // A tariff of zero costs nothing whatever the record leaves out.
        if [row.input, row.output, row.read ?? 0, row.write ?? 0].allSatisfy({ $0 == 0 }) {
            return (freeEstimate(currency: row.currency, since: row.since, time: time, source: row.source), "")
        }
        if !referenceRate && event.isDroidAggregate && event.total == nil { return (nil, "incomplete_droid") }
        if event.isDroidAggregate, let start = event.observationStart {
            if rate(for: model, provider: provider, at: start, rows: rows)?.since != row.since {
                return (nil, "rate_boundary")
            }
            if ["deepseek", "deepseek-go"].contains(row.rule), floor(start.timeIntervalSince1970 / 3600) != floor((time ?? start).timeIntervalSince1970 / 3600) {
                return (nil, "hour_boundary")
            }
        }
        guard let input = event.input, let output = event.outputIncludingReasoning, input >= 0, output >= 0 else { return (nil, "invalid_io") }
        let write = event.cacheWrite ?? 0
        // When the independent total is exhausted by known categories, an omitted
        // cache-read count is provably zero. A missing total cannot establish that.
        let read: Int
        let devinContext = event.source == .devinCLI ? event.contextTokens.map { Decimal($0) } : nil
        // Claude Code's stats-cache keeps cache counts in separate undated totals, so a daily figure has none.
        let statsDay = event.source == .claude && event.sessionID == ClaudeStatsCache.sessionID && event.timestamp != nil
        if let count = event.cacheRead { read = count }
        else if statsDay { read = 0 }
        else if let context = devinContext, let writes = event.cacheWrite, context == Decimal(input) + Decimal(writes) { read = 0 }
        else if let total = event.reportedTotal, Decimal(total) == Decimal(input) + Decimal(output) + Decimal(write) { read = 0 }
        else { return (nil, "missing_cache_read") }
        // Devin can report metered writes for GPT-6 as well as Claude. Without
        // an independent total, an omitted count is not proof of zero writes.
        let devin = event.source == .devinCLI || event.source == .devinDesktop
        let meteredWrites = row.rule == "claude-cache" || (devin && model.hasPrefix("gpt-6"))
        let contextProvesZeroWrites = devinContext.map { $0 == Decimal(input) + Decimal(read) } ?? false
        let unrecordedWrite = meteredWrites && event.source == .antigravity && event.cacheWrite == nil
        if meteredWrites, event.cacheWrite == nil, event.reportedTotal == nil, !contextProvesZeroWrites, !statsDay, !unrecordedWrite {
            return (nil, "missing_cache_write")
        }
        guard write >= 0, read >= 0 else { return (nil, "invalid_cache") }
        let prompt = Decimal(input) + Decimal(read) + Decimal(write)
        if let total = event.reportedTotal, prompt + Decimal(output) != Decimal(total) { return (nil, "inconsistent_total") }
        if (event.isDroidAggregate || event.source == .cursor),
           row.contextTiers?.contains(where: { prompt > Decimal($0.above) }) == true {
            return (nil, "missing_context_tier")
        }
        let rates = row.rates(forPrompt: prompt)
        var inputRate = rates.input, outputRate = rates.output, readRate = rates.read
        var inputFactor = Decimal(1)
        var outputFactor = Decimal(1)
        var usesBaseContext = false
        let claudeTariff = event.source == .claude && row.rule == "claude-cache"
        // US-only inference applies the same multiplier to every token category.
        if claudeTariff, event.serviceMode?.split(separator: "+").contains("us") == true {
            inputFactor = Decimal(string: "1.1")!; outputFactor = inputFactor
        }
        switch row.rule {
        // A Cursor usage record can sum several inference calls. When their *total*
        // prompt is below the threshold, each call used the base tariff. Above it
        // we cannot recover which calls paid the long-context rate.
        case "glm51-context", "glm5-context", "glm47-context":
            if !referenceRate && (event.isDroidAggregate || event.source == .cursor) { return (nil, "missing_context_tier") }
            if prompt >= 32_768 {
                if row.rule == "glm51-context" { (inputRate, readRate, outputRate) = (8, 2, 28) }
                else if row.rule == "glm5-context" { (inputRate, readRate, outputRate) = (6, 1.5, 22) }
                else { (inputRate, readRate, outputRate) = (4, 0.8, 16) }
            } else if row.rule == "glm47-context", output >= 205 {
                (inputRate, readRate, outputRate) = (3, 0.6, 14)
            }
        // A Cursor record can sum several calls, so a prompt above the threshold does not show
        // that any one call crossed it. Estimate at the base tariff, the lowest tier, and mark it.
        case "grok47-aggregate" where prompt > 256_000:
            usesBaseContext = true
        case "long272k" where prompt > 272_000:
            guard event.source != .cursor && !event.isDroidAggregate else { return (nil, "missing_context_tier") }
            inputFactor = 2
            outputFactor = 1.5
        case "deepseek", "deepseek-go":
            guard let time else { break }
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
        // A published Fast or Ultrafast rate is a multiple of the standard rate of the same
        // context tier, so it stacks with the long-context premium.
        var speedDefault = false
        if let speed {
            let published = (speed.tier == .fast ? row.fast : row.ultrafast)
                .flatMap { row.fastShortContext == true && prompt > 272_000 ? nil : $0 }
            var factor = Decimal(1)
            if speed.tier == .fast, let fixed = row.fastRates {
                (inputRate, outputRate, readRate) = (fixed.input, fixed.output, fixed.read ?? readRate)
            } else if let published {
                factor = published
            } else if speed.inferable, speed.tier == .fast {
                factor = 2
                speedDefault = true
            } else { return (nil, "unpriced_fast_mode") }
            inputFactor *= factor
            outputFactor *= factor
        }
        // Only Claude Code reports how long a cache write lives. Every other record with cache
        // creation, and a Claude Code record without that split, uses the tariff's default
        // lifetime, which is its lowest creation price.
        let knownSplit = claudeTariff && event.cacheWrite1h != nil
        let defaultTTL: CacheWriteDefault? = knownSplit ? nil
            : row.defaultWriteDuration ?? (rates.write == nil && claudeTariff ? .fiveMinutes : nil)
        let writeRate = rates.write ?? (knownSplit || defaultTTL != nil ? inputRate * 1.25 : nil)
        let longWrites = event.source == .claude ? min(max(event.cacheWrite1h ?? 0, 0), write) : 0
        guard longWrites == 0 || claudeTariff else { return (nil, "missing_write_rate") }
        guard write - longWrites == 0 || writeRate != nil else { return (nil, "missing_write_rate") }
        guard read == 0 || readRate != nil else { return (nil, "missing_read_rate") }
        let promptCost = Decimal(input) * inputRate + Decimal(read) * (readRate ?? 0)
            + Decimal(write - longWrites) * (writeRate ?? 0) + Decimal(longWrites) * inputRate * 2
        let amount = (promptCost * inputFactor + Decimal(output) * outputRate * outputFactor) / 1_000_000
        return (MoneyEstimate(amount: amount, currency: row.currency, sourceURL: row.source, effectiveFrom: row.since,
                             inputPerMillion: inputRate * inputFactor, outputPerMillion: outputRate * outputFactor,
                             cacheReadPerMillion: readRate.map { $0 * inputFactor }, cacheWritePerMillion: writeRate.map { $0 * inputFactor },
                             isCarriedForward: time.map { row.since > $0 } ?? true, cacheWriteDefault: write > 0 ? defaultTTL : nil,
                             usesBaseContext: usesBaseContext, speedDefault: speedDefault, unrecordedWrite: unrecordedWrite), "")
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
