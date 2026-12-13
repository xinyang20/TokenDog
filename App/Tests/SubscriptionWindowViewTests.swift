import AppKit
import SwiftUI
import TokenDogCore
import Vision
import XCTest

@testable import TokenDog

@MainActor final class SubscriptionWindowViewTests: XCTestCase {
    func testLedgerShowsLastReadingPerPeriodWithoutMergingAccounts() throws {
        let now = Date.now
        func rpc(_ at: Date, _ end: Date, _ scope: String, _ percent: Double) -> SubscriptionWindowSample {
            .init(plan: .chatGPT, pool: .plan, scope: scope, windowKey: "primary", label: "6 小时", cycle: .reported,
                  observedAt: at, resetsAt: end, durationMinutes: 360, percentUsed: percent, origin: .codexRPC)
        }
        let end = now.addingTimeInterval(120)
        let samples = [rpc(now, end, "a", 45), rpc(now.addingTimeInterval(-60), end, "a", 30),
                       rpc(now, end, "b", 15), rpc(now.addingTimeInterval(-21600), end.addingTimeInterval(-21600), "a", 80)]
        let raw = SubscriptionWindowRecord.group(samples)
        XCTAssertEqual(raw.count, 3)
        let windows = raw.filter { $0.interval != nil }
        XCTAssertEqual(windows.count, 3)
        XCTAssertEqual(Set(windows.compactMap(\.latest.percentUsed)), Set([45, 15, 80]))
        XCTAssertTrue(windows.allSatisfy { $0.displayCycle == .sixHours && $0.interval?.duration == 21600 })
    }

