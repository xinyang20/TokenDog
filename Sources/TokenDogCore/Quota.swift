import Foundation

public enum QuotaProvider: String, CaseIterable, Codable, Sendable {
    case deepSeek, go, devin, glmCN, glmGlobal, factory, geminiWeb

    public var label: String {
        switch self {
        case .geminiWeb: "Gemini Apps"
        case .factory: "Factory Droid"
        case .deepSeek: "DeepSeek"
        case .go: "OpenCode Go"
        case .devin: "Devin"
        case .glmCN: String(localized: "GLM 国内", bundle: .module)
        case .glmGlobal: String(localized: "GLM 国际", bundle: .module)
        }
    }
}

public struct QuotaMetric: Codable, Sendable, Equatable {
    public let label: String
    public let value: Double
    public let unit: String
    public let reset: Date?

    public init(_ label: String, _ value: Double, _ unit: String, _ reset: Date? = nil) {
        self.label = label; self.value = value; self.unit = unit; self.reset = reset
    }
}

/// Billing details an authorized response already carries. Read only when the user asks to fill a subscription form.
public struct QuotaBillingHint: Codable, Sendable, Equatable {
    public var planName: String?
    public var periodStart: Date?
    public var periodEnd: Date?
    public init(planName: String? = nil, periodStart: Date? = nil, periodEnd: Date? = nil) {
        self.planName = planName; self.periodStart = periodStart; self.periodEnd = periodEnd
    }
    public var isEmpty: Bool { planName == nil && periodStart == nil && periodEnd == nil }
}

public struct QuotaSnapshot: Codable, Sendable {
    public let observedAt: Date
    public let metrics: [QuotaMetric]
    public var plan: String?
    public var previouslyReportedWindows: [SubscriptionWindowSample]?
    public var manuallyEnteredBalance: Bool?
    public var factoryIdentity: [String]?
    public let available: Bool?
    public var windowSamples: [SubscriptionWindowSample]?
    public var billing: QuotaBillingHint?
    public init(observedAt: Date, metrics: [QuotaMetric], plan: String? = nil, available: Bool? = nil,
                windowSamples: [SubscriptionWindowSample]? = nil) {
        self.observedAt = observedAt; self.metrics = metrics; self.plan = plan; self.available = available
        self.windowSamples = windowSamples
    }
}

public enum QuotaFailure: Error, LocalizedError {
    case credential, organization, forbidden, noPlan, rateLimited(until: Date?), invalidFormat, unavailable, badStatus(Int)
    public var errorDescription: String? {
        switch self {
        case .credential: "凭据无效或已过期"
        case .organization: "需要此账户的内部组织 ID"
        case .forbidden: "账户无权读取此项"
        case .noPlan: "当前账户没有此订阅"
        case .rateLimited: "服务商限流，请稍后刷新"
        case .invalidFormat: "接口改版，未识别返回字段"
        case .unavailable: "接口未提供可用的额度字段"
        case .badStatus(let code): "服务返回 HTTP \(code)"
        }
    }
}

public enum QuotaDecoder {
    static func number(_ value: Any?) -> Double? {
        if let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite { return value.doubleValue }
        if let value = value as? String, let result = Double(value), result.isFinite { return result }
        return nil
    }

    static func reset(_ value: Any?) -> Date? {
        if let n = number(value), n > 0 { return Date(timeIntervalSince1970: n > 10_000_000_000 ? n / 1000 : n) }
        return CursorReader.date(value).flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
    }

