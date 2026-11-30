import Foundation
import Testing
@testable import TokenDogCore

@Suite("额度来源与错误口径")
struct QuotaTests {
    @Test func goCurrentWindowsOnly() throws {
        let json = #"{"usage":{"rolling":{"percent":0,"resetsAt":"2026-11-04T12:00:00Z"},"monthly":{"percent":40}}}"#
        let s = try QuotaDecoder.decode(Data(json.utf8), for: .go)
        #expect(s.metrics.map(\.value) == [0, 40])
        #expect(s.metrics[0].reset != nil)
        #expect(throws: QuotaFailure.self) { try QuotaDecoder.decode(Data(#"{"rollingUsage":10}"#.utf8), for: .go) }
        #expect(QuotaDecoder.reset("1970-01-01T00:00:00Z") == nil && QuotaDecoder.reset("0") == nil)
        #expect(QuotaDecoder.reset("2026-12-01T00:00:00Z") != nil)
        #expect(throws: QuotaFailure.self) { try QuotaDecoder.decode(Data(#"{"usage":{"weekly":{"percent":null}}}"#.utf8), for: .go) }
    }

    @Test func devinWindowFlagsAndBalance() throws {
        let json = #"{"daily_percentage":0.24,"weekly_percentage":1,"overage_balance_cents":7087,"hide_daily_quota":true}"#
        let metric = try QuotaDecoder.decode(Data(json.utf8), for: .devin).metrics
        #expect(metric.map(\.label) == ["本周", "额外余额"])
        #expect(metric.map(\.value) == [1, 70.87])
        let direct = try QuotaDecoder.decode(Data(#"{"daily_percentage":0.24,"overage_balance":0}"#.utf8), for: .devin)
        #expect(direct.metrics.map(\.value) == [24, 0])
    }

    @Test func devinDiscoversReportedWindowsWithoutInventingMetersOrCaps() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let json = """
        {"hide_daily_quota":true,"hide_weekly_quota":true,"monthly_percentage":0.42,
         "monthly_reset_at":1801000000,"burst_percentage":0,"burst_quota_name":"本周",
         "burst_window_minutes":90,"burst_start_at":1799995000,"burst_reset_at":1800000400,
         "preview_percentage":32,"hide_preview_quota":true,"discount_percentage":66}
        """
        let snapshot = try QuotaDecoder.decode(Data(json.utf8), for: .devin, at: now)
        let samples = SubscriptionWindowSample.sourceSamples(snapshot, provider: "devin", scope: "synthetic")
        #expect(samples.map(\.windowKey) == ["monthly", "burst"])
        #expect(samples.map(\.label) == ["本月", "本周"] && samples.map(\.percentUsed) == [42, 0])
        #expect(samples.map(\.cycle) == [.monthly, .reported] && samples.last?.durationMinutes == 90)
        #expect(samples.first?.resetsAt?.timeIntervalSince1970 == 1_801_000_000)
        #expect(samples.allSatisfy { $0.resolvedCap == nil && $0.origin == .provider })
        let hidden = #"{"has_quota_allocation":false,"monthly_percentage":70,"overage_balance_cents":100}"#
        let disabled = try QuotaDecoder.decode(Data(hidden.utf8), for: .devin)
        #expect(disabled.windowSamples?.isEmpty == true && disabled.metrics.map(\.label) == ["额外余额"])
        #expect(throws: QuotaFailure.self) {
            try QuotaDecoder.decode(Data(#"{"hide_daily_quota":true,"hide_weekly_quota":true,"monthly_percentage":"bad"}"#.utf8), for: .devin)
        }
        let legacy = QuotaSnapshot(observedAt: now, metrics: [.init("本日", 12, "%"), .init("本周", 4, "%")])
        let oldKeys = SubscriptionWindowSample.sourceSamples(legacy, provider: "devin", scope: "synthetic").map(\.windowKey)
        let ordinary = try QuotaDecoder.decode(Data(#"{"daily_percentage":12,"weekly_percentage":4}"#.utf8), for: .devin)
        #expect(oldKeys == ["daily", "weekly"] && ordinary.windowSamples?.map(\.windowKey) == oldKeys)
    }

    @Test func goUsesReportedDurationWhenTheRollingWindowChanges() throws {
        let json = #"{"usage":{"rolling":{"percent":17,"resetsAt":1800000000,"windowMinutes":90},"trial":{"name":"5 小时","percent":21,"windowMinutes":1440}}}"#
        let snapshot = try QuotaDecoder.decode(Data(json.utf8), for: .go)
        let samples = SubscriptionWindowSample.sourceSamples(snapshot, provider: "go", scope: "synthetic")
        #expect(samples.map(\.windowKey) == ["rolling", "trial"])
        #expect(samples.map(\.label) == ["90 分钟", "5 小时"] && samples.map(\.cycle) == [.reported, .daily])
        #expect(samples.map(\.durationMinutes) == [90, 1440])
        let ordinary = try QuotaDecoder.decode(Data(#"{"usage":{"rolling":{"percent":0}}}"#.utf8), for: .go)
        #expect(ordinary.windowSamples?.first?.windowKey == "fiveHours")
        let bounded = #"{"usage":{"rolling":{"percent":5,"startsAt":1800000000,"resetsAt":1800007200},"weekly":{"percent":10,"windowMinutes":20160},"monthly":{"percent":9,"windowMinutes":43200}}}"#
        let bounds = try QuotaDecoder.decode(Data(bounded.utf8), for: .go)
        #expect(bounds.metrics.map(\.label) == ["120 分钟", "20160 分钟", "本月"])
        #expect(bounds.windowSamples?.map(\.cycle) == [.reported, .reported, .monthly])
    }

    @Test func glmWindowsAndDeepSeekBalancesAreIndependent() throws {
        let glm = #"{"data":{"level":"pro","limits":[{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":85},{"type":"TOKENS_LIMIT","unit":6,"number":1,"percentage":31},{"type":"TIME_LIMIT","percentage":9}]}}"#
        let g = try QuotaDecoder.decode(Data(glm.utf8), for: .glmCN)
        #expect(g.plan == "pro")
        #expect(g.metrics.map(\.label) == ["5 小时", "本周", "MCP 次数"])
        let deepseek = #"{"is_available":false,"balance_infos":[{"currency":"CNY","total_balance":"10","granted_balance":"3","topped_up_balance":"7"}]}"#
        let d = try QuotaDecoder.decode(Data(deepseek.utf8), for: .deepSeek)
        #expect(d.available == false)
        #expect(d.metrics.map(\.value) == [10, 3, 7])
    }

    @Test func glmMetersOfTheSameDurationRemainDistinct() throws {
        let json = #"{"data":{"limits":[{"type":"CREDIT_LIMIT","unit":3,"number":5,"model":"alpha","usage":2000,"currentValue":200,"percentage":10,"nextResetTime":1800000000},{"type":"CREDIT_LIMIT","unit":3,"number":5,"model":"beta","usage":4000,"percentage":40},{"type":"TOKENS_LIMIT","unit":3,"number":5,"percentage":30},{"type":"TIME_LIMIT","unit":5,"number":1,"usage":100,"currentValue":7,"percentage":7}]}}"#
        let snap = try QuotaDecoder.decode(Data(json.utf8), for: .glmCN)
        let samples = SubscriptionWindowSample.sourceSamples(snap, provider: "glmCN", scope: "test")
        #expect(samples.count == 4 && Set(samples.map(\.windowKey)).count == 4)
        #expect(snap.metrics.first?.reset?.timeIntervalSince1970 == 1800000000)
        #expect(samples.first?.unit == "积分" && samples.first?.cap == 2000)
        #expect(samples.last?.cycle == .monthly && samples.last?.durationMinutes == nil)
        #expect(samples.last?.used == 7 && samples.last?.unit == "次")
    }

    @Test func credentialHostsAndFailureClasses() throws {
        // Gemini Apps has a separate fixed-query Cookie contract in GoogleUsageTests.
        for provider in QuotaProvider.allCases where provider != .geminiWeb {
            let request = try QuotaClient.request(provider, key: "Bearer example", org: "org_example")
            #expect(request.httpMethod == "GET")
            #expect(request.url?.scheme == "https")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer example")
            #expect(request.value(forHTTPHeaderField: "x-cog-org-id") == (provider == .devin ? "org_example" : nil))
            #expect(request.url?.query == nil)
        }
        #expect(throws: QuotaFailure.self) { try QuotaClient.request(.devin, key: "a", org: "org_a/../other") }
        #expect(throws: QuotaFailure.self) { try QuotaClient.request(.go, key: "a\r\nb", org: "") }
        for (code, message, expected) in [(401, "", "凭据无效或已过期"), (403, "", "账户无权读取此项"),
                                         (403, "no subscription", "当前账户没有此订阅"), (429, "", "服务商限流，请稍后刷新")] {
            do {
                try QuotaClient.check(code, provider: .go, data: Data(message.utf8))
                Issue.record("意外接受 \(code)")
            } catch let error as QuotaFailure { #expect(error.errorDescription == expected) }
        }
    }
}
