import Foundation

public enum PriceFeed: String, CaseIterable, Sendable {
    case liteLLM = "LiteLLM"
    case modelsDev = "models.dev"
    case openRouter = "OpenRouter"

    var url: URL {
        switch self {
        case .liteLLM: URL(string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")!
        case .modelsDev: URL(string: "https://models.dev/api.json")!
        case .openRouter: URL(string: "https://openrouter.ai/api/v1/models")!
        }
    }
}

public struct PriceChange: Identifiable, Sendable {
    public let id: String
    let row: PriceRow
    let old: PriceRow?

    public var summary: String {
        func label(_ price: PriceRow) -> String {
            func rates(_ prompt: Decimal) -> String {
                let rates = price.rates(forPrompt: prompt)
                let read = rates.read?.formatted() ?? String(localized: "未知", bundle: .module)
                let write = rates.write?.formatted() ?? String(localized: "未知", bundle: .module)
                return String(localized: "\(price.currency) 输入 \(rates.input.formatted())，输出 \(rates.output.formatted())，缓存读 \(read)，写 \(write)", bundle: .module)
            }
            let thresholds = Set((price.contextTiers ?? []).map(\.above)).sorted()
            return ([rates(0)] + thresholds.map { "> \($0.formatted()) tokens · \(rates(Decimal($0) + 1))" }).joined(separator: "\n")
        }
        let from = old.map(label) ?? String(localized: "无价目", bundle: .module)
        return String(localized: "\(from) → \(label(row))（每百万 token）", bundle: .module)
    }
}

public struct PricePreview: Sendable {
    public let changes: [PriceChange]
    public let protectedCount: Int
    let generation: Int
}

private enum PriceUpdateError: LocalizedError {
    case noPrices, unavailable, stalePreview, damagedStore
    var errorDescription: String? {
        switch self {
        case .noPrices: String(localized: "来源未提供可识别的文本模型价目。", bundle: .module)
        case .unavailable: String(localized: "公开价目源不可用或返回数据超出限制。", bundle: .module)
        case .stalePreview: String(localized: "价目已变更，请重新预览后确认。", bundle: .module)
        case .damagedStore: String(localized: "已保存的补充价目无法读取。为保留原有历史，本次更新已停止。", bundle: .module)
        }
    }
}

/// Writes succeed atomically before the in-memory index becomes visible to estimates.
final class PriceUpdates: @unchecked Sendable {
    let official: [String: [PriceRow]]
    private let url: URL
    private let lock = NSLock()
    private var generation = 0
    private var rows: [String: [PriceRow]] = [:]
    private var damaged = false
    private var revision = "bundled"
    var version: String { lock.withLock { revision } }
    var models: [String] { lock.withLock { Set(official.keys).union(rows.keys).sorted() } }

    init(official: [PriceRow], url: URL) {
        self.url = url
        self.official = Dictionary(grouping: official.flatMap { row in row.models.map { ($0, row) } },
                                   by: { $0.0 }).mapValues { $0.map(\.1) }
        do {
            let data = try Data(contentsOf: url)
            let history = try JSONDecoder().decode([PriceRow].self, from: data)
            rows = Dictionary(grouping: history, by: { Self.key($0.models.first ?? "") })
            revision = try fileVersion()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            // First launch.
        } catch { damaged = true }
    }

    static func key(_ raw: String) -> String {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let slash = name.firstIndex(of: "/") else { return PriceBook.canonicalModel(name) }
        return name[..<slash] + "/" + PriceBook.canonicalModel(String(name[name.index(after: slash)...]))
    }

    func snapshot() -> PriceCatalog {
        lock.withLock { PriceCatalog(official: official, additional: rows, version: revision) }
    }

    func candidates(model: String, provider: String?) -> [PriceRow] {
        lock.withLock {
            let base = rows[Self.key(model)] ?? []
            guard let provider else { return base }
            return (rows[Self.key("\(provider)/\(model)")] ?? []) + base
        }
    }

    func saveManual(model: String, input: Decimal, output: Decimal, read: Decimal?, write: Decimal?, currency: String, since: Date) throws {
        let id = PriceBook.canonicalModel(model)
        guard !id.isEmpty, id.count <= 256, id != "codex-auto-review", ["USD", "CNY"].contains(currency),
              [input, output, read, write].compactMap({ $0 }).allSatisfy({ !$0.isNaN && $0 >= 0 }) else { throw PriceUpdateError.noPrices }
        let row = PriceRow(models: [id], currency: currency, source: URL(string: "tokendog://prices/manual")!,
                           since: since, input: input, output: output, read: read, write: write, rule: nil)
        let change = try preview([row])

        try apply(change)
    }

