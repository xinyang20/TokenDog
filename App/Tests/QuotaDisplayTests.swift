import SwiftUI
import LocalAuthentication
import Security
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class QuotaDisplayTests: XCTestCase {
    func testBankedResetDatesUseSevenAndThreeDayReminderColors() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let day: TimeInterval = 86_400
        let offsets = [-1, 0, 1, 3 * day, 3 * day + 1, 7 * day - 1, 7 * day, 7 * day + 1]
        let dates = offsets.map { now.addingTimeInterval($0) }
        let colors: [Color?] = [nil, nil, Theme.danger, Theme.danger, Theme.warning, Theme.warning, Theme.warning, nil]
        for (date, color) in zip(dates, colors) {
            XCTAssertEqual(BankedResetView.expirationTimes([date], now: now).foregroundColor, color)
        }
        let mixed = BankedResetView.expirationTimes([dates[2], dates[4], dates[7]], now: now)
        XCTAssertEqual(mixed.runs.compactMap(\.foregroundColor), [Theme.danger, Theme.warning])
        let urgent = try XCTUnwrap(mixed.runs.first { $0.foregroundColor == Theme.danger }?.range)
        XCTAssertEqual(String(mixed[urgent].characters), QuotaClock.time(dates[2]))
    }

    func testWindowUsageIsEnabledByDefaultAndRemembersChanges() throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        func reopen() -> QuotaCenter { QuotaCenter(demoState: .empty, visibilityDefaults: prefs) }
        let center = reopen()
        XCTAssertTrue(center.showsWindowUsage)
        center.showsWindowUsage = false
        XCTAssertFalse(reopen().showsWindowUsage)
        center.showsWindowUsage = true
        XCTAssertTrue(reopen().showsWindowUsage)
    }

    func testAutomaticReadsShareTheSelectedIntervalAcrossSourcesAndRestarts() throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { prefs.removePersistentDomain(forName: suite) }
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let later = start.addingTimeInterval(100)
        prefs.set(["go": start, "devin": later], forKey: "quota.lastAttempts")
        for minutes in [5, 15, 30] {
            prefs.set(minutes, forKey: "quota.interval")
            let center = QuotaCenter(historyDirectory: folder, accountDefaults: prefs)
            for elapsed in [0, 7, 15, 61, 299] {
                let now = start.addingTimeInterval(Double(elapsed))
                XCTAssertEqual(center.automaticDeadline(for: "go", now: now), start.addingTimeInterval(Double(minutes * 60)))
                XCTAssertEqual(center.automaticDeadline(for: "devin", now: now), later.addingTimeInterval(Double(minutes * 60)))
            }
            XCTAssertEqual(center.automaticDeadline(for: "factory", now: start), start)
        }
        prefs.set(0, forKey: "quota.interval")
        XCTAssertNil(QuotaCenter(historyDirectory: folder, accountDefaults: prefs).automaticDeadline(for: "go", now: later))
    }

    func testLaunchReadsMissingAgyOnceWithoutMovingTheSharedClock() async throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { prefs.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "quota.json")
        try Data(#"{"product":"antigravity","plan_tier":"Example","quota":{},"observed_at":"2026-01-01T00:00:00Z"}"#.utf8).write(to: file)
        prefs.set(file, forKey: "quota.agyProjection")
        prefs.set(["codex", "cursor"], forKey: "quota.disabledDesktopSources")
        prefs.set(["antigravity"], forKey: "quota.enabledDesktopSources")
        let previous = Date.now.addingTimeInterval(-299)
        prefs.set(["antigravity": previous], forKey: "quota.lastAttempts")
        func tick() -> Date? { prefs.object(forKey: "quota.globalTick") as? Date }
        let center = QuotaCenter(historyDirectory: folder, accountDefaults: prefs)
        center.start()
        XCTAssertTrue(center.desktopRefreshing.contains("antigravity"))
        XCTAssertEqual(center.nextRefreshAt, previous.addingTimeInterval(300))
        XCTAssertEqual(tick(), previous)
        for _ in 0..<300 where center.snapshots["antigravity"] == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(center.snapshots["antigravity"]?.plan, "Example")
        for _ in 0..<300 where tick() == previous { try await Task.sleep(for: .milliseconds(10)) }
        let first = try XCTUnwrap(tick())
        XCTAssertGreaterThanOrEqual(first.timeIntervalSince(previous), 300)
        for _ in 0..<10 { center.refreshAutomatically() }
        XCTAssertEqual(tick(), first)
        let reopened = QuotaCenter(historyDirectory: folder, accountDefaults: prefs)
        reopened.start()
        reopened.refreshAutomatically()
        XCTAssertTrue(reopened.desktopRefreshing.contains("antigravity"))
        XCTAssertEqual(reopened.nextRefreshAt, first.addingTimeInterval(300))
        XCTAssertEqual(tick(), first)
        for _ in 0..<300 where reopened.snapshots["antigravity"] == nil { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(reopened.snapshots["antigravity"]?.plan, "Example")
        let launched = try XCTUnwrap(reopened.lastRefreshAttempt)
        reopened.refreshAutomatically()
        XCTAssertEqual(reopened.lastRefreshAttempt, launched)
        reopened.refreshAll()
        XCTAssertGreaterThan(try XCTUnwrap(reopened.lastRefreshAttempt), launched)
    }

    func testCardRefreshAtMinuteThreeKeepsGlobalTickAtMinuteFive() async throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { prefs.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "quota.json")
        func write(_ name: String, day: String) throws {
            let json = #"{"product":"antigravity","plan_tier":"\#(name)","quota":{},"observed_at":"2026-01-\#(day)T00:00:00Z"}"#
            try Data(json.utf8).write(to: file)
        }
        try write("Manual", day: "01")
        prefs.set(file, forKey: "quota.agyProjection")
        prefs.set(["codex", "cursor"], forKey: "quota.disabledDesktopSources")
        prefs.set(["antigravity"], forKey: "quota.enabledDesktopSources")
        let start = Date.now.addingTimeInterval(-180)
        let due = start.addingTimeInterval(300)
        prefs.set(start, forKey: "quota.globalTick")
        let center = QuotaCenter(historyDirectory: folder, accountDefaults: prefs)
        center.start()
        center.refreshCard("antigravity")
        for _ in 0..<150 where center.desktopRefreshing.contains("antigravity") { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(center.snapshots["antigravity"]?.plan, "Manual")
        XCTAssertEqual(Set((prefs.dictionary(forKey: "quota.lastAttempts") ?? [:]).keys), ["antigravity"])
        XCTAssertEqual(center.nextRefreshAt, due)
        try write("Scheduled", day: "02")
        center.refreshAutomatically(now: due.addingTimeInterval(-1))
        XCTAssertEqual(center.snapshots["antigravity"]?.plan, "Manual")
        center.refreshAutomatically(now: due)
        for _ in 0..<150 where center.desktopRefreshing.contains("antigravity") { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(center.snapshots["antigravity"]?.plan, "Scheduled")
        XCTAssertEqual(center.nextRefreshAt, due.addingTimeInterval(300))
        XCTAssertEqual(prefs.object(forKey: "quota.globalTick") as? Date, due)
    }

    func testUpgradeUsesSavedReadingTimesWithoutRestoringAnUnconfirmedCursorAccount() throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { prefs.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: folder) }
        let observed = Date.now.addingTimeInterval(-15)
        prefs.set(["factory": "fixture-factory", "cursor.auto": "fixture-cursor"], forKey: "quota.scopes")
        let data = try JSONEncoder().encode(QuotaSnapshot(observedAt: observed, metrics: []))
        for name in ["fixture-cursor", "fixture-factory"] { try data.write(to: folder.appending(path: name + ".json")) }
        let center = QuotaCenter(historyDirectory: folder, accountDefaults: prefs)
        for key in ["cursor", "factory"] {
            XCTAssertEqual(center.automaticDeadline(for: key, now: .now), observed.addingTimeInterval(300))
        }
        XCTAssertNil(center.cursorReading)
    }

    func testScheduledDeadlineFollowsLastAttemptEvenAfterOpeningOrChangingInterval() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let later = start.addingTimeInterval(180)
        XCTAssertEqual(QuotaClock.nextRefresh(after: start, minutes: 5, now: later), start.addingTimeInterval(300))
        XCTAssertEqual(QuotaClock.nextRefresh(after: later, minutes: 5, now: later), later.addingTimeInterval(300))
        XCTAssertEqual(QuotaClock.nextRefresh(after: start, minutes: 15, now: later), start.addingTimeInterval(900))
        XCTAssertEqual(QuotaClock.nextRefresh(after: start, minutes: 5, now: start.addingTimeInterval(600)), start.addingTimeInterval(600))
        XCTAssertNil(QuotaClock.nextRefresh(after: start, minutes: 0, now: later))
    }

    func testAutomaticReadsDisableKeychainPrompts() throws {
        let presence = QuotaVault.legacyPresenceQuery(.go)
        XCTAssertNil(presence[kSecReturnData as String])
        XCTAssertEqual(presence[kSecReturnAttributes as String] as? Bool, true)
        XCTAssertTrue(try XCTUnwrap(presence[kSecUseAuthenticationContext as String] as? LAContext).interactionNotAllowed)
        for interactive in [false, true] {
            let selector = QuotaVault.readQuery(.go, allowCredentialPrompt: interactive)
            let context = try XCTUnwrap(selector[kSecUseAuthenticationContext as String] as? LAContext)
            XCTAssertEqual(context.interactionNotAllowed, !interactive)
        }
    }
    func testRemainingTimeAndExactResetShareOneDeadline() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let fivePast = try XCTUnwrap(Calendar.current.date(bySettingHour: 8, minute: 5, second: 0, of: now))
        XCTAssertTrue(QuotaClock.time(fivePast).hasSuffix("08:05"))
        let cases: [(Int, String)] = [
            (-1, "已重置"), (0, "已重置"), (59, "不足1分钟"), (3599, "59分钟"), (17933, "4小时58分钟"), (2520, "42分钟"),
            (8280, "2小时18分钟"), (10800, "3小时"), (86399, "23小时59分钟"),
            (86400, "1天"), (190800, "2天5小时")
        ]
        for (seconds, expected) in cases {
            let reset = now.addingTimeInterval(Double(seconds))
            XCTAssertEqual(QuotaClock.remaining(until: reset, now: now), expected)
            if seconds > 0 { XCTAssertTrue(QuotaClock.resetDescription(reset, now: now).hasPrefix(expected)) }
        }
    }

    func testRemainingDisplayPreservesMeterInputsAndAbsoluteBalance() throws {
        let center = QuotaCenter(demoState: .empty)
        let display = NumberDisplay.shared, original = NumberDisplay.shared.showsRemaining
        defer { display.showsRemaining = original }
        try center.keep(.init(observedAt: .now, metrics: [QuotaMetric("周", 25, "%"), QuotaMetric("余额", 12, "USD")]), key: "go")
        display.showsRemaining = false
        let used = center.lines(for: "go")
        XCTAssertEqual(used[0].value, "25%")
        display.showsRemaining = true
        let left = center.lines(for: "go")
        XCTAssertEqual(left[0].value, "75%")
        XCTAssertEqual(left[0].usedPercent, 25)
        XCTAssertEqual(left[1].value, used[1].value)
    }
    func testDisplayChoiceSurvivesReorderingRestartAndCanBeRestored() throws {
        let suite = "TokenDog-visibility-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = QuotaCenter(demoState: .empty, visibilityDefaults: defaults)
        let now = Date.now
        let first = QuotaMetric("本周", 25, "%", now.addingTimeInterval(300))
        let second = QuotaMetric("本月", 65, "%", now.addingTimeInterval(500))
        try center.keep(.init(observedAt: now, metrics: [first, second]), key: "go")
        let id = try XCTUnwrap(center.lines(for: "go").first?.id)
        center.setVisible(false, provider: "go", line: id)
        try center.keep(.init(observedAt: now.addingTimeInterval(1), metrics: [second, first]), key: "go")
        XCTAssertEqual(center.visibleLines(for: "go").map(\.label), ["本月"])
        center.pinned = "go"
        XCTAssertEqual(center.favorites.map(\.value), ["65%"])
        center.setVisible(false, provider: "go")
        XCTAssertTrue(center.favorites.isEmpty)
        XCTAssertEqual(center.lines(for: "go").count, 2)
        let reopened = QuotaCenter(demoState: .empty, visibilityDefaults: defaults)
        XCTAssertFalse(reopened.isVisible("go"))
        XCTAssertFalse(reopened.isVisible("go", line: id))
        center.setVisible(true, provider: "go")
        center.setVisible(true, provider: "go", line: id)
        XCTAssertEqual(center.visibleLines(for: "go").count, 2)
    }

    func testCardOrderSurvivesRestartAndRestoringHiddenProviders() throws {
        let suite = "TokenDog-card-order-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["cursor", "cursor", "removed"], forKey: "quota.cardOrder")
        let center = QuotaCenter(demoState: .empty, visibilityDefaults: defaults)
        XCTAssertEqual(center.cardOrder, ["cursor"] + QuotaCenter.providerKeys.filter { $0 != "cursor" })
        center.setVisible(false, provider: "codex")
        XCTAssertTrue(center.moveCard("factory", onto: "cursor"))
        XCTAssertEqual(center.cardOrder.prefix(3), ["factory", "cursor", "codex"])
        XCTAssertFalse(center.moveCard("factory", onto: "factory"))
        let reopened = QuotaCenter(demoState: .empty, visibilityDefaults: defaults)
        reopened.setVisible(true, provider: "codex")
        XCTAssertEqual(reopened.cardOrder, center.cardOrder)
        XCTAssertTrue(reopened.moveCard("factory", onto: "codex"))
        XCTAssertEqual(reopened.cardOrder.prefix(3), ["cursor", "codex", "factory"])
    }

    func testGridMatchesCardHeightsWithinEachRow() async throws {
        let sizes = try await measureCards(uniformHeight: false)
        let first = try XCTUnwrap(sizes[0])
        XCTAssertEqual(first.height, 67, accuracy: 0.5)
        XCTAssertEqual(sizes[1], first)
        XCTAssertEqual(sizes[2], first)
        let second = try XCTUnwrap(sizes[3])
        XCTAssertEqual(second.height, 154, accuracy: 0.5)
        XCTAssertEqual(sizes[4], second)
        XCTAssertEqual(first.width, second.width)
    }

    func testUniformCardButtonsFillEveryCellIncludingTheLastRow() async throws {
        let sizes = try await measureCards(uniformHeight: true)
        let first = try XCTUnwrap(sizes[0])
        XCTAssertEqual(first.height, 154, accuracy: 0.5)
        XCTAssertTrue(sizes.values.allSatisfy { $0 == first })
    }

    private func measureCards(uniformHeight: Bool) async throws -> [Int: CGSize] {
        var sizes: [Int: CGSize] = [:]
        let heights: [CGFloat] = [26, 45, 67, 154, 99]
        let layout = AdaptiveCardGrid(uniformHeight: uniformHeight) {
            ForEach(heights.indices, id: \.self) { i in
                Button {} label: {
                    Text("方案 \(i)").frame(height: heights[i]).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { sizes[i] = $0 }
                }.buttonStyle(.plain)
            }
        }
        let host = NSHostingView(rootView: layout.frame(width: 850))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 450),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(sizes.count, 5)
        return sizes
    }
}
