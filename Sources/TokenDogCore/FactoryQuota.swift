import Foundation

enum FactoryQuota {
    static func fetch(_ payload: Data, request: URLRequest, get: (URLRequest) async throws -> Data) async throws -> QuotaSnapshot {
        func object(_ data: Data) throws -> LogFields {
            guard let value = try? JSONSerialization.jsonObject(with: data) as? LogFields else { throw QuotaFailure.invalidFormat }
            return value
        }
        func read(_ path: String) async throws -> LogFields {
            var next = request
            next.url = URL(string: "https://api.factory.ai" + path)
            return try object(await get(next))
        }

        let limits = try object(payload)
        if limits.field("limits")?.field("standard") == nil, limits["hasActiveSubscription"] as? Bool == false { throw QuotaFailure.noPlan }
        let data: LogFields
        if let mode = limits["usesTokenRateLimitsBilling"] as? NSNumber, CFGetTypeID(mode) == CFBooleanGetTypeID() {
            data = mode.boolValue ? limits : try await read("/api/organization/subscription/usage?useCache=true")
        } else if limits["limits"] == nil && limits["usesTokenRateLimitsBilling"] == nil && limits["extraUsageBalanceCents"] != nil {
            data = try await read("/api/organization/subscription/usage?useCache=true")
        } else { throw QuotaFailure.invalidFormat }
        var result = try snapshot(data, at: .now)
        let identity = try await read("/api/app/auth/me")
        let org = identity.field("organization")
        let subscription = org?.field("subscription")
        result.plan = subscription?.field("orbSubscription")?.field("plan")?.string("name") ?? subscription?.string("factoryTier")
        if let orgID = org?.string("id"), let userID = identity.field("userProfile")?.string("id") ?? identity.field("userProfile")?.field("workosUser")?.string("id") {
            result.factoryIdentity = [orgID, userID]
        }
        return result
    }

    static func snapshot(_ body: LogFields, at time: Date) throws -> QuotaSnapshot {
        var samples: [SubscriptionWindowSample] = []
        var metrics: [QuotaMetric] = []
        func valid(_ value: Any?) -> Double? { QuotaDecoder.number(value).flatMap { $0 >= 0 ? $0 : nil } }
        if let limits = body.field("limits"), body["usesTokenRateLimitsBilling"] as? Bool == true {
            guard limits.field("standard") != nil else { throw QuotaFailure.invalidFormat }
            let windows: [(String, String, SubscriptionCycle, Int)] = [
                ("fiveHour", "5 小时", .fiveHours, 300), ("weekly", "7 天", .weekly, 10080), ("monthly", "30 天", .monthly, 43200)
            ]
            for (key, pool, title) in [("standard", SubscriptionPool.factoryStandard, "Standard"), ("core", .factoryCore, "Droid Core")] {
                guard let group = limits.field(key) else { continue }
                for (name, label, cycle, minutes) in windows {
                    guard let row = group.field(name) else { continue }
                    let percent = valid(row["usedPercent"]).flatMap { $0 <= 100 ? $0 : nil }
                    let reset = QuotaDecoder.reset(row["windowEnd"]) ?? valid(row["secondsRemaining"]).map { time.addingTimeInterval($0) }
                    samples.append(.init(plan: .factory, pool: pool, scope: "", windowKey: name, label: title + " · " + label,
                                         cycle: cycle, observedAt: time, resetsAt: reset, durationMinutes: minutes, percentUsed: percent))
                }
            }
            if let balance = valid(body["extraUsageBalanceCents"]) { metrics.append(.init("Extra Usage 余额", balance / 100, "USD")) }
        } else if let usage = body.field("usage") {
            for (key, pool, title) in [("standard", SubscriptionPool.factoryStandard, "Standard"), ("premium", .factoryPremium, "Premium")] {
                guard let row = usage.field(key) else { continue }
                let used = valid(row["userTokens"])
                let cap = valid(row["totalAllowance"]).flatMap { $0 <= 1e12 ? $0 : nil }
                var percent: Double?
                if let used, let cap, cap > 0 { percent = 100 * used / cap }
                else if let raw = row.string("usedRatio"), raw.hasSuffix("%") {
                    percent = valid(String(raw.dropLast()).trimmingCharacters(in: .whitespaces))
                } else if valid(row["usedRatio"]) == 0 { percent = 0 }
                guard used != nil || cap != nil || percent != nil else { continue }
                samples.append(.init(plan: .factory, pool: pool, scope: "", windowKey: "billing", label: title + " · 账期",
                    cycle: .reported, observedAt: time, startsAt: QuotaDecoder.reset(usage["startDate"]),
                    resetsAt: QuotaDecoder.reset(usage["endDate"]), percentUsed: percent, cap: cap, used: used, unit: "账期计量单位"))
            }
        } else { throw QuotaFailure.invalidFormat }
        metrics = samples.compactMap { s in s.percentUsed.map { QuotaMetric(s.label, $0, "%", s.resetsAt) } } + metrics
        guard !metrics.isEmpty || !samples.isEmpty else { throw QuotaFailure.unavailable }
        return .init(observedAt: time, metrics: metrics, windowSamples: samples)
    }
}