    public static func decode(_ data: Data, for provider: QuotaProvider, at time: Date = .now) throws -> QuotaSnapshot {
        if provider == .geminiWeb { return try GoogleQuota.gemini(data, at: time) }
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? LogFields else { throw QuotaFailure.invalidFormat }
        var metrics: [QuotaMetric] = []
        func record(_ label: String, _ value: Any?, _ unit: String, _ rawReset: Any? = nil) {
            guard let n = number(value), n >= 0, unit != "%" || n <= 100 else { return }
            metrics.append(QuotaMetric(label, n, unit, reset(rawReset)))
        }
        var plan: String?, available: Bool?
        var details = [SubscriptionWindowSample]()
        var confirmedEmpty = false
        switch provider {
        case .geminiWeb: throw QuotaFailure.invalidFormat
        case .factory: return try FactoryQuota.snapshot(body, at: time)
        case .deepSeek:
            guard let rows = body["balance_infos"] as? [LogFields] else { throw QuotaFailure.invalidFormat }
            confirmedEmpty = rows.isEmpty
            available = body["is_available"] as? Bool
            for row in rows {
                guard let currency = row.string("currency") else { continue }
                record("总余额", row["total_balance"], currency)
                record("赠送余额", row["granted_balance"], currency)
                record("充值余额", row["topped_up_balance"], currency)
            }
        case .go:
            guard let usage = body.field("usage") else { throw QuotaFailure.invalidFormat }
            confirmedEmpty = usage.isEmpty || usage.values.allSatisfy { $0 is NSNull }
            let labels = ["rolling":"5 小时","weekly":"本周","monthly":"本月"]
            let usual: [String: SubscriptionCycle] = ["rolling": .fiveHours, "weekly": .weekly, "monthly": .monthly]
            let keys = ["rolling","weekly","monthly"] + usage.keys.filter { labels[$0] == nil }.sorted()
            for key in keys {
                guard let row = usage.field(key), let p = number(row["percent"]), (0...100).contains(p) else { continue }
                let start = reset(row["startsAt"])
                let end = reset(row["resetsAt"])
                let measuredMinutes = start.flatMap { start in end.flatMap { Int(exactly: $0.timeIntervalSince(start) / 60) } }
                let minutes = (row.count("windowMinutes") ?? measuredMinutes).flatMap { (1...527_040).contains($0) ? $0 : nil }
                let hasDuration = row["windowMinutes"] != nil || measuredMinutes != nil
                let cycle: SubscriptionCycle = switch key {
                case "rolling" where !hasDuration || minutes == 300: .fiveHours
                // A calendar week or month may include a daylight saving transition.
                case "weekly" where !hasDuration || (10_020...10_140).contains(minutes ?? 0): .weekly
                case "monthly" where !hasDuration || (40_260...44_700).contains(minutes ?? 0): .monthly
                default: cycleForMinutes(minutes)
                }
                let changed = usual[key].map { $0 != cycle } ?? false
                let label = row.string("name") ?? (changed ? minutes.map { "\($0) 分钟" } ?? key : labels[key] ?? key)
                metrics.append(QuotaMetric(label, p, "%", end))
                details.append(.init(plan:.openCodeGo,pool:.plan,scope:"",windowKey:key == "rolling" && cycle == .fiveHours ? "fiveHours" : key,
                                     label:label,cycle:cycle,observedAt:time,startsAt:start,
                                     resetsAt:end,durationMinutes:minutes,percentUsed:p))
            }
        case .devin:
            (details, confirmedEmpty) = devinWindows(body, at: time)
            metrics = details.compactMap { sample in
                sample.percentUsed.map { QuotaMetric(sample.label, $0, "%", sample.resetsAt) }
            }
            let balance = number(body["overage_balance"]) ?? number(body["overage_balance_cents"]).map { $0 / 100 }
            record("额外余额", balance, "USD")
            plan = body.string("plan_name")
        case .glmCN, .glmGlobal:
            guard let payload = body.field("data"), let rows = payload["limits"] as? [LogFields] else { throw QuotaFailure.invalidFormat }
            confirmedEmpty = rows.isEmpty
            plan = payload.string("level") ?? body.string("level")
            let subscription = SubscriptionPlan.glm(provider: provider, reportedPlan: plan)
            let candidates = rows.compactMap { glmSample($0, plan: subscription, observedAt: time) }
            let series = Dictionary(grouping: candidates, by: \.windowKey)
            for sample in candidates {
                if let percent = sample.percentUsed { metrics.append(QuotaMetric(sample.label, percent, "%", sample.resetsAt)) }
                // Two indistinguishable pools must not overwrite each other in history.
                if series[sample.windowKey]?.count == 1 { details.append(sample) }
            }
        }
        guard confirmedEmpty || !metrics.isEmpty || details.contains(where:{ $0.hasMeasurements }) else { throw QuotaFailure.unavailable }
        return QuotaSnapshot(observedAt: time, metrics: metrics, plan: plan, available: available,
                             windowSamples:provider == .deepSeek ? nil : details)
    }

    private static func cycleForMinutes(_ minutes: Int?) -> SubscriptionCycle {
        switch minutes {
        case 300: .fiveHours
        case 1440: .daily
        case 10080: .weekly
        default: .reported
        }
    }

