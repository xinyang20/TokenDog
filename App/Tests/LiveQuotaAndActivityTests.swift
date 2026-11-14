import Foundation
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class LiveQuotaAndActivityTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func codex(_ key: String, percent: Double, at date: Date) -> CodexLiveQuotaResult {
        let window = CodexQuotaWindow(limitID: key, label: key, slot: "primary", usedPercent: percent,
            windowMinutes: 300, resetsAt: date.addingTimeInterval(3600), observedAt: date, provider: "openai")
        let sample = SubscriptionWindowSample.codex(window, scope: "")!
        return .init(windows: [window], snapshot: QuotaSnapshot(observedAt: date,
            metrics: [QuotaMetric(key, percent, "%", window.resetsAt)], windowSamples: [sample]))
    }

    func testOfficialCodexReplacementEmptyFallbackAndExpiredPercent() {
        let center = QuotaCenter(demoState: .empty)
        center.activateCodexRoot(URL(fileURLWithPath: "/test-profile"))
        let older = codex("discontinued", percent: 71, at: now.addingTimeInterval(-300))
        let fresh = codex("general", percent: 0, at: now)
        center.updateLocalPacket(.init(observedAt: now, windows: older.windows))
        XCTAssertEqual(center.favoriteLines(at: now, forMenu: true).first?.menuReadingSource, "本地会话日志")
        center.acceptCodex(older)
        center.acceptCodex(fresh)
        XCTAssertEqual(center.favoriteLines(at: now, forMenu: true).first?.menuReadingSource, "Codex app-server")
        XCTAssertEqual(center.lines(for: "codex", now: now).map(\.id), ["general/primary"])
        XCTAssertEqual(center.lines(for: "codex", now: now).first?.usedPercent, 0)
        XCTAssertTrue(center.windowHistory.contains { $0.windowKey == "discontinued/primary" && !center.isCurrentObservation($0) })
        center.rejectDesktop("codex", error: CodexRPCFailure.timedOut)
        XCTAssertEqual(center.displayedSnapshot("codex")?.observedAt, now)
        XCTAssertTrue(center.favorites.first?.label.contains("保留旧值") == true)
        let expired = center.lines(for: "codex", now: now.addingTimeInterval(3600))
        XCTAssertNil(expired.first?.usedPercent)
        XCTAssertEqual(expired.first?.value, "已重置，等待新数据")
        center.acceptCodex(.init(windows: [], snapshot: .init(observedAt: now.addingTimeInterval(1), metrics: [])))
        XCTAssertTrue(center.lines(for: "codex", now: now).isEmpty)
        XCTAssertNil(center.desktopProblems["codex"])
        center.activateCodexRoot(URL(fileURLWithPath: "/different-profile"))
        XCTAssertTrue(center.lines(for: "codex", now: now).isEmpty)
    }

    func testSnapshotsAcrossProvidersReplaceWholeCollectionsAndSeparateHistoricalIntervals() throws {
        let center = QuotaCenter(demoState: .empty)
        let end = now.addingTimeInterval(30)
        for key in ["go","devin","glmCN","glmGlobal","deepSeek","cursor"] {
            let first = QuotaSnapshot(observedAt: now, metrics: [QuotaMetric("window-A", 71, "%", end), QuotaMetric("balance", 8, "USD")])
            let last = QuotaSnapshot(observedAt: now.addingTimeInterval(1), metrics: [QuotaMetric("current", 0, "%", end)])
            try center.keep(first, key: key)
            try center.keep(last, key: key)
            XCTAssertEqual(center.lines(for:key, now:now).map(\.label), ["current"])
            XCTAssertEqual(center.lines(for:key, now:now).first?.usedPercent, 0)
            XCTAssertNil(center.lines(for:key, now:end).first?.usedPercent)
            try center.keep(.init(observedAt:now.addingTimeInterval(2),metrics:[]),key:key)
            XCTAssertTrue(center.lines(for:key, now:now).isEmpty)
        }
    }

    func testClaudeReadingKeepsAccountScopeCachedSourceAndRetainedValue() throws {
        let center = QuotaCenter(demoState: .empty)
        func reading(_ percent: Double, at date: Date, scope: String, cached: Bool = false, warning: ClaudeQuotaIssue? = nil) -> ClaudeQuotaReading {
            let reset = now.addingTimeInterval(3600)
            let window = SubscriptionWindowSample(plan: .claude, pool: .plan, scope: "", windowKey: "five_hour", label: "5 小时",
                cycle: .fiveHours, observedAt: date, resetsAt: reset, durationMinutes: 300, percentUsed: percent)
            let snap = QuotaSnapshot(observedAt: date, metrics: [QuotaMetric("5 小时", percent, "%", reset)], plan: "Claude Pro", windowSamples: [window])
            return ClaudeQuotaReading(snapshot: snap, scope: scope, fromClaudeCodeCache: cached, warning: warning)
        }
        XCTAssertTrue(QuotaCenter.providerKeys.contains("claude"))
        XCTAssertFalse(center.desktopEnabled.contains("claude"))
        XCTAssertTrue(center.desktopEnabled.isSuperset(of: ["codex", "cursor"]))
        let off = QuotaCardPresentation(key: "claude", lines: [], snapshot: nil, refreshing: false, failed: nil,
                                        connected: false, configured: false, minutes: 5, now: now)
        XCTAssertEqual(off.label, "未启用")
        XCTAssertTrue(SourceBrandMark.installedImage(for: .claude) === AnthropicMark.image)
        XCTAssertEqual(MenuQuotaID(provider: "claude", scope: "s", kind: .window, key: []).tool, .claude)
        try center.acceptClaude(reading(40, at: now, scope: "scope-a"))
        XCTAssertEqual(center.lines(for: "claude", now: now).map(\.value), ["40%"])
        XCTAssertEqual(center.currentSource("claude"), "Claude 官方读数")
        XCTAssertEqual(center.menuQuotaScope(for: "claude"), "scope-a")
        XCTAssertTrue(center.windowHistory.contains { $0.scope == "scope-a" && $0.plan == .claude && center.isCurrentObservation($0) })
        center.rejectDesktop("claude", error: ClaudeQuotaFailure(issue: .network, scope: "scope-a"))
        XCTAssertEqual(center.displayedSnapshot("claude")?.observedAt, now)
        XCTAssertEqual(center.displayedIssue("claude")?.label, ClaudeQuotaIssue.network.label)
        // An older copy from Claude Code does not replace a newer official reading.
        try center.acceptClaude(reading(10, at: now.addingTimeInterval(-600), scope: "scope-a", cached: true, warning: .expired))
        XCTAssertEqual(center.lines(for: "claude", now: now).map(\.value), ["40%"])
        XCTAssertEqual(center.currentSource("claude"), "Claude 官方读数")
        XCTAssertEqual(center.displayedIssue("claude")?.label, ClaudeQuotaIssue.expired.label)
        center.rejectDesktop("claude", error: ClaudeQuotaFailure(issue: .expired, scope: "scope-b"))
        XCTAssertTrue(center.lines(for: "claude", now: now).isEmpty)
        try center.acceptClaude(reading(55, at: now.addingTimeInterval(60), scope: "scope-b", cached: true))
        XCTAssertEqual(center.currentSource("claude"), "Claude Code 缓存读数")
        XCTAssertNil(center.displayedIssue("claude"))
        XCTAssertEqual(center.lines(for: "claude", now: now).map(\.value), ["55%"])
    }

    func testCursorRetainsOnlyConfirmedSameAccountAndManualBackupIsIndependent() throws {
        let center = QuotaCenter(demoState: .empty)
        try center.keep(QuotaSnapshot(observedAt: now, metrics: [QuotaMetric("manual", 29, "%")]), key: "cursor")
        let shared = SubscriptionWindowSample(plan: .xSubscription, pool: .shared, scope: "", windowKey: "shared",
            label:"共享周池",cycle:.weekly,observedAt:now,resetsAt:now.addingTimeInterval(86400),percentUsed:63)
        let snap = QuotaSnapshot(observedAt:now,metrics:[QuotaMetric("共享周池",63,"%")],plan:"The X Subscription",windowSamples:[shared])
        try center.acceptCursor(.init(snapshot:snap,scope:"scope-a",warnings:[],notices:[]))
        XCTAssertEqual(center.lines(for:"cursor",now:now).map(\.value),["63%"])
        XCTAssertTrue(center.windowHistory.contains { $0.scope == "scope-a" && $0.latest.origin == .provider })
        center.rejectDesktop("cursor",error: CursorQuotaFailure(issue:.network,scope:"scope-a"))
        XCTAssertEqual(center.displayedSnapshot("cursor")?.observedAt,now)
        let previous = try XCTUnwrap(center.windowHistory.first { $0.scope == "scope-a" })
        center.rejectDesktop("cursor", error: CursorQuotaFailure(issue: .accessDenied))
        XCTAssertEqual(center.displayedSnapshot("cursor")?.observedAt, now)
        XCTAssertEqual(center.displayedIssue("cursor")?.label, CursorQuotaIssue.accessDenied.label)
        XCTAssertFalse(center.isCurrentObservation(previous))
        XCTAssertFalse(center.windowHistory.contains { $0.scope == "scope-a" })
        center.rejectDesktop("cursor", error: CursorQuotaFailure(issue: .network, scope: "scope-a"))
        XCTAssertTrue(center.windowHistory.contains { $0.scope == "scope-a" && center.isCurrentObservation($0) })
        center.rejectDesktop("cursor",error: CursorQuotaFailure(issue:.network,scope:"scope-b"))
        XCTAssertTrue(center.lines(for:"cursor",now:now).isEmpty)
        XCTAssertFalse(center.windowHistory.contains { $0.scope == "scope-a" })
        center.showsManualCursor = true
        XCTAssertEqual(center.lines(for:"cursor",now:now).map(\.label),["manual"])
        center.showsManualCursor = false
        let empty = QuotaSnapshot(observedAt: now.addingTimeInterval(20), metrics: [], windowSamples: [])
        try center.acceptCursor(.init(snapshot: empty, scope: "scope-a"))
        center.rejectDesktop("cursor", error: CursorQuotaFailure(issue: .network, scope: "scope-a"))
        XCTAssertTrue(center.lines(for: "cursor", now: now.addingTimeInterval(25)).isEmpty)
        XCTAssertEqual(center.displayedSnapshot("cursor")?.observedAt, empty.observedAt)
    }

    func testRunningProcessTaskEndAndTimedRecordsAreDistinct() {
        func view(_ phase: HarnessActivity.Phase, age: Double, measured: Double? = nil, active: Bool = true) -> HarnessMonitor.Display {
            let sample = HarnessActivity(source: .codex, sessionID: "test", observedAt: now.addingTimeInterval(-age), phase:phase, speed: measured)
            return HarnessMonitor.resolve(samples:[sample],running:active ? [.codex] : [],at:now)
        }
        XCTAssertEqual(view(.running,age:1).compactValue,"运行中")
        XCTAssertEqual(view(.request,age:1,measured:42).compactValue,"42 tok/s")
        XCTAssertEqual(view(.request,age:1).compactValue,"有活动")
        XCTAssertEqual(view(.ended,age:1).compactValue,"已打开")
        XCTAssertEqual(view(.request,age:45,measured:42,active:false),.idle)
        XCTAssertEqual(view(.running,age:120).compactValue,"等待更新")
        XCTAssertEqual(view(.running,age:120,active:false),.idle)
    }

    func testCurrentProviderWindowWithoutStartAndLaterRemoval() throws {
        let center = QuotaCenter(demoState: .empty)
        let snap = QuotaSnapshot(observedAt: now, metrics: [QuotaMetric("本月", 42, "%", now.addingTimeInterval(86400))])
        try center.keep(snap, key: "go")
        let record = try XCTUnwrap(center.windowHistory.first)
        XCTAssertEqual(record.start, now)
        XCTAssertTrue(center.isCurrentObservation(record))
        XCTAssertEqual(WindowTimeFilter.classify(record, now: now.addingTimeInterval(86400)), .history)
        try center.keep(.init(observedAt: now.addingTimeInterval(10), metrics: []), key: "go")
        XCTAssertFalse(center.isCurrentObservation(record))
    }

    func testIdenticallyNamedPoolsPreserveEachAbsoluteCap() throws {
        let center = QuotaCenter(demoState: .empty)
        let measures = [("tokens", "token", 100.0), ("calls", "次", 10.0)]
        let samples = measures.map { key, unit, cap in
            SubscriptionWindowSample(plan: .glmDomestic, pool: .plan, scope: "", windowKey: key, label: "本周",
                cycle: .weekly, observedAt: now, percentUsed: 20, cap: cap, unit: unit)
        }
        let metrics = samples.map { _ in QuotaMetric("本周", 20, "%") }
        try center.keep(.init(observedAt: now, metrics: metrics, windowSamples: samples), key: "glmCN")
        let rows = center.lines(for: "glmCN", now: now)
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows[0].value.contains("100 token") && rows[1].value.contains("10 次"))
    }

    func testUndatedHistoryAndSignedOutCodexAreIsolated() throws {
        let center = QuotaCenter(demoState: .empty)
        for second in [0.0, 10.0] {
            try center.keep(.init(observedAt: now.addingTimeInterval(second), metrics: [QuotaMetric("本周", 25, "%")]), key: "go")
        }
        let go = center.windowHistory.filter { $0.plan == .openCodeGo }
        XCTAssertEqual(go.count, 2)
        XCTAssertEqual(go.filter(center.isCurrentObservation).map(\.latest.observedAt), [now.addingTimeInterval(10)])
        center.activateCodexRoot(URL(fileURLWithPath: "/test-profile"))
        center.acceptCodex(codex("quarter", percent: 80, at: now))
        let previous = try XCTUnwrap(center.windowHistory.first { $0.plan == .chatGPT })
        center.rejectDesktop("codex", error: CodexRPCFailure.notLoggedIn)
        center.acceptCodex(codex("quarter", percent: 20, at: now.addingTimeInterval(20)))
        XCTAssertTrue(center.windowHistory.contains { $0.scope == previous.scope && $0.observationCount == 2 })
    }
}