    func testQuotaPageOpensAndReturnsFromWindowUsageInPlace() async throws {
        let center = QuotaCenter(demoState: .ready)
        let host = NSHostingView(rootView: QuotaView(center: center))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1060, height: 730), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        func tap(_ text: String) async throws {
            try await Task.sleep(for: .milliseconds(220))
            let labels = try visibleLabels(in: host)
            let point = try XCTUnwrap(visibleLabelPoint(text, in: host), "未找到 " + text + "：" + labels.map(\.0).joined(separator: "、"))
            try click(point, in: window)
        }
        XCTAssertFalse(try visibleLabels(in: host).contains { $0.0 == "窗口用量" })
        try await tap("详情")
        try await Task.sleep(for: .milliseconds(250))
        let detailLabels = try visibleLabels(in: host).map(\.0).joined(separator: " ")
        XCTAssertTrue(detailLabels.contains("返回额度") && !detailLabels.contains("立即刷新"), detailLabels)
        XCTAssertNil(window.attachedSheet)
        try await tap("返回额度")
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertTrue(try visibleLabels(in: host).contains { $0.0.contains("管理显示") })
    }

    func testIncompleteWindowStartsAtFirstObservationOnly() throws {
        let now = Date.now
        let end = now.addingTimeInterval(43200)
        let rows = SubscriptionWindowRecord.group([SubscriptionWindowSample(plan: .devin, pool: .plan, scope: "a",
            windowKey: "monthly", label: "本月", cycle: .monthly, observedAt: now, resetsAt: end, percentUsed: 15)])
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.boundarySource, .firstObservation)
        XCTAssertEqual(WindowSummaryRow.activityPeriod(row), DateInterval(start: now, end: end))
    }

    func testWindowStateDoesNotInventMissingBounds()
 {
        let now = Date(timeIntervalSince1970: 2_000)
        XCTAssertEqual(WindowTimeFilter.classify(start: now.addingTimeInterval(-50), end: now, now: now), .history)
        XCTAssertEqual(WindowTimeFilter.classify(start: now, end: now.addingTimeInterval(50), now: now), .current)
        XCTAssertEqual(WindowTimeFilter.classify(start: nil, end: now.addingTimeInterval(60), now: now), .undated)
        XCTAssertEqual(WindowTimeFilter.classify(start: nil, end: nil, now: now), .undated)
    }

    func testManualCursorLimitsDoNotInventPercentOrChangePools() throws {
        let now = Date.now
        func draft(_ label: String, _ unified: Bool, _ percent: String = "", _ unit: String = "请求") throws
            -> SubscriptionWindowSample?
        {
            try CursorWindowDraft.sample(
                label: label, unified: unified, observed: now, percent: percent, cap: "120",
                unit: unit, start: now.addingTimeInterval(-100), end: now.addingTimeInterval(200))
        }
        let cursor = try XCTUnwrap(draft("Cursor Models（月）", false))
        XCTAssertEqual(cursor.pool, .cursorModels)
        XCTAssertEqual(cursor.cap, 120)
        XCTAssertEqual(cursor.unit, "请求")
        XCTAssertNil(cursor.percentUsed)
        let other = try XCTUnwrap(draft("Other Models（月）", false, "0%"))
        XCTAssertEqual(other.percentUsed, 0)
        XCTAssertEqual(other.pool, .otherModels)
        XCTAssertEqual(try draft("Grok Bot（周）", false)?.pool, .grokBot)
        XCTAssertEqual(try draft("共享周池", true)?.plan, .xSubscription)
        XCTAssertThrowsError(try draft("共享周池", false))
        XCTAssertThrowsError(try draft("共享周池", true, "", ""))
    }

    func testSyntheticWindowSheetShowsCurrentAndHistoricalRecords() async throws {
        let now = Date.now
        let start = now.addingTimeInterval(-2 * 86_400)
        let end = now.addingTimeInterval(5 * 86_400)
        func sample(
            _ label: String, _ plan: SubscriptionPlan, _ pool: SubscriptionPool, _ cycle: SubscriptionCycle,
            _ observed: Date, _ from: Date?, _ until: Date?, _ percent: Double?, _ cap: Double? = nil
        ) -> SubscriptionWindowSample {
            SubscriptionWindowSample(
                plan: plan, pool: pool, scope: "example", windowKey: label, label: label,
                cycle: cycle, observedAt: observed, startsAt: from, resetsAt: until, percentUsed: percent,
                cap: cap, unit: cap == nil ? nil : "请求")
        }
        let samples = [
            sample("每周额度", .openCodeGo, .plan, .weekly, now, start, end, 42, 1_000),
            sample("共享周池", .xSubscription, .shared, .weekly, now.addingTimeInterval(-20), start, end, 30),
            sample(
                "每周额度", .openCodeGo, .plan, .weekly, start.addingTimeInterval(-100), start.addingTimeInterval(-7 * 86_400),
                start, 90, 1_000),
            sample("5 小时窗口", .chatGPT, .plan, .fiveHours, now.addingTimeInterval(-80), nil, nil, 9),
            sample(
                "本日额度", .devin, .plan, .daily, now.addingTimeInterval(-21), now.addingTimeInterval(-1_000),
                now.addingTimeInterval(85_400), 11),
            sample("每周额度", .glmDomestic, .plan, .weekly, now.addingTimeInterval(-24), start, end, 57),
            sample(
                "Cursor Models（月）", .cursorLegacy, .cursorModels, .monthly, now.addingTimeInterval(-30), start,
                end.addingTimeInterval(23 * 86_400), 19),
            sample(
                "Other Models（月）", .cursorLegacy, .otherModels, .monthly, now.addingTimeInterval(-31), start,
                end.addingTimeInterval(23 * 86_400), 35),
            sample("Grok Bot（周）", .cursorLegacy, .grokBot, .weekly, now.addingTimeInterval(-32), start, end, 12),
        ]
        let rows = SubscriptionWindowRecord.group(samples)
        XCTAssertEqual(rows.count, 9)
        let dir = FileManager.default.temporaryDirectory.appending(path: "TokenDogWindowView-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "example.sqlite")
        let ledger = try UsageLedger(url: file)
        try ledger.upsert([
            UsageEvent(
                id: "demo", source: .openCode, sessionID: "example", model: "deepseek-v4-flash",
                provider: "opencode-go", timestamp: now.addingTimeInterval(-100), input: 93_000, output: 7_000, cacheRead: 0,
                cacheWrite: 0)
        ])
        let service = try TokenDogService(databaseURL: file)
        let local = try await service.subscriptionUsage(plan: .openCodeGo, interval: DateInterval(start: start, end: end))
        XCTAssertEqual(local.confirmed.tokens, 100_000)
        XCTAssertEqual(local.confirmed.priceCoverage, 1)
        try await capture(
            ScopedWindowUsage(plan: .openCodeGo, scope: "example", samples: [samples[0]], history: rows, service: service, cache: .init(), revision: 1, reload: 0, detail: true, open: {}),
            name: "subscription-window-ledger")
    }

    func testUncertainCodexWindowHasNoFabricatedInterval() async throws {
        let now = Date.now
        let sample = SubscriptionWindowSample(
            plan: .chatGPT, pool: .plan, scope: "example", windowKey: "secondary",
            label: "次要窗口", cycle: .unknown, observedAt: now, percentUsed: 81)
        let rows = SubscriptionWindowRecord.group([sample])
        let first = try XCTUnwrap(rows.first)
        XCTAssertNil(first.start)
        XCTAssertNil(first.end)
        XCTAssertNil(first.latest.resolvedCap)
        try await capture(
            ScopedWindowUsage(plan: .chatGPT, scope: "example", samples: [sample], history: rows, service: nil, cache: .init(), revision: 0, reload: 0, detail: true, open: {}),
            name: "subscription-window-unresolved")
    }

    func testSupersededResetCannotBeSelectedAsCurrentUsage() throws {
        let now = Date.now
        func observed(_ ago: Double, _ end: Double) -> SubscriptionWindowSample {
            SubscriptionWindowSample(
                plan: .chatGPT, pool: .plan, scope: "example", windowKey: "primary",
                label: "5 小时", cycle: .fiveHours, observedAt: now.addingTimeInterval(ago),
                resetsAt: now.addingTimeInterval(end), percentUsed: 37)
        }
        let rows = SubscriptionWindowRecord.group([observed(-200, 1_000), observed(-100, 1_600)])
        let old = try XCTUnwrap(rows.first(where: \.endedEarly))
        XCTAssertEqual(WindowTimeFilter.classify(old, now: now), .history)
        XCTAssertNotNil(old.interval)
        XCTAssertEqual(rows.filter { WindowTimeFilter.classify($0, now: now) == .current }.count, 1)
    }

    func testUnstartedWindowIsCurrentButNeverHistory() throws {
        let now = Date.now
        let idle = SubscriptionWindowSample(
            plan: .openCodeGo, pool: .plan, scope: "example", windowKey: "fiveHours", label: "5 小时",
            cycle: .fiveHours, observedAt: now.addingTimeInterval(-60), resetsAt: now.addingTimeInterval(5 * 3600 - 61), percentUsed: 0)
        let row = try XCTUnwrap(SubscriptionWindowRecord.group([idle]).first)
        XCTAssertTrue(row.isUnstarted)
        XCTAssertEqual(WindowTimeFilter.classify(row, now: now), .current)
        XCTAssertEqual(WindowTimeFilter.classify(row, now: now.addingTimeInterval(6 * 3600)), .undated)
    }

    func testSwitchingCodexRootReplacesVisibleQuotaHistory() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "TokenDogWindowRoots-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let service = try TokenDogService(databaseURL: folder.appending(path: "example.sqlite"))
        func source(_ name: String, percent: Int) throws -> URL {
            let root = folder.appending(path: name)
            let sessions = root.appending(path: "sessions")
            try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
            let file = sessions.appending(path: "rollout-synthetic.jsonl")
            let body = """
                {"type":"session_meta","payload":{"id":"\(name)","model_provider":"openai","cwd":"/example"}}
                {"type":"event_msg","timestamp":"2026-11-04T00:00:00Z","payload":{"type":"token_count","rate_limits":{"limit_id":"same-lane","primary":{"used_percent":\(percent),"window_minutes":300,"resets_at":1793755800}}}}
                """
            try Data(body.utf8).write(to: file)
            return root
        }
        let a = try source("account-a", percent: 17)
        let b = try source("account-b", percent: 63)
        _ = try await service.refresh(LocalSource(kind: .codex, url: a))
        _ = try await service.refresh(LocalSource(kind: .codex, url: b))
        let center = QuotaCenter(demoState: .empty)
        let host = NSHostingView(rootView: QuotaView(center: center, service: service, codexRoot: a))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 940, height: 690), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        func awaitPercentage(_ expected: Double) async throws {
            for _ in 0..<70 {
                if center.windowHistory.map(\.latest.percentUsed) == [expected] { return }
                try await Task.sleep(for: .milliseconds(40))
            }
            XCTFail("切换 Codex 来源后，界面应只保留所选来源的 \(expected)%")
        }
        try await awaitPercentage(17)
        host.rootView = QuotaView(center: center, service: service, codexRoot: b)
        try await awaitPercentage(63)
        let delayed = try await service.codexQuotaHistory(sourceRoot: a)
        center.includeCodexHistory(delayed, sourceRoot: a)
        XCTAssertEqual(center.windowHistory.map(\.latest.percentUsed), [63])
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(center.windowHistory.first?.latest.percentUsed, 63)
        try await center.keepVisibleWindow(
            SubscriptionWindowSample(
                plan: .glmDomestic, pool: .plan, scope: "",
                windowKey: "manual/weekly", label: "每周额度", cycle: .weekly, observedAt: .now, percentUsed: 29))
        host.rootView = QuotaView(center: center, service: service, codexRoot: nil)
        for _ in 0..<70 {
            if center.windowHistory.map(\.plan) == [.glmDomestic] { break }
            try await Task.sleep(for: .milliseconds(40))
        }
        XCTAssertEqual(center.windowHistory.map(\.plan), [.glmDomestic])
        XCTAssertEqual(center.windowHistory.first?.latest.percentUsed, 29)
    }

    func testMCPWindowShowsOtherModelOnlyAsSameChannelActivity() async throws {
        let now = Date.now
        let start = now.addingTimeInterval(-3_600)
        let end = now.addingTimeInterval(3_600)
        let dir = FileManager.default.temporaryDirectory.appending(path: "TokenDogWindowMCP-" + UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "example.sqlite")
        let ledger = try UsageLedger(url: file)
        try ledger.upsert([
            UsageEvent(
                id: "not-an-mcp-call", source: .openCode, sessionID: "chat", model: "glm-5.3",
                provider: "zhipuai-coding-plan", timestamp: now, input: 9_000, output: 1_000)
        ])
        let service = try TokenDogService(databaseURL: file)
        let observation = SubscriptionWindowSample(
            plan: .glmDomestic, pool: .plan, scope: "example", windowKey: "MCP",
            label: "MCP 次数", cycle: .daily, observedAt: now, startsAt: start, resetsAt: end, percentUsed: 40,
            cap: 100, used: 40, remaining: 60, unit: "次")
        let records = SubscriptionWindowRecord.group([observation])
        XCTAssertEqual(records.first?.resolvedUsed?.value, 40)
        let activity = try await service.subscriptionUsage(
            plan: .glmDomestic, interval: DateInterval(start: start, end: end))
        XCTAssertEqual(activity.confirmed.tokens, 10_000)
        try await capture(
            ScopedWindowUsage(plan: .glmDomestic, scope: "example", samples: [observation], history: records, service: service, cache: .init(), revision: 0, reload: 0, detail: true, open: {}),
            name: "subscription-window-mcp", requiredText: ["MCP次数", "上限", "同渠道同期活动", "glm-5.3", "占比", "缓存命中率", "10,000"])
    }

    private func capture<V: View>(_ view: V, name: String, requiredText: [String] = []) async throws {
        let frame = CGRect(x: 0, y: 0, width: 940, height: 690)
        let host = NSHostingView(
            rootView: view.frame(width: frame.width, height: frame.height).background(Theme.background).foregroundStyle(Theme.ink).environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.contentView = host
        window.appearance = NSAppearance(named: .aqua)
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(350))
        try attach(host, name: name, requiredText: requiredText)
    }

    private func attach(_ host: NSView, name: String, requiredText: [String], excludedText: [String] = []) throws {
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if !requiredText.isEmpty {
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            let cg = try XCTUnwrap(bitmap.cgImage)
            try VNImageRequestHandler(cgImage: cg).perform([request])
            let visible = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: "\n").filter { !$0.isWhitespace }
            for text in requiredText {
                XCTAssertTrue(visible.contains(text), "窗口实际截图中缺少 \(text)，识别文本为 \(visible)")
            }
            for text in excludedText {
                XCTAssertFalse(visible.contains(text), "窗口截图意外显示了上一个来源的 \(text)")
            }
        }
        let image = NSImage(size: host.bounds.size)
        image.addRepresentation(bitmap)
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

}