    private static func devinWindows(_ body: LogFields, at time: Date) -> ([SubscriptionWindowSample], Bool) {
        func flag(_ key: String) -> Bool? {
            guard let value = body[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
            return value.boolValue
        }
        if flag("has_quota_allocation") == false { return ([], true) }
        let known = ["daily", "weekly", "monthly"]
        let labels = ["daily": "本日", "weekly": "本周", "monthly": "本月"]
        let cycles: [String: SubscriptionCycle] = ["daily": .daily, "weekly": .weekly, "monthly": .monthly]
        let suffix = "_percentage"
        let keys: [String] = body.keys.compactMap { field in
            guard field.hasSuffix(suffix) else { return nil }
            let key = String(field.dropLast(suffix.count))
            guard key.utf8.count <= 80, key.range(of: #"^[a-z][a-z0-9]*(?:_[a-z0-9]+)*$"#, options: .regularExpression) != nil else { return nil }
            // Extra percentages (tax, discounts, etc.) alone do not identify a quota window.
            guard labels[key] != nil || flag("hide_\(key)_quota") != nil || body["\(key)_reset_at"] != nil
                    || body.string("\(key)_quota_name") != nil || body.string("\(key)_window_name") != nil
                    || body.count("\(key)_window_minutes") != nil else { return nil }
            return key
        }
        let ordered = known.filter(keys.contains) + keys.filter { !known.contains($0) }.sorted()
        let visible = ordered.filter { flag("hide_\($0)_quota") != true }
        let confirmedEmpty = visible.isEmpty && (!ordered.isEmpty || (flag("hide_daily_quota") == true && flag("hide_weekly_quota") == true))
        let windows: [SubscriptionWindowSample] = visible.compactMap { key in
            guard let value = number(body["\(key)_percentage"]), (0...100).contains(value) else { return nil }
            // Devin reports both fractions below one and percentages; exactly one means 1%.
            let percent = value > 0 && value < 1 ? value * 100 : value
            let minutes = body.count("\(key)_window_minutes").flatMap { (1...527_040).contains($0) ? $0 : nil }
            let label = body.string("\(key)_quota_name") ?? body.string("\(key)_window_name")
                ?? body.string("\(key)_name") ?? labels[key] ?? key
            return .init(plan: .devin, pool: .plan, scope: "", windowKey: key, label: label,
                         cycle: cycles[key] ?? cycleForMinutes(minutes), observedAt: time,
                         startsAt: reset(body["\(key)_start_at"]), resetsAt: reset(body["\(key)_reset_at"]),
                         durationMinutes: minutes, percentUsed: percent)
        }
        return (windows, confirmedEmpty)
    }
    private static func glmSample(_ row: LogFields, plan: SubscriptionPlan, observedAt: Date) -> SubscriptionWindowSample? {
        guard let type = row.string("type"), ["TOKENS_LIMIT","CREDIT_LIMIT","TIME_LIMIT"].contains(type) else { return nil }
        let scale = row.count("unit"), count = row.count("number")
        let multiplier = scale.flatMap { [1: 1440, 3: 60, 5: 1, 6: 10080][$0] }
        let minutes = count.flatMap { n in multiplier.flatMap { n > 0 && n <= 527040 / $0 ? n * $0 : nil } }
        let cycle: SubscriptionCycle
        let cadence: String
        if type == "TIME_LIMIT" { cycle = .monthly; cadence = "MCP 次数" }
        else {
            switch minutes {
            case 300: cycle = .fiveHours; cadence = "5 小时"
            case 1440: cycle = .daily; cadence = "每日"
            case 10080: cycle = .weekly; cadence = "本周"
            case let n?: cycle = .reported; cadence = "\(n) 分钟"
            case nil: cycle = .unknown; cadence = "时长未知"
            }
        }
        let model = row.string("model").flatMap { name in
            name.range(of: #"^[A-Za-z0-9_./:-]{1,128}$"#, options: .regularExpression) == nil ? nil : name
        }
        let label = [cadence, type == "CREDIT_LIMIT" ? "积分" : nil, model].compactMap { $0 }.joined(separator: " · ")
        let key = [type, scale.map(String.init) ?? "-", count.map(String.init) ?? "-", model ?? "-"].joined(separator: "/")
        return SubscriptionWindowSample(plan: plan, pool: .plan,
            scope: "", windowKey: key, label: label, cycle: cycle, observedAt: observedAt,
            resetsAt: reset(row["nextResetTime"]), durationMinutes: type == "TIME_LIMIT" ? nil : minutes,
            percentUsed: number(row["percentage"]), cap: number(row["usage"]), used: number(row["currentValue"]),
            remaining: number(row["remaining"]), unit: type == "TIME_LIMIT" ? "次" : type == "CREDIT_LIMIT" ? "积分" : "TOKENS_LIMIT 单位")
    }

}

final class NoQuotaRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

public enum QuotaClient {
    public static func normalizedKey(_ input: String, for provider: QuotaProvider) throws -> String {
        if provider == .geminiWeb { return try GoogleQuota.cookie(input) }
        var value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if provider == .devin, value.lowercased().hasPrefix("authorization:") {
            value = String(value.dropFirst("authorization:".count)).trimmingCharacters(in: .whitespaces)
            guard value.lowercased().hasPrefix("bearer ") else { throw QuotaFailure.credential }
        }
        if value.lowercased().hasPrefix("bearer ") { value = String(value.dropFirst(7)).trimmingCharacters(in: .whitespaces) }
        guard !value.isEmpty, value.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else { throw QuotaFailure.credential }
        return value
    }
    static func request(_ provider: QuotaProvider, key: String, org: String, plan: Bool = false) throws -> URLRequest {
        let bare = try normalizedKey(key, for: provider)
        let url: String
        switch provider {
        case .geminiWeb: return GoogleQuota.request(cookie: bare)
        case .factory: url = "https://api.factory.ai/api/billing/limits"
        case .deepSeek: url = "https://api.deepseek.com/user/balance"
        case .go: url = "https://opencode.ai/zen/go/v1/usage"
        case .glmCN: url = "https://open.bigmodel.cn/api/monitor/usage/quota/limit"
        case .glmGlobal: url = "https://api.z.ai/api/monitor/usage/quota/limit"
        case .devin:
            guard org.range(of: #"^org[-_][A-Za-z0-9_-]+$"#, options: .regularExpression) != nil,
                  !org.contains(where: \.isWhitespace) else { throw QuotaFailure.organization }
            url = plan ? "https://app.devin.ai/api/billing/subscription" : "https://app.devin.ai/api/\(org)/billing/quota/usage"
        }
        var request = URLRequest(url: URL(string: url)!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("Bearer " + bare, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if provider == .devin { request.setValue(org, forHTTPHeaderField: "x-cog-org-id") }
        return request
    }

    static func check(_ code: Int, provider: QuotaProvider, data: Data, retryAfter: String? = nil) throws {
        if (200..<300).contains(code) { return }
        let body = String(decoding: data.prefix(8192), as: UTF8.self).lowercased()
        if provider == .devin, body.contains("no organizations found for auth1 user") { throw QuotaFailure.organization }
        switch code {
        case 401: throw QuotaFailure.credential
        case 402 where provider == .factory: throw QuotaFailure.noPlan
        case 403 where provider == .go && (body.contains("subscription") || body.contains("not subscribed")): throw QuotaFailure.noPlan
        case 403: throw QuotaFailure.forbidden
        case 429:
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            let retry = retryAfter.flatMap { header in
                if let seconds = Double(header), seconds.isFinite, seconds >= 0 { return Date.now.addingTimeInterval(seconds) }
                return formatter.date(from: header)
            }
            throw QuotaFailure.rateLimited(until: retry)
        default: throw QuotaFailure.badStatus(code)
        }
    }

    public static func fetch(_ provider: QuotaProvider, key: String, org: String = "") async throws -> QuotaSnapshot {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoQuotaRedirect(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        func get(_ request: URLRequest) async throws -> Data {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw QuotaFailure.unavailable }
            if provider == .geminiWeb, (300..<400).contains(http.statusCode) { throw QuotaFailure.credential }
            try check(http.statusCode, provider: provider, data: data, retryAfter: http.value(forHTTPHeaderField: "Retry-After"))
            return data
        }
        let payload = try await get(request(provider, key: key, org: org))
        if provider == .factory {
            return try await FactoryQuota.fetch(payload, request: request(provider, key: key, org: ""), get: get)
        }
        var snapshot = try QuotaDecoder.decode(payload, for: provider)
        if provider == .devin, snapshot.plan == nil, !Task.isCancelled,
           let data = try? await get(request(provider, key: key, org: org, plan: true)),
           let row = (try? JSONSerialization.jsonObject(with: data)) as? LogFields {
            snapshot.plan = row.string("slug") ?? row.field("subscription")?.string("slug")
        }
        try Task.checkCancellation()
        return snapshot
    }
}
