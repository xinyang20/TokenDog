import Foundation

enum GoogleQuota {
    static func cookie(_ input: String) throws -> String {
        guard input.utf8.count <= 32_768, input.unicodeScalars.allSatisfy({ (32...126).contains($0.value) }) else {
            throw QuotaFailure.credential
        }
        var value = input.trimmingCharacters(in: .whitespaces)
        if value.lowercased().hasPrefix("cookie:") {
            value = String(value.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        }
        let pairs = value.components(separatedBy: ";")
        for pair in pairs {
            let parts = pair.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[0].range(of: #"^[A-Za-z0-9_.$-]+$"#, options: .regularExpression) != nil,
                  !parts[1].contains(" ") else { throw QuotaFailure.credential }
        }
        return value
    }

    static func request(cookie: String) -> URLRequest {
        var address = URLComponents()
        address.scheme = "https"
        address.host = "gemini.google.com"
        address.path = "/_/BardChatUi/graphql/schemas/GEMINI_WEB_GRAPHQL/executeQuery"
        address.queryItems = [
            .init(name: "query_signature", value: "2/dWbCvkVB0X16r9NPnxifeOAAqdCqMf0xeWvau9yPy7g="),
            .init(name: "variables", value: #"{"g1Request":{"entrypoints":["GEMINI_USAGE_SETTINGS_UPGRADE_BANNER"]},"workspaceRequest":{"recommendationsForSurfaceRequests":[]}}"#)
        ]
        var request = URLRequest(url: address.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue(cookie, forHTTPHeaderField: "Cookie")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://gemini.google.com/usage", forHTTPHeaderField: "Referer")
        return request
    }

    static func gemini(_ data: Data, at time: Date) throws -> QuotaSnapshot {
        guard data.count <= 2_097_152, var text = String(data: data, encoding: .utf8) else { throw QuotaFailure.invalidFormat }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("<") { throw QuotaFailure.credential }
        if text.hasPrefix(")]}'") { text.removeFirst(4) }
        guard let batch = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [LogFields],
              let envelope = batch.compactMap({ $0.field("data") }).first(where: { $0["viewer"] != nil }) else {
            throw QuotaFailure.invalidFormat
        }
        if envelope["viewer"] is NSNull { throw QuotaFailure.credential }
        guard let usage = envelope.field("viewer")?.field("rpcs")?.field("getUsageInfo"),
              let pools = usage["pools"] as? [LogFields] else { throw QuotaFailure.invalidFormat }
        var windows = [SubscriptionWindowSample]()
        for (type, label, cycle, minutes) in [("GXU_FIVE_HOURLY", "5 小时", SubscriptionCycle.fiveHours, 300),
                                               ("GXU_WEEKLY", "每周", .weekly, 10080)] {
            let matches = pools.filter { $0.string("poolType") == type }
            guard matches.count == 1, let pool = matches.first,
                  let fraction = QuotaDecoder.number(pool["percentageUsed"]), (0...1).contains(fraction) else { continue }
            windows.append(.init(plan: .googleAI, pool: .plan, scope: "", windowKey: type, label: label, cycle: cycle,
                                 observedAt: time, resetsAt: QuotaDecoder.reset(pool.field("gxu")?["windowRefreshesAt"]),
                                 durationMinutes: minutes, percentUsed: fraction * 100))
        }
        guard !windows.isEmpty else { throw QuotaFailure.unavailable }
        return snapshot(windows, time: time, plan: usage.string("subscriptionTier") == "TIER1" ? "Google AI Pro" : nil)
    }

    static func snapshot(_ windows: [SubscriptionWindowSample], time: Date, plan: String? = nil) -> QuotaSnapshot {
        let metrics = windows.compactMap { window in
            window.percentUsed.map { QuotaMetric(window.label, $0, "%", window.resetsAt) }
        }
        return QuotaSnapshot(observedAt: time, metrics: metrics, plan: plan, windowSamples: windows)
    }
}
