import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class MenuQuotaTests: XCTestCase {
    private let observed = Date(timeIntervalSince1970: 1_800_000_000)

    private func sample(_ key: String = "weekly", plan: SubscriptionPlan = .openCodeGo,
                        cycle: SubscriptionCycle = .weekly, label: String = "周窗口",
                        percent: Double? = 20, cap: Double? = nil, used: Double? = nil,
                        unit: String? = nil, origin: SubscriptionObservationOrigin = .provider,
                        resetAfter: TimeInterval? = 600) -> SubscriptionWindowSample {
        .init(plan: plan, pool: .plan, scope: "", windowKey: key, label: label, cycle: cycle,
              observedAt: observed, resetsAt: resetAfter.map(observed.addingTimeInterval), percentUsed: percent,
              cap: cap, used: used, unit: unit, origin: origin)
    }

    private func snapshot(_ samples: [SubscriptionWindowSample]) -> QuotaSnapshot {
        .init(observedAt: observed, metrics: samples.compactMap { item in
            item.percentUsed.map { QuotaMetric(item.label, $0, "%", item.resetsAt) }
        }, windowSamples: samples)
    }

    func testCustomPanelSelectionCanBeEmptyAndStaysBoundToTheSelectedAccount() throws {
        let suite = "TokenDog-menu-tracking-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = QuotaCenter(demoState: .empty, visibilityDefaults: defaults)
        center.applyReadingEnabled(true, for: .go)
        let reading = snapshot(["A", "B", "C", "D"].map { sample($0, label: $0) })
        try center.keep(reading, key: "go", scopeOverride: "first")
        let ids = center.menuQuotaOptions(at: observed).map(\.id)
        XCTAssertEqual(ids.count, 4)
        let subset = Array(ids.reversed().prefix(2))
        center.setTrackedMenuQuotas(subset + subset + ids)
        XCTAssertEqual(center.menuPanelLines(at: observed).count, 3)
        center.setTrackedMenuQuotas(subset)
        XCTAssertEqual(center.menuPanelLines(at: observed).map(\.label), ["OpenCode Go · D", "OpenCode Go · C"])
        XCTAssertEqual(QuotaCenter(demoState: .empty, visibilityDefaults: defaults).trackedMenuQuotas, subset)
        try center.keep(reading, key: "go", scopeOverride: "second")
        XCTAssertTrue(center.menuPanelLines(at: observed).isEmpty)
        center.setTrackedMenuQuotas([])
        XCTAssertEqual(QuotaCenter(demoState: .empty, visibilityDefaults: defaults).trackedMenuQuotas, [])
        XCTAssertTrue(center.menuPanelLines(at: observed).isEmpty)
        center.setTrackedMenuQuotas(nil)
        XCTAssertNil(QuotaCenter(demoState: .empty, visibilityDefaults: defaults).trackedMenuQuotas)
        XCTAssertEqual(center.menuPanelLines(at: observed).count, 3)
    }

    func testPairingWindowSummariesKeepsUniqueResetAndPreservesConflictingBoundaries() throws {
        let center = QuotaCenter(demoState: .empty)
        center.applyReadingEnabled(true, for: .go)
        let firstReset = observed.addingTimeInterval(600)
        let secondReset = observed.addingTimeInterval(1200)
        let a = sample("a"), b = sample("b", resetAfter: 1200)
        let missing = QuotaMetric("周窗口", 20, "%")
        let first = QuotaMetric("周窗口", 20, "%", firstReset)
        func read(_ metrics: [QuotaMetric], _ windows: [SubscriptionWindowSample]) throws -> [QuotaDisplayLine] {
            try center.keep(.init(observedAt: observed, metrics: metrics, windowSamples: windows), key: "go")
            return center.menuVisibleLines(for: "go", now: observed)
        }

        XCTAssertEqual(try read([missing], [a]).map(\.reset), [firstReset])
        XCTAssertEqual(try read([first], [sample("a", resetAfter: nil)]).map(\.reset), [firstReset])
        let atBoundary = center.menuVisibleLines(for: "go", now: firstReset)
        XCTAssertEqual(atBoundary.map(\.value), ["已重置，等待新数据"])
        XCTAssertEqual(center.menuQuotaOptions(at: firstReset).map(\.countdownText), ["已重置"])

        XCTAssertEqual(try read([first], [b]).map(\.reset), [firstReset, secondReset])
        XCTAssertEqual(try read([missing], [a, b]).map(\.reset), [nil, firstReset, secondReset])
        XCTAssertEqual(try read([missing, first], [b, a]).map(\.reset), [secondReset, firstReset])
    }

    func testOptionsSurviveReorderingAndRenamingButNotReplacementOfAccountOrPeriod() throws {
        let center = QuotaCenter(demoState: .empty)
        center.applyReadingEnabled(true, for: .go)
        let a = sample("a"), b = sample("b")
        try center.keep(snapshot([a, b]), key: "go", scopeOverride: "first")
        let options = center.menuQuotaOptions(at: observed)
        XCTAssertEqual(options.count, 2)
        XCTAssertEqual(options.map(\.title), ["OpenCode Go · 周窗口（a）", "OpenCode Go · 周窗口（b）"])
        XCTAssertNotEqual(options.first?.id, options.last?.id)
        XCTAssertEqual(options.first?.percentText, NumberDisplay.shared.showsRemaining ? "余 80%" : "用 20%")
        XCTAssertEqual(options.first?.countdownText, "重置 10分钟")
        XCTAssertNil(options.first?.tool)
        let aID = try XCTUnwrap(options.first?.id)
        XCTAssertEqual(try JSONDecoder().decode(MenuQuotaID.self, from: JSONEncoder().encode(aID)), aID)
        try center.keep(snapshot([b, sample("a", label: "新的显示名")]), key: "go", scopeOverride: "first")
        XCTAssertEqual(center.menuQuotaOptions(at: observed).last?.id, aID)
        XCTAssertEqual(center.menuQuotaOptions(at: observed).last?.title, "OpenCode Go · 新的显示名")
        try center.keep(snapshot([sample("a", cycle: .monthly)]), key: "go", scopeOverride: "first")
        XCTAssertNotEqual(center.menuQuotaOptions(at: observed).first?.id, aID)
        try center.keep(snapshot([a, sample("a", cycle: .monthly)]), key: "go", scopeOverride: "first")
        let rowKeys = center.favoriteLines(at: observed, forMenu: true).map(\.menuRowKey)
        XCTAssertEqual(rowKeys.count, 2)
        XCTAssertEqual(Set(rowKeys).count, 2, "同名同来源的两个周期应分别拥有自己的额度气泡")
        XCTAssertEqual(center.menuQuotaOptions(at: observed).map(\.title), ["OpenCode Go · 周窗口（每周）", "OpenCode Go · 周窗口（每月）"])
        try center.keep(snapshot([a]), key: "go", scopeOverride: "second")
        XCTAssertNotEqual(center.menuQuotaOptions(at: observed).first?.id, aID)
        try center.keep(snapshot([]), key: "go", scopeOverride: "second")
        XCTAssertTrue(center.menuQuotaOptions(at: observed).isEmpty)
    }

    func testBalancesAreRealProviderFieldsWithIndependentCurrenciesAndNoInferredTool() throws {
        let center = QuotaCenter(demoState: .empty)
        center.applyReadingEnabled(true, for: .deepSeek)
        try center.keep(.init(observedAt: observed, metrics: [
            .init("总余额", 0, "USD"), .init("总余额", 2.555, "CNY"),
            .init("赠送余额", 2, "CNY"), .init("月度额外消费上限", 100, "USD")
        ]), key: "deepSeek")
        try center.keep(.init(observedAt: observed, metrics: [.init("预付余额", 9, "USD")]), key: "cursor")
        let options = center.menuQuotaOptions(at: observed)
        XCTAssertEqual(options.count, 3)
        XCTAssertEqual(Set(options.map(\.id)).count, 3)
        XCTAssertEqual(options.map(\.title), ["DeepSeek · 总余额（USD）", "DeepSeek · 总余额（CNY）", "DeepSeek · 赠送余额（CNY）"])
        XCTAssertTrue(options.allSatisfy { $0.tool == nil && $0.percentText == nil && $0.countdownText == nil })
        let zero = 0.0.formatted(.number.precision(.fractionLength(2...8)))
        XCTAssertEqual(options.first?.balanceText, "余额 \(zero) USD")
        XCTAssertTrue(options.contains { $0.balanceText?.hasSuffix(" CNY") == true })
    }

    func testGoAccountCannotUseAnOpenCodeOrHarnessClientIcon() {
        let shared = MenuQuotaID(provider: "go", scope: "account", kind: .window, key: ["weekly"])
        for source in [SourceKind.openCode, .dsh] {
            let configuration = MenuBarConfiguration(icon: .tool(source), first: .percent(shared), second: .speed(source))
            XCTAssertNil(configuration.commonTool)
            XCTAssertEqual(configuration.normalized().icon, .dog)
        }
    }

    func testFactoryAPIBalanceKeepsItsIdentityAndUnknownWindowsKeepTheirMissingValues() throws {
        let center = QuotaCenter(demoState: .empty)
        center.applyReadingEnabled(true, for: .factory)
        let payload = #"{"usesTokenRateLimitsBilling":true,"limits":{"standard":{"fiveHour":{"usedPercent":0,"secondsRemaining":60},"monthly":{}}},"extraUsageBalanceCents":250}"#
        var api = try QuotaDecoder.decode(Data(payload.utf8), for: .factory, at: observed)
        api.factoryIdentity = ["test-org", "test-account"]
        try center.keep(api, key: "factory")
        let options = center.menuQuotaOptions(at: observed)
        let balance = try XCTUnwrap(options.first { $0.id.kind == .balance })
        XCTAssertEqual(balance.id.key, ["extraUsageBalanceCents", "USD"])
        let dollars = 2.5.formatted(.number.precision(.fractionLength(2...8)))
        XCTAssertEqual(balance.balanceText, "余额 \(dollars) USD")
        let window = try XCTUnwrap(options.first { $0.id.kind == .window && $0.percentText != nil })
        XCTAssertEqual(window.percentText, NumberDisplay.shared.showsRemaining ? "余 100%" : "用 0%")
        let config = MenuBarConfiguration(icon: .tool(.droid), first: .balance(balance.id), second: .percent(window.id))
        XCTAssertEqual(config.normalized().icon, .tool(.droid))
        let favorites = center.favoriteLines(at: observed, forMenu: true)
        let missing = try XCTUnwrap(favorites.first { $0.label.contains("30 天") })
        XCTAssertEqual(missing.value, "未知")
        XCTAssertEqual(missing.menuResetText(at: observed), "重置时间未知")
        XCTAssertEqual(missing.menuReadingSource, "Factory API")
        let expired = center.menuQuotaOptions(at: observed.addingTimeInterval(60))
        XCTAssertEqual(expired.first { $0.id == window.id }?.percentText, "已重置")

        var updated = QuotaSnapshot(observedAt: observed.addingTimeInterval(5), metrics: [.init("Extra Usage 余额", 0, "USD")])
        updated.factoryIdentity = api.factoryIdentity
        try center.keep(updated, key: "factory")
        let zero = try XCTUnwrap(center.menuQuotaOptions(at: updated.observedAt).first { $0.id.kind == .balance })
        XCTAssertEqual(zero.id, balance.id)
        XCTAssertEqual(zero.balanceText, "余额 " + 0.0.formatted(.number.precision(.fractionLength(2...8))) + " USD")
        updated.factoryIdentity = ["test-org", "other-account"]
        try center.keep(updated, key: "factory")
        XCTAssertFalse(center.menuQuotaOptions(at: observed).contains { $0.id == balance.id })
    }

    func testLapsedFactorySubscriptionHidesItsLastReadingUntilANewReading() throws {
        let suite = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
        let folder = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            prefs.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let center = QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs)
        center.applyReadingEnabled(true, for: .factory)
        let payload = #"{"usesTokenRateLimitsBilling":true,"limits":{"standard":{"fiveHour":{"usedPercent":100,"secondsRemaining":60},"weekly":{"usedPercent":100,"secondsRemaining":600}}}}"#
        var api = try QuotaDecoder.decode(Data(payload.utf8), for: .factory, at: observed)
        api.plan = "Factory Pro Plan"
        try center.acceptProvider(api, for: .factory)
        XCTAssertFalse(center.lines(for: "factory", now: observed).isEmpty)

        center.rejectProvider(.factory, error: QuotaFailure.noPlan)
        for state in [center, QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs)] {
            XCTAssertNil(state.displayedSnapshot("factory"))
            XCTAssertTrue(state.lines(for: "factory", now: observed).isEmpty)
            XCTAssertTrue(state.favoriteLines(at: observed).isEmpty)
            XCTAssertTrue(state.menuQuotaOptions(at: observed).isEmpty)
            XCTAssertEqual(state.displayedIssue("factory")?.label, "无订阅")
        }

        let reopened = QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs)
        reopened.applyReadingEnabled(true, for: .factory)
        var renewed = try QuotaDecoder.decode(Data(payload.utf8), for: .factory, at: observed.addingTimeInterval(60))
        renewed.plan = api.plan
        try reopened.acceptProvider(renewed, for: .factory)
        XCTAssertNil(reopened.displayedIssue("factory"))
        XCTAssertEqual(reopened.displayedSnapshot("factory")?.plan, "Factory Pro Plan")
        XCTAssertFalse(QuotaCenter(historyDirectory: folder, visibilityDefaults: prefs, accountDefaults: prefs).lapsed.contains(.factory))
    }

    func testFactoryManualAndAPIMenuSelectionsFollowTheDisplayedAccount() async throws {
        let center = QuotaCenter(demoState: .empty)
        let window = SubscriptionWindowSample(plan: .factory, pool: .factoryStandard, scope: "",
            windowKey: "weekly", label: "Standard · 7 天", cycle: .weekly,
            observedAt: observed, resetsAt: observed.addingTimeInterval(600), percentUsed: 20)
        try await center.keepVisibleWindow(window)
        let manual = try XCTUnwrap(center.menuQuotaOptions(at: observed).first)
        XCTAssertEqual(center.favoriteLines(at: observed, forMenu: true).first?.menuReadingSource, "手动录入")

        center.applyReadingEnabled(true, for: .factory)
        try center.keep(snapshot([window]), key: "factory", scopeOverride: "test-api-scope")
        center.selectManualFactory(false)
        let automatic = try XCTUnwrap(center.menuQuotaOptions(at: observed).first)
        XCTAssertEqual(automatic.id.key, manual.id.key)
        XCTAssertNotEqual(automatic.id.scope, manual.id.scope)
        XCTAssertEqual(center.favoriteLines(at: observed, forMenu: true).first?.menuReadingSource, "Factory API")
        center.rejectProvider(.factory, error: URLError(.notConnectedToInternet))
        XCTAssertTrue(center.menuRetainsFailedReading(for: "factory"))

        center.selectManualFactory(true)
        XCTAssertFalse(center.menuRetainsFailedReading(for: "factory"))
        XCTAssertEqual(center.menuQuotaOptions(at: observed).map(\.id), [manual.id])
        try await center.keepVisibleWindow(window, newScope: true)
        let other = try XCTUnwrap(center.menuQuotaOptions(at: observed).first)
        XCTAssertNotEqual(other.id, manual.id)
        XCTAssertNotEqual(other.id, automatic.id)
        center.selectManualFactory(false)
        XCTAssertEqual(center.menuQuotaOptions(at: observed).map(\.id), [automatic.id])
    }

    func testLongStatusScopesKeepTheirDifferenceWithCompleteAccessibleNames() {
        let prefix = String(repeating: "窗口", count: 30)
        let suffix = String(repeating: "测试", count: 25)
        let titles = ["Codex · " + prefix + "甲" + suffix, "Codex · " + prefix + "乙" + suffix]
        let ids = ["a", "b"].map { MenuQuotaID(provider: "codex", scope: "account", kind: .window, key: [$0]) }
        let readings = titles.map { MenuStatusReading(short: "用 55%", description: $0 + " 已用比例 55%", scope: $0) }
        let labels = MenuStatusReading.labels(for: ids.map(MenuMetricChoice.percent), readings: readings)
        XCTAssertNotEqual(labels.first, labels.last)
        XCTAssertTrue(labels[0].contains("甲"))
        XCTAssertTrue(labels[1].contains("乙"))
        XCTAssertTrue(labels.allSatisfy { $0.count <= 10 + " 用 55%".count })
        let full = MenuStatusReading.fullDescription(for: readings)
        XCTAssertTrue(titles.allSatisfy { full.contains($0) })

        let tools = ["Devin", "Codex"].map { MenuStatusReading(short: "—", description: $0, scope: $0) }
        let speeds = MenuStatusReading.labels(for: [.speed(.devinCLI), .speed(.codex)], readings: tools)
        XCTAssertNotEqual(speeds.first, speeds.last)
        XCTAssertTrue(speeds.allSatisfy { $0.hasSuffix(" —") })
        XCTAssertEqual(MenuStatusReading.labels(for: [.speed(.devinCLI)], readings: [tools[0]]), ["—"])
        XCTAssertEqual(MenuStatusReading.labels(for: [.dollars(.week, nil)], readings: [tools[0]]), ["—"])
        XCTAssertEqual(MenuStatusReading.labels(for: [.tokens(.today, nil), .dollars(.today, nil)], readings: tools),
                       ["Token —", "美元 —"])
    }

    func testLocalLabelTimelineRedrawsAtSelectedResetAndOnlyCountsDownForCountdownSlots() {
        let start = Date(timeIntervalSinceReferenceDate: 3_000)
        let id = MenuQuotaID(provider: "cursor", scope: "one", kind: .window, key: ["shared"])
        let later = MenuQuotaID(provider: "codex", scope: "two", kind: .window, key: ["weekly"])
        let early = start.addingTimeInterval(71)
        let late = start.addingTimeInterval(215)
        let options = [MenuQuotaOption(id: id, title: "共享", percentText: "用 5%", countdownText: "重置 1分钟", balanceText: nil, resetsAt: early),
                       MenuQuotaOption(id: later, title: "每周", percentText: "用 20%", countdownText: "重置 3分钟", balanceText: nil, resetsAt: late)]
        func dates(_ metrics: [MenuMetricChoice], at date: Date = start) -> [Date] {
            Array(MenuQuotaTimeline(metrics: metrics, options: options).entries(from: date, mode: .normal).prefix(10))
        }
        XCTAssertEqual(dates([.percent(id)]), [start, early])
        XCTAssertEqual(dates([.percent(later), .percent(id)]), [start, early, late])
        XCTAssertEqual(dates([.reset(id), .percent(later)]), [start, start.addingTimeInterval(60), early, late])
        XCTAssertEqual(dates([.reset(id)], at: early), [early])
        XCTAssertEqual(dates([.speed(nil), .dollars(.today, nil)]), [start])
        let panelTicks = MenuQuotaTimeline(countdownDates: [early, late]).entries(from: start, mode: .normal)
        XCTAssertEqual(Array(panelTicks), [start, start.addingTimeInterval(60), early, start.addingTimeInterval(120),
                                          start.addingTimeInterval(180), late])
    }

    func testRetainedCursorValueExpiresAndAccountChangeDoesNotCarrySelection() throws {
        let center = QuotaCenter(demoState: .empty)
        let snap = snapshot([sample("shared", plan: .xSubscription)])
        try center.acceptCursor(.init(snapshot: snap, scope: "first"))
        let original = try XCTUnwrap(center.menuQuotaOptions(at: observed).first)
        center.rejectDesktop("cursor", error: CursorQuotaFailure(issue: .network, scope: "first"))
        let retained = try XCTUnwrap(center.menuQuotaOptions(at: observed).first)
        XCTAssertEqual(original.id, retained.id)
        XCTAssertTrue(retained.percentText?.hasPrefix("旧 ") == true)
        XCTAssertTrue(retained.countdownText?.hasPrefix("旧 ") == true)
        let expired = try XCTUnwrap(center.menuQuotaOptions(at: observed.addingTimeInterval(600)).first)
        XCTAssertEqual(expired.percentText, "已重置")
        XCTAssertEqual(expired.countdownText, "已重置")
        center.rejectDesktop("cursor", error: CursorQuotaFailure(issue: .accessDenied))
        XCTAssertTrue(center.menuQuotaOptions(at: observed).isEmpty)
        XCTAssertTrue(center.favoriteLines(at: observed, forMenu: true).isEmpty)
        center.rejectDesktop("cursor", error: CursorQuotaFailure(issue: .network, scope: "other"))
        XCTAssertTrue(center.menuQuotaOptions(at: observed).isEmpty)
        try center.acceptCursor(.init(snapshot: snap, scope: "other"))
        XCTAssertNotEqual(center.menuQuotaOptions(at: observed).first?.id, original.id)
    }

    func testPanelShowsWindowResetAndPopoverOnlyReportsOriginalQuantities() throws {
        let center = QuotaCenter(demoState: .empty)
        center.applyReadingEnabled(true, for: .go)
        let full = sample("full", cap: 10, used: 2, unit: "次")
        let incomplete = sample("partial", cap: 10, unit: "次")
        let overage = sample("overage", percent: 100, cap: 1, used: 2, unit: "次")
        let manual = sample("manual", cap: 10, used: 2, unit: "次", origin: .manual)
        try center.keep(snapshot([full, incomplete, overage, manual]), key: "go")
        center.pinned = "go"
        let rows = center.favoriteLines(at: observed, forMenu: true)
        XCTAssertEqual(rows.count, 4)
        XCTAssertEqual(rows.compactMap(\.menuReadingSource),
                       ["OpenCode Go 官方接口", "OpenCode Go 官方接口", "OpenCode Go 官方接口", "手动录入"])
        let details = rows.map { MenuQuotaDetail(line: $0, now: observed) }
        XCTAssertEqual(details.map(\.quantities), ["2 / 10 次", nil, "2 / 1 次", nil])
        let end = observed.addingTimeInterval(600)
        XCTAssertTrue(try XCTUnwrap(rows[0].menuResetText(at: observed)).hasPrefix("10分钟后重置"))
        let expired = MenuQuotaDetail(line: rows[0], now: end)
        XCTAssertNil(expired.quantities)
        XCTAssertEqual(center.favoriteLines(at: end, forMenu: true).first?.value, "已重置，等待新数据")
        try center.keep(snapshot([sample("missing", resetAfter: nil)]), key: "go")
        XCTAssertEqual(center.favoriteLines(at: observed, forMenu: true).first?.menuResetText(at: observed), "重置时间未知")
        let balance = QuotaMetric("总余额", 12, "USD")
        let balanceRow = QuotaDisplayLine(id: "balance", label: balance.label, value: "12 USD",
                                        reset: nil, observedAt: observed, reading: .metric(balance))
        XCTAssertNil(balanceRow.menuResetText(at: observed))
    }

    func testPanelResetUsesLocalDayAcrossMidnightToMinutePrecision() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 23, minute: 30)))
        func resetText(after interval: TimeInterval, at date: Date? = nil) -> String? {
            let line = QuotaDisplayLine(id: "test", label: "额度", value: "37%",
                                        reset: now.addingTimeInterval(interval), observedAt: now)
            return line.menuResetText(at: date ?? now, calendar: calendar)
        }
        XCTAssertEqual(resetText(after: 60), "1分钟后重置 · 今天 23:31")
        XCTAssertEqual(resetText(after: 15), "不足1分钟后重置 · 今天 23:30")
        XCTAssertEqual(resetText(after: 8 * 3600 + 7), "8小时后重置 · 明天 07:30")
        XCTAssertEqual(resetText(after: 2 * 86400), "2天后重置 · 12月31日 23:30")
        XCTAssertEqual(resetText(after: 3 * 86400), "3天后重置 · 2027年1月1日 23:30")
        XCTAssertEqual(resetText(after: 15, at: now.addingTimeInterval(15)), "今天 23:30 已重置，等待新数据")
    }

    func testLegacyWindowsUseKnownIdentityAndGlobalVisibilityWithoutGuessingUnknownMetrics() throws {
        let center = QuotaCenter(demoState: .empty)
        center.applyReadingEnabled(true, for: .go)
        try center.keep(.init(observedAt: observed, metrics: [
            .init("本周", 0, "%"), .init("没有来源键", 10, "%")
        ]), key: "go")
        let options = center.menuQuotaOptions(at: observed)
        XCTAssertEqual(options.count, 1)
        XCTAssertNotNil(options.first?.percentText)
        XCTAssertNil(options.first?.countdownText)
        let id = try XCTUnwrap(center.lines(for: "go", now: observed).first?.id)
        center.setVisible(false, provider: "go", line: id)
        XCTAssertTrue(center.menuQuotaOptions(at: observed).isEmpty)
    }

    func testDisabledProviderDoesNotExposeStillStoredSnapshotInMenu() throws {
        let center = QuotaCenter(demoState: .empty)
        center.applyReadingEnabled(true, for: .go)
        try center.keep(snapshot([sample()]), key: "go", scopeOverride: "first")
        let selected = try XCTUnwrap(center.menuQuotaOptions(at: observed).first?.id)
        center.applyReadingEnabled(false, for: .go)
        XCTAssertNotNil(center.displayedSnapshot("go"))
        XCTAssertTrue(center.menuQuotaOptions(at: observed).isEmpty)
        XCTAssertTrue(center.favoriteLines(at: observed, forMenu: true).isEmpty)
        center.applyReadingEnabled(true, for: .go)
        try center.keep(snapshot([sample()]), key: "go", scopeOverride: "second")
        XCTAssertNotEqual(center.menuQuotaOptions(at: observed).first?.id, selected)
    }

    func testProviderRetryClearsPageIssueWhileMenuKeepsSameAccountReadingsUntilSuccess() throws {
        let center = QuotaCenter(demoState: .empty)
        center.applyReadingEnabled(true, for: .factory)
        let payload = #"{"usesTokenRateLimitsBilling":true,"limits":{"standard":{"weekly":{"usedPercent":30,"secondsRemaining":60}}},"extraUsageBalanceCents":120}"#
        var first = try QuotaDecoder.decode(Data(payload.utf8), for: .factory, at: observed)
        first.factoryIdentity = ["test-org", "test-account"]
        try center.acceptProvider(first, for: .factory)
        let options = center.menuQuotaOptions(at: observed)
        let window = try XCTUnwrap(options.first { $0.id.kind == .window })
        let balance = try XCTUnwrap(options.first { $0.id.kind == .balance })

        center.rejectProvider(.factory, error: URLError(.notConnectedToInternet))
        XCTAssertNotNil(center.displayedIssue("factory"))
        center.beginProviderRefresh(.factory)
        XCTAssertNil(center.displayedIssue("factory"))
        XCTAssertEqual(center.status[.factory], "正在刷新")
        XCTAssertFalse(center.favoriteLines(at: observed).contains(where: \.retained))
        XCTAssertTrue(center.favoriteLines(at: observed, forMenu: true).allSatisfy(\.retained))
        let retry = center.menuQuotaOptions(at: observed)
        XCTAssertTrue(retry.first { $0.id == window.id }?.percentText?.hasPrefix("旧 ") == true)
        XCTAssertTrue(retry.first { $0.id == balance.id }?.balanceText?.hasPrefix("旧 ") == true)
        XCTAssertEqual(center.menuQuotaOptions(at: observed.addingTimeInterval(60)).first { $0.id == window.id }?.percentText, "已重置")

        var next = QuotaSnapshot(observedAt: observed.addingTimeInterval(70), metrics: [.init("Extra Usage 余额", 2, "USD")])
        next.factoryIdentity = first.factoryIdentity
        try center.acceptProvider(next, for: .factory)
        XCTAssertFalse(center.menuRetainsFailedReading(for: "factory"))
        let current = center.menuQuotaOptions(at: next.observedAt)
        XCTAssertEqual(current.map(\.id), [balance.id])
        XCTAssertTrue(current.first?.balanceText?.hasPrefix("余额 ") == true)
    }

    func testInvalidAccountDoesNotReuseItsCachedQuotaOnRetryOrMarkOtherAccounts() throws {
        let center = QuotaCenter(demoState: .empty)
        center.applyReadingEnabled(true, for: .go)
        try center.keep(snapshot([sample()]), key: "go", scopeOverride: "first")
        let first = try XCTUnwrap(center.menuQuotaOptions(at: observed).first?.id)
        center.rejectProvider(.go, error: QuotaFailure.noPlan)
        XCTAssertTrue(center.menuQuotaOptions(at: observed).isEmpty)
        center.applyReadingEnabled(true, for: .go)
        center.beginProviderRefresh(.go)
        center.rejectProvider(.go, error: URLError(.timedOut))
        XCTAssertTrue(center.menuQuotaOptions(at: observed).isEmpty)
        try center.keep(snapshot([sample()]), key: "go", scopeOverride: "second")
        let replacement = try XCTUnwrap(center.menuQuotaOptions(at: observed).first)
        XCTAssertNotEqual(replacement.id, first)
        XCTAssertFalse(center.menuRetainsFailedReading(for: "go"))
    }

    func testDemoConnectionControlsLeaveFixtureProvidersUnchanged() {
        let ready = QuotaCenter(demoState: .ready)
        let initial = ready.enabled
        ready.setEnabled(false, .go)
        ready.setEnabled(true, .deepSeek)
        XCTAssertEqual(ready.enabled, initial)
        let empty = QuotaCenter(demoState: .empty)
        empty.setEnabled(true, .go)
        XCTAssertTrue(empty.enabled.isEmpty)
    }

    func testStructuredWindowAloneRetainsPercentageAndResetOnlyWindowsDoNotInventPercent() throws {
        let center = QuotaCenter(demoState: .empty)
        center.applyReadingEnabled(true, for: .go)
        let onlyPercent = sample("base", percent: 0)
        let onlyReset = sample("additional", percent: nil)
        try center.keep(.init(observedAt: observed, metrics: [], windowSamples: [onlyPercent, onlyReset]),
                        key: "go", scopeOverride: "account")
        let options = center.menuQuotaOptions(at: observed)
        XCTAssertEqual(options.count, 2)
        let percentage = try XCTUnwrap(options.first)
        let resetOnly = try XCTUnwrap(options.last)
        XCTAssertEqual(percentage.percentText, NumberDisplay.shared.showsRemaining ? "余 100%" : "用 0%")
        XCTAssertEqual(percentage.countdownText, "重置 10分钟")
        XCTAssertNil(resetOnly.percentText)
        XCTAssertEqual(resetOnly.countdownText, "重置 10分钟")
        let expired = try XCTUnwrap(center.menuQuotaOptions(at: observed.addingTimeInterval(600)).last)
        XCTAssertNil(expired.percentText)
        XCTAssertEqual(expired.countdownText, "已重置")
        XCTAssertTrue(center.favoriteLines(at: observed, forMenu: true).allSatisfy {
            MenuQuotaDetail(line: $0, now: observed).quantities == nil
        })
        let other = onlyPercent.scopedForHistory("anotherAccount", origin: .provider)
        try center.keep(.init(observedAt: observed, metrics: [], windowSamples: [other]), key: "go", scopeOverride: "account")
        XCTAssertTrue(center.menuQuotaOptions(at: observed).isEmpty)
        XCTAssertTrue(center.favoriteLines(at: observed, forMenu: true).isEmpty)
    }
}
