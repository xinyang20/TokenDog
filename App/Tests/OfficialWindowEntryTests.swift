import SwiftUI
import XCTest
import TokenDogCore
@testable import TokenDog

final class OfficialWindowEntryTests: XCTestCase {
    @MainActor func testQuotaCardShowsAbsoluteCapacityBeforeOpeningHistory() throws {
        let center = QuotaCenter(demoState: .empty)
        let raw = #"{"data":{"limits":[{"type":"CREDIT_LIMIT","unit":3,"number":5,"usage":900,"currentValue":0,"remaining":900}]}}"#
        let snap = try QuotaDecoder.decode(Data(raw.utf8), for: .glmCN)
        try center.keep(snap, key: "glmCN")
        let line = try XCTUnwrap(center.lines(for: "glmCN").first)
        XCTAssertTrue(line.value.contains("900") && line.value.contains("积分"))
        XCTAssertNil(line.usedPercent)
    }

    func testVerifiedFieldsAndUnitSurviveWithoutInventingCapacity() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        var entry = VisibleWindowDraft()
        entry.label = "本周用量"
        entry.observed = now
        entry.percent = "28.5"
        let percentage = try entry.sample(now: now)
        XCTAssertEqual(percentage.percentUsed, 28.5)
        XCTAssertNil(percentage.cap)
        XCTAssertNil(percentage.resetsAt)
        entry.cap = "120"
        XCTAssertThrowsError(try entry.sample(now: now))
        entry.unit = "credits"
        entry.used = "80"
        entry.remaining = "40"
        entry.start = now.addingTimeInterval(-1200)
        entry.end = now.addingTimeInterval(3600)
        entry.percent = ""
        let original = try entry.sample(now: now)
        XCTAssertEqual(original.cap, 120)
        XCTAssertEqual(original.remaining, 40)
        entry.percent = "20"
        XCTAssertThrowsError(try entry.sample(now: now))
        entry.percent = "67"
        _ = try entry.sample(now: now)
        entry.percent = ""
        entry.remaining = "55"
        XCTAssertThrowsError(try entry.sample(now: now))
        entry.remaining = "40"
        entry.end = now
        XCTAssertThrowsError(try entry.sample(now: now))
    }

    @MainActor func testFactoryReadingWithoutIdentityKeepsTheAccountHistory() throws {
        let center = QuotaCenter(demoState: .empty)
        center.applyReadingEnabled(true, for: .factory)
        let start = Date.now
        func reading(_ offset: TimeInterval, identity: [String]?) throws -> QuotaSnapshot {
            let raw = #"{"usesTokenRateLimitsBilling":true,"limits":{"standard":{"fiveHour":{"usedPercent":7,"windowEnd":"# + String(Int(start.timeIntervalSince1970) + 3600) + "}}}}"
            var snap = try QuotaDecoder.decode(Data(raw.utf8), for: .factory, at: start.addingTimeInterval(offset))
            snap.factoryIdentity = identity
            return snap
        }
        func providerScopes() -> Set<String> { Set(center.windowHistory.filter { $0.latest.origin == .provider }.map(\.scope)) }
        try center.keep(reading(0, identity: ["orgA", "userA"]), key: "factory")
        let scope = providerScopes()
        XCTAssertEqual(scope.count, 1)
        try center.keep(reading(300, identity: nil), key: "factory")
        try center.keep(reading(600, identity: nil), key: "factory")
        XCTAssertEqual(providerScopes(), scope)
        XCTAssertEqual(center.windowHistory.first { $0.cycle == .fiveHours }?.observationCount, 3)
        try center.keep(reading(900, identity: ["orgA", "userA"]), key: "factory")
        XCTAssertEqual(providerScopes(), scope)
        try center.keep(reading(1200, identity: nil), key: "factory")
        try center.keep(reading(1500, identity: ["orgB", "userB"]), key: "factory")
        XCTAssertNotEqual(providerScopes(), scope)
    }

    @MainActor func testFactoryManualAndAPIViewsKeepScopesAndResetStatesSeparate() async throws {
        let center = QuotaCenter(demoState: .empty)
        let now = Date.now
        var entry = VisibleWindowDraft()
        entry.plan = .factory
        entry.pool = .factoryCore
        entry.cycle = .monthly
        entry.label = "Core · 30 天"
        entry.observed = now
        entry.end = now.addingTimeInterval(600)
        entry.percent = "11"
        let first = try entry.sample(now: now)
        XCTAssertEqual(first.durationMinutes, 43_200)
        try await center.keepVisibleWindow(first)
        XCTAssertEqual(center.lines(for: "factory").first?.usedPercent, 11)
        entry.pool = .factoryStandard
        entry.cycle = .weekly
        entry.label = "Standard · 7 天"
        try await center.keepVisibleWindow(entry.sample(now: now))
        XCTAssertEqual(center.lines(for: "factory").count, 2)
        let raw = #"{"usesTokenRateLimitsBilling":true,"limits":{"standard":{"fiveHour":{"usedPercent":0,"secondsRemaining":30},"monthly":{"secondsRemaining":30}}}}"#
        var automatic = try QuotaDecoder.decode(Data(raw.utf8), for: .factory, at: now)
        automatic.factoryIdentity = ["orgA", "userA"]
        try center.keep(automatic, key: "factory")
        center.selectManualFactory(false)
        XCTAssertEqual(center.lines(for: "factory", now: now).map(\.usedPercent), [0, nil])
        XCTAssertEqual(center.lines(for: "factory", now: now).last?.value, "未知")
        XCTAssertTrue(center.lines(for: "factory", now: now.addingTimeInterval(60)).allSatisfy { $0.value.contains("已重置") })
        let scope = center.windowHistory.first { $0.latest.origin == .provider }?.scope
        automatic.factoryIdentity = ["orgB", "userB"]
        try center.keep(automatic, key: "factory")
        let changedScope = center.windowHistory.first { $0.latest.origin == .provider }?.scope
        XCTAssertNotNil(scope)
        XCTAssertNotEqual(scope, changedScope)
        center.selectManualFactory(true)
        XCTAssertTrue(center.displaysManualFactory)
        XCTAssertEqual(center.visibleLines(for: "factory").count, 2)
    }

    @MainActor func testFactoryQuotaCardRendersPoolNamesAndOpensWindowUsage() async throws {
        let center = QuotaCenter(demoState: .ready)
        for key in QuotaCenter.providerKeys where key != "factory" { center.setVisible(false, provider: key) }
        let host = NSHostingView(rootView: QuotaView(center: center))
        let window = NSWindow(contentRect: .init(x: 20, y: 20, width: 1050, height: 700),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(350))
        let labels = try visibleLabels(in: host)
        let text = labels.map(\.0).joined(separator: " ")
        for title in ["Factory", "Standard", "Droid Core", "Extra Usage"] {
            XCTAssertTrue(text.localizedCaseInsensitiveContains(title), text)
        }
        let point = try XCTUnwrap(labels.first { $0.0.contains("详情") }?.1, text)
        try click(point, in: window)
        try await Task.sleep(for: .milliseconds(350))
        let detail = try visibleLabels(in: host).map(\.0).joined(separator: " ")
        XCTAssertTrue(detail.contains("Standard") || detail.contains("Droid Core"), detail)
        XCTAssertFalse(detail.contains("立即刷新"), detail)
    }

    func testPoolsCannotCrossPlans() throws {
        var entry = VisibleWindowDraft()
        entry.label = "旧版月额度"
        entry.percent = "50"
        entry.plan = .xSubscription
        entry.pool = .otherModels
        XCTAssertThrowsError(try entry.sample())
        entry.pool = .shared
        XCTAssertEqual(try entry.sample().pool, .shared)
    }
}
