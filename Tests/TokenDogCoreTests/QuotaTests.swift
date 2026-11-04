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
        for provider in QuotaProvider.allCases {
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
