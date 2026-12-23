import Foundation
import Testing
@testable import TokenDogCore

struct CodexCreditTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func reading(_ raw: String, _ offset: Double, account: String = "a", unlimited: Bool = false) throws -> CodexLiveQuotaResult {
        let limits: LogFields = [
            "primary": ["usedPercent": 100, "windowDurationMins": 300, "resetsAt": 1_800_004_000],
            "credits": ["balance": raw, "hasCredits": true, "unlimited": unlimited]
        ]
        let result: LogFields = ["accountId": account, "rateLimits": limits, "rateLimitsByLimitId": ["codex": limits]]
        return try CodexLiveQuota.decode(JSONSerialization.data(withJSONObject: ["result": result]), observedAt: start.addingTimeInterval(offset))
    }

    @Test func decimalAndMissingReadingsStaySeparateFromWindows() throws {
        let sample = try reading("123.123456789123456789", 0)
        #expect(sample.credits?.balance == Decimal(string: "123.123456789123456789"))
        #expect(sample.snapshot.windowSamples?.count == 1)
        #expect(sample.snapshot.metrics.count == 1 && sample.windows.count == 1)
        #expect(try reading("0", 0).credits == .remaining(0))
        #expect(try reading("0", 0, unlimited: true).credits == .unlimited)
        for raw in ["", "1.2x", "NaN", "-2"] { #expect(try reading(raw, 0).credits == nil) }
    }

    @Test func historySeparatesAccountsTopUpsGapsAndResets() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SubscriptionWindowArchive(directory: dir)
        func save(_ value: String, _ seconds: Double, _ account: String = "a") async throws -> CodexCreditHistory {
            try await store.creditHistory(root: "root", reading: reading(value, seconds, account: account))
        }
        let first = try await save("100.000001", 0)
        #expect(first.exhaustion == nil && first.points.first?.change == nil)
        let second = try await save("99.000001", 1200)
        #expect(second.exhaustion == nil)
        _ = try await save("102.000001", 2400)
        let history = try await save("100.000001", 3600)
        #expect(history.spent(since: start, through: start.addingTimeInterval(3600)) == 3)
        #expect(history.spent(since: start.addingTimeInterval(1800), through: start.addingTimeInterval(3600)) == 2)
        #expect(history.exhaustion == start.addingTimeInterval(123600.0012))
        #expect(history.exclusions.count == 2)
        let refreshed = try await save("98", 4200)
        #expect(refreshed.exclusions.last?.end == start.addingTimeInterval(4000))
        let other = try await save("1", 4500, "b")
        #expect(other.points.count == 1 && other.points[0].change == nil)
        let back = try await save("50", 4700)
        #expect(back.points.last?.change == nil && back.exhaustion == nil)
        _ = try await save("invalid", 4800)
        let after = try await save("40", 4900)
        #expect(after.points.last?.change == nil)
        let reopened = SubscriptionWindowArchive(directory: dir)
        let persisted = try await reopened.creditHistory(root: "root", reading: reading("40", 4900))
        #expect(persisted == after)
        #expect(try await reopened.creditHistory(root: "other").exclusions.isEmpty)
        #expect(try await reopened.records(scopes: ["root"]).isEmpty)
    }

    @Test func windowAndBillingExcludeCreditsButLedgerPreservesUsage() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let ledger = try UsageLedger(url: dir.appending(path: "ledger.sqlite"))
        let file = dir.appending(path: "rollout-example.jsonl")
        let input = """
        {"type":"session_meta","payload":{"id":"s","model_provider":"openai"}}
        {"type":"token_usage_record","timestamp":"2027-01-15T08:01:00Z","payload":{"response_id":"a","model":"gpt-4o","usage":{"input_tokens":100,"output_tokens":20}}}
        {"type":"event_msg","timestamp":"2027-01-15T08:01:00Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":100,"output_tokens":20}},"rate_limits":{"primary":{"used_percent":100},"credits":{"balance":"9.7"}}}}
        """
        try Data(input.utf8).write(to: file)
        let local = try LogReaders.read(file, source: .codex)
        #expect(local.count == 1 && local.first?.billingChannelCode == "codex_credits")
        let rows = [10, 1800, 3600, 5000, 7200, 7400].map { seconds in
            UsageEvent(id: String(seconds), source: .codex, sessionID: "s", model: "gpt-4o", provider: "openai",
                       timestamp: start.addingTimeInterval(Double(seconds)), input: 10, output: 0, cacheRead: 0)
        }
        try ledger.upsert(local + rows)
        #expect(try ledger.events().contains { $0.billingChannelCode == "codex_credits" })
        #expect(try ledger.totals().tokens == 180)
        let periods = [DateInterval(start: start, duration: 10800), DateInterval(start: start, duration: 3600)]
        let all = try ledger.subscriptionUsage(plan: .chatGPT, pool: .plan, intervals: periods)
        #expect(all[0].primary.tokens == 60)
        let gaps = [DateInterval(start: start.addingTimeInterval(1800), duration: 5400)]
        let filtered = try ledger.subscriptionUsage(plan: .chatGPT, pool: .plan, intervals: periods, creditExclusions: gaps)
        #expect(filtered.map { $0.primary.tokens } == [30, 10])
        #expect(filtered[0].primary.usd == all[0].primary.usd.map { $0 / 2 })
        #expect(filtered[0].models.values.first?.tokens == 30)
    }
}