    func preview(_ incoming: [PriceRow], uncoveredOnly: Bool = false) throws -> PricePreview {
        try lock.withLock {
            guard !damaged else { throw PriceUpdateError.damagedStore }
            var protectedCount = 0
            var changes: [PriceChange] = []
            for row in incoming {
                guard let raw = row.models.first else { continue }
                let model = Self.key(raw)
                let base = String(model.split(separator: "/").last ?? Substring(model))
                if official[model] != nil || official[base] != nil {
                    protectedCount += 1
                    if uncoveredOnly { continue }
                }
                if uncoveredOnly, (rows[model] ?? []).contains(where: \.isManual) || (rows[base] ?? []).contains(where: \.isManual) { continue }
                let old = rows[model]?.filter { $0.since <= row.since && $0.source == row.source }.max { $0.since < $1.since }
                if let old, old.input == row.input, old.output == row.output, old.read == row.read,
                   old.write == row.write, old.source == row.source, old.currency == row.currency,
                   old.rule == row.rule, old.contextTiers == row.contextTiers { continue }
                changes.append(PriceChange(id: model, row: row, old: old))
            }
            return PricePreview(changes: changes.sorted { $0.id < $1.id }, protectedCount: protectedCount, generation: generation)
        }
    }

    func apply(_ preview: PricePreview) throws {
        try lock.withLock {
            guard !damaged else { throw PriceUpdateError.damagedStore }
            guard generation == preview.generation else { throw PriceUpdateError.stalePreview }
            guard !preview.changes.isEmpty else { return }
            var next = rows
            for change in preview.changes {
                next[change.id, default: []].removeAll { $0.since == change.row.since && $0.source == change.row.source }
                next[change.id, default: []].append(change.row)
            }
            let data = try JSONEncoder().encode(next.values.flatMap { $0 })
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
            rows = next
            revision = try fileVersion()
            generation += 1
        }
    }

    private func fileVersion() throws -> String {
        // URL resource values may be cached even after an atomic replacement
        // at the same URL. Read the current file's identity on each revision.
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return "\(attributes[.systemFileNumber] ?? "")-\((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)-\(attributes[.size] ?? 0)"
    }
}

final class PriceNetworkPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public extension PriceBook {
    static func saveManual(model: String, input: Decimal, output: Decimal, read: Decimal?, write: Decimal?, currency: String, since: Date) throws {
        try updates.saveManual(model: model, input: input, output: output, read: read, write: write, currency: currency, since: since)
    }
    static func preview(source: PriceFeed, effectiveFrom: Date, uncoveredOnly: Bool = false) async throws -> PricePreview {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 45
        let session = URLSession(configuration: config, delegate: PriceNetworkPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (file, response) = try await session.download(from: source.url)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == source.url,
              let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 24 * 1024 * 1024
        else { throw PriceUpdateError.unavailable }
        let rows = try PublicPrices.parse(Data(contentsOf: file), source: source, effectiveFrom: effectiveFrom)
        return try updates.preview(rows, uncoveredOnly: uncoveredOnly)
    }

    static func apply(_ preview: PricePreview) throws { try updates.apply(preview) }
}

enum PublicPrices {
    private static func rate(_ raw: Any?, scale: Decimal) -> Decimal? {
        guard let raw else { return nil }
        let text: String
        if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            text = number.stringValue
        } else if let string = raw as? String { text = string } else { return nil }
        guard let finite = Double(text), finite.isFinite, finite >= 0,
              var amount = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !amount.isNaN else { return nil }
        amount *= scale
        return amount.isNaN ? nil : amount
    }

    private static func threshold(_ raw: Any?) -> Int? {
        guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              let value = Int(exactly: number), value >= 0 else { return nil }
        return value
    }

    private static func contextTier(_ entry: [String: Any], above: Int, source: PriceFeed) -> ContextPriceTier? {
        let router = source == .openRouter
        let keys = router ? ["prompt", "completion", "input_cache_read", "input_cache_write"] : ["input", "output", "cache_read", "cache_write"]
        let rates = keys.map { rate(entry[$0], scale: router ? 1_000_000 : 1) }
        guard rates.contains(where: { $0 != nil }),
              zip(keys, rates).allSatisfy({ key, value in entry[key] == nil || value != nil }) else { return nil }
        // TokenDog includes reasoning in output. Only a shared output rate is representable.
        if let reasoning = entry["reasoning"] {
            guard let output = rates[1], rate(reasoning, scale: 1) == output else { return nil }
        }
        return ContextPriceTier(above: above, input: rates[0], output: rates[1], read: rates[2], write: rates[3])
    }

