import Foundation
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class SubscriptionWindowStorageTests: XCTestCase {
    private func temporaryFolder() throws -> URL {
        let parent = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes:[.posixPermissions:0o700])
        return parent
    }

    private func waitUntil(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by:.seconds(5))
        while !ready(), ContinuousClock.now < deadline { try await Task.sleep(for:.milliseconds(10)) }
        XCTAssertTrue(ready(), "窗口历史状态更新超时")
    }

    func testFailedManualWritesNeverPublishSavedStateAndCanBeRetried() async throws {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at:dir) }
        let blocked = dir.appending(path:"quota")
        try Data().write(to:blocked)
        let center = QuotaCenter(demoState:.empty, historyDirectory:blocked)
        let at = Date(timeIntervalSince1970:1_780_000_000), reset = at.addingTimeInterval(3600)
        let manual = SubscriptionWindowSample(plan:.openCodeGo, pool:.plan, scope:"", windowKey:"manual",
            label:"官网本周", cycle:.weekly, observedAt:at, resetsAt:reset, cap:120, unit:"请求")
        let cursor = SubscriptionWindowSample(plan:.xSubscription, pool:.shared, scope:"", windowKey:"shared",
            label:"共享周池", cycle:.weekly, observedAt:at, resetsAt:reset, percentUsed:12)
        let snap = QuotaSnapshot(observedAt:at, metrics:[QuotaMetric("共享周池",12,"%",reset)], plan:"The X Subscription")
        do { try await center.keepVisibleWindow(manual); XCTFail("数据库不可写时不能报告保存成功") } catch { }
        do { try await center.keepCursor(snap,windowSamples:[cursor]); XCTFail("数据库不可写时不能报告保存成功") } catch { }
        XCTAssertNil(center.snapshots["cursor"])
        XCTAssertTrue(center.windowHistory.isEmpty)
        try FileManager.default.removeItem(at:blocked)
        center.loadWindowHistory()
        try await center.keepVisibleWindow(manual)
        try await center.keepCursor(snap,windowSamples:[cursor])
        try await waitUntil { center.windowHistory.count == 2 && !center.historyLoading }
        XCTAssertEqual(center.snapshots["cursor"]?.plan, "The X Subscription")
        let selected = Set(center.windowHistory.map(\.scope))
        XCTAssertEqual(selected.count, 2)
        let reopened = SubscriptionWindowArchive(directory:blocked)
        let saved = try await reopened.records(scopes:selected)
        XCTAssertEqual(saved.count, 2)
        XCTAssertTrue(saved.allSatisfy { $0.observationCount == 1 && $0.first.origin == .manual })
    }

    func testFailedQueuedWritesRetryEvenWhenLegacyFileIsAbsent() async throws {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at:dir) }
        let blocked = dir.appending(path:"subscription-history.sqlite")
        try FileManager.default.createDirectory(at:blocked,withIntermediateDirectories:false)
        let center = QuotaCenter(demoState:.empty,historyDirectory:dir)
        let at = Date(timeIntervalSince1970:1_780_000_000)
        try center.keep(.init(observedAt:at,metrics:[QuotaMetric("5 小时",33,"%",at.addingTimeInterval(600))]),key:"go")
        try await waitUntil { center.historyError != nil }
        let entries = try FileManager.default.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)
        let legacy = try XCTUnwrap(entries.first(where: { $0.pathExtension == "jsonl" }))
        try FileManager.default.removeItem(at:legacy)
        try FileManager.default.removeItem(at:blocked)
        center.loadWindowHistory()
        try await waitUntil { center.windowHistory.first?.latest.percentUsed == 33 && center.historyError == nil }
        let scope = try XCTUnwrap(center.windowHistory.first?.scope)
        let saved = try await SubscriptionWindowArchive(directory:dir).records(scopes:[scope])
        XCTAssertEqual(saved.first?.observationCount,1)
    }

    func testCodexIsReplacedFromScopedLedgerAndClearingLeavesManualHistory() async throws {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at:dir) }
        let center = QuotaCenter(demoState:.empty,historyDirectory:dir)
        let a = dir.appending(path:"A"), b = dir.appending(path:"B")
        let at = Date(timeIntervalSince1970:1_780_000_000)
        func quota(_ percentage: Double, provider:String? = "openai") -> CodexQuotaWindow {
            CodexQuotaWindow(limitID:"same",label:nil,slot:"primary",usedPercent:percentage,windowMinutes:300,
                resetsAt:at.addingTimeInterval(1200),observedAt:at,provider:provider)
        }
        func local() -> [SubscriptionWindowRecord] { center.windowHistory.filter { $0.latest.origin == .localLog } }
        center.loadWindowHistory()
        try await center.keepVisibleWindow(.init(plan:.chatGPT,pool:.plan,scope:"",windowKey:"manual",
            label:"官方录入",cycle:.weekly,observedAt:at,percentUsed:80))
        center.activateCodexRoot(a)
        center.updateLocalCodex([quota(14)])
        center.includeCodexHistory([quota(14), quota(100,provider:nil)],sourceRoot:a)
        try await waitUntil { local().first?.latest.percentUsed == 14 }
        let scopeA = try XCTUnwrap(local().first?.scope)
        center.activateCodexRoot(b)
        XCTAssertTrue(center.codexWindows.isEmpty && local().isEmpty)
        center.includeCodexHistory([quota(14)],sourceRoot:b)
        center.includeCodexHistory([quota(99)],sourceRoot:a)
        try await waitUntil { local().count == 1 && local()[0].scope != scopeA }
        XCTAssertEqual(local().first?.latest.percentUsed,14)
        let scopeB = try XCTUnwrap(local().first?.scope)
        let archive = SubscriptionWindowArchive(directory:dir)
        let archivedLocal = try await archive.records(scopes:[scopeA,scopeB])
        XCTAssertTrue(archivedLocal.isEmpty)
        // Simulate a cache from an older application version.
        let old = try XCTUnwrap(SubscriptionWindowSample.codex(quota(84),scope:scopeB))
        try await archive.add([old])
        center.includeCodexHistory([],sourceRoot:b)
        center.loadWindowHistory()
        try await waitUntil { center.windowHistory.count == 1 && center.windowHistory.first?.latest.origin == .manual }
        XCTAssertTrue(local().isEmpty)
    }

    func testDamagedLegacyFileDoesNotHideOtherScopesOrPreviousSQLiteResults() async throws {
        let dir = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at:dir) }
        let center = QuotaCenter(demoState:.empty, historyDirectory:dir)
        let at = Date(timeIntervalSince1970:1_780_000_000)
        for key in ["go", "devin"] {
            let label = key == "go" ? "5 小时" : "本日"
            try center.keep(.init(observedAt:at,metrics:[QuotaMetric(label,20,"%",at.addingTimeInterval(3600))]),key:key)
        }
        center.loadWindowHistory()
        try await waitUntil { center.windowHistory.count == 2 && !center.historyLoading }
        let scope = try XCTUnwrap(center.windowHistory.first(where:{ $0.plan == .devin })?.scope)
        let file = dir.appending(path:scope + ".jsonl")
        try FileManager.default.removeItem(at:file)
        try FileManager.default.createDirectory(at:file,withIntermediateDirectories:false)
        center.loadWindowHistory()
        try await waitUntil { center.historyError != nil && !center.historyLoading }
        XCTAssertEqual(Set(center.windowHistory.map(\.plan)), [.openCodeGo,.devin])
        XCTAssertTrue(center.historyError?.contains("部分旧快照") == true)
    }
}