    private static func modelsDevTiers(_ cost: [String: Any]) -> [ContextPriceTier]? {
        guard !cost.keys.contains(where: { $0.hasPrefix("context_over") && $0 != "context_over_200k" }),
              let entries = (cost["tiers"] ?? []) as? [[String: Any]] else { return nil }
        if entries.isEmpty {
            guard let legacy = cost["context_over_200k"] else { return [] }
            guard let fields = legacy as? [String: Any],
                  let tier = contextTier(fields, above: 200_000, source: .modelsDev) else { return nil }
            return [tier]
        }
        // v1 also publishes the first structured tier under the legacy 200k key,
        // even for a different threshold. Use the structured size when available.
        var tiers: [ContextPriceTier] = []
        var thresholds = Set<Int>()
        let fields: Set<String> = ["tier", "input", "output", "cache_read", "cache_write", "reasoning", "input_audio", "output_audio"]
        for entry in entries {
            guard fields.isSuperset(of: entry.keys),
                  let condition = entry["tier"] as? [String: Any], condition.count == 2,
                  condition["type"] as? String == "context", let size = threshold(condition["size"]),
                  thresholds.insert(size).inserted,
                  let tier = contextTier(entry, above: size, source: .modelsDev) else { return nil }
            tiers.append(tier)
        }
        return tiers.sorted { $0.above < $1.above }
    }

    private static func openRouterTiers(_ raw: Any?) -> [ContextPriceTier]? {
        guard let entries = (raw ?? []) as? [[String: Any]] else { return nil }
        // Other conditions (such as UTC time windows) cannot be evaluated as context thresholds.
        let fields: Set<String> = ["min_prompt_tokens", "prompt", "completion", "input_cache_read", "input_cache_write",
                                   "input_cache_write_1h", "audio", "input_audio_cache"]
        var tiers: [ContextPriceTier] = []
        for entry in entries {
            guard fields.isSuperset(of: entry.keys), let size = threshold(entry["min_prompt_tokens"]),
                  let tier = contextTier(entry, above: size, source: .openRouter) else { return nil }
            tiers.append(tier)
        }
        return tiers
    }

    static func parse(_ data: Data, source: PriceFeed, effectiveFrom: Date) throws -> [PriceRow] {
        guard let catalog = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw PriceUpdateError.noPrices
        }
        var prices: [String: PriceRow] = [:]
        func add(_ name: String, _ input: Any?, _ output: Any?, _ read: Any?, _ write: Any?, scale: Decimal, tiers: [ContextPriceTier] = []) {
            let id = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !id.isEmpty, id.count <= 256, let input = rate(input, scale: scale),
                  let output = rate(output, scale: scale) else { return }
            prices[id] = PriceRow(models: [id], currency: "USD", source: source.url, since: effectiveFrom,
                                  input: input, output: output, read: rate(read, scale: scale),
                                  write: rate(write, scale: scale), rule: nil, contextTiers: tiers.isEmpty ? nil : tiers)
        }
        switch source {
        case .liteLLM:
            for (id, value) in catalog {
                guard let entry = value as? [String: Any],
                      entry["mode"] as? String == "chat" || entry["mode"] as? String == "completion",
                      !entry.keys.contains(where: { $0.contains("cost_per_token_above") })
                else { continue }
                add(id, entry["input_cost_per_token"], entry["output_cost_per_token"],
                    entry["cache_read_input_token_cost"], entry["cache_creation_input_token_cost"], scale: 1_000_000)
            }
        case .modelsDev:
            for (provider, value) in catalog {
                guard let details = value as? [String: Any], let models = details["models"] as? [String: Any] else { continue }
                for (key, value) in models {
                    guard let entry = value as? [String: Any], let cost = entry["cost"] as? [String: Any],
                          let tiers = modelsDevTiers(cost) else { continue }
                    if !tiers.isEmpty, let reasoning = cost["reasoning"],
                       rate(reasoning, scale: 1) != rate(cost["output"], scale: 1) { continue }
                    let model = entry["id"] as? String ?? key
                    let id = model.hasPrefix(provider + "/") ? model : provider + "/" + model
                    add(id, cost["input"], cost["output"], cost["cache_read"], cost["cache_write"], scale: 1, tiers: tiers)
                }
            }
        case .openRouter:
            for entry in catalog["data"] as? [[String: Any]] ?? [] {
                guard let id = entry["id"] as? String, let price = entry["pricing"] as? [String: Any],
                      let tiers = openRouterTiers(price["overrides"]),
                      price["request"] == nil || rate(price["request"], scale: 1) == 0 else { continue }
                add(id, price["prompt"], price["completion"], price["input_cache_read"], price["input_cache_write"], scale: 1_000_000, tiers: tiers)
            }
        }
        guard !prices.isEmpty else { throw PriceUpdateError.noPrices }
        return Array(prices.values)
    }
}
