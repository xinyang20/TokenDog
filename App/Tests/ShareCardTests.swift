import AppKit
import SwiftUI
@testable import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class ShareCardTests: XCTestCase {
    private func totals(_ tokens: Int, events: Int = 1, priced: Int? = nil, usd: Double = 0) -> LedgerTotals {
        var value = LedgerTotals()
        value.tokens = tokens
        value.known = events
        value.events = events
        value.input = tokens / 2
        value.output = tokens / 4
        value.cacheRead = tokens / 4
        value.pricedEvents = priced ?? events
        value.pricedTokens = priced == nil ? tokens : tokens * (priced ?? 0) / max(1, events)
        value.usdEvents = value.pricedEvents
        value.usd = usd
        return value
    }

    private func group(_ key: String, _ tokens: Int, name: String? = nil) -> LedgerGroup {
        LedgerGroup(displayName: name ?? key, key: key, totals: totals(tokens), sessionCount: 1, lastActive: nil,
                    mainModel: nil, sources: [], unpricedReasons: [:])
    }

    private func dashboard(models: [LedgerGroup], sources: [LedgerGroup] = [], projects: [LedgerGroup] = [],
                           series: [LedgerSeriesPoint] = [], total: LedgerTotals? = nil) -> LedgerDashboard {
        LedgerDashboard(totals: total ?? totals(1000, events: 10, priced: 8, usd: 12.5), sessionCount: 4, projectCount: projects.count,
                        medianSpeed: nil, medianFirstTokenMS: nil, series: series, projects: projects, models: models,
                        sources: sources, recentSessions: [])
    }

    private static let snapshots: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "build/verification/share")

    func testBuilderRanksModelsAndMarksPartialPricing() {
        let models = [group("a", 700), group("b", 200), group("c", 50), group("d", 30), group("e", 20), group("z", 0)]
        let data = ShareCardBuilder.make(dashboard: dashboard(models: models), filter: UsageFilter(), daily: [:],
                                         earliest: nil, projectName: nil)
        XCTAssertEqual(data.tokens, 1000)
        XCTAssertEqual(data.models.items.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(data.models.items.map(\.share), [0.7, 0.2, 0.05])
        XCTAssertEqual(data.models.otherCount, 2)
        XCTAssertEqual(data.models.otherShare, 0.05, accuracy: 1e-9)
        XCTAssertEqual(data.cost?.hasPrefix("≥ "), true)
        XCTAssertEqual(data.coverage, SharePercent.text(0.8))
        XCTAssertEqual(data.composition.map(\.share), [0.5, 0.25, 0.25, 0])
        XCTAssertEqual(data.insight, String(localized: "\(SharePercent.text(0.7)) 的 token 来自 \("a")"))
        XCTAssertEqual(data.periodCode, "30d")
        XCTAssertTrue(data.fileName.hasPrefix("TokenDog-") && data.fileName.hasSuffix("-30d.png"), data.fileName)
    }

    func testEmptyPeriodHasNoTokensOrCost() {
        var empty = LedgerTotals()
        empty.events = 0
        let data = ShareCardBuilder.make(dashboard: dashboard(models: [], total: empty), filter: UsageFilter(), daily: [:],
                                         earliest: nil, projectName: nil)
        XCTAssertNil(data.tokens)
        XCTAssertNil(data.cost)
        XCTAssertEqual(data.tokensShort, "—")
        XCTAssertTrue(data.models.isEmpty)
        XCTAssertTrue(data.trend.isEmpty)
        XCTAssertEqual(data.insight, String(localized: "这段时间还没有可计量的用量"))
    }

    func testProjectNamesStayHiddenUnlessEnabled() {
        var filter = UsageFilter()
        filter.project = "/Users/someone/Secret"
        filter.source = .codex
        let data = ShareCardBuilder.make(dashboard: dashboard(models: [group("a", 10)], projects: [group("p", 10, name: "Secret")]),
                                         filter: filter, daily: [:], earliest: nil, projectName: "/Users/someone/Secret")
        let hidden = data.filterLine(showsProjects: false) ?? ""
        XCTAssertTrue(hidden.contains("Codex"))
        XCTAssertFalse(hidden.contains("Secret"))
        XCTAssertTrue(hidden.contains(String(localized: "已按项目筛选")))
        XCTAssertTrue(data.filterLine(showsProjects: true)?.contains("Secret") == true)
        XCTAssertFalse(data.filterLine(showsProjects: true)?.contains("/Users") == true)
        var options = ShareCardOptions()
        XCTAssertNil(ShareCardContext(data: data, options: options).projects)
        options.showsProjects = true
        XCTAssertEqual(ShareCardContext(data: data, options: options).projects?.items.first?.name, "Secret")
        options.size = .square
        XCTAssertNil(ShareCardContext(data: data, options: options).projects)
    }

    func testPeriodLabelsForPresetsCustomAndFocusedDays() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 14, hour: 10)))
        let day = Date.FormatStyle(date: .numeric, time: .omitted, locale: AppLanguage.locale, calendar: calendar)
        var filter = UsageFilter()
        filter.preset = .today
        let today = try XCTUnwrap(filter.interval(now: now, calendar: calendar))
        XCTAssertEqual(ShareCardBuilder.periodRange(today, calendar: calendar), now.formatted(day))
        filter.preset = .week
        let week = try XCTUnwrap(filter.interval(now: now, calendar: calendar))
        let start = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 8)))
        XCTAssertEqual(ShareCardBuilder.periodRange(week, calendar: calendar), start.formatted(day) + " – " + now.formatted(day))
        XCTAssertEqual(ShareCardBuilder.periodCode(filter), "7d")
        filter.focusedDate = DateInterval(start: start, duration: 86400)
        XCTAssertEqual(ShareCardBuilder.periodTitle(filter), String(localized: "所选日期"))
        XCTAssertEqual(ShareCardBuilder.periodCode(filter), "day")
        filter.focusedDate = DateInterval(start: start, duration: 3600)
        XCTAssertEqual(ShareCardBuilder.periodTitle(filter), String(localized: "所选小时"))
        XCTAssertEqual(ShareCardBuilder.periodRange(nil, calendar: calendar), "—")
        filter = UsageFilter()
        filter.preset = .all
        XCTAssertEqual(ShareCardBuilder.periodCode(filter), "all")
    }

    func testTrendFillsEmptyBucketsAndActiveDaysCountKnownUsage() throws {
        let calendar = Calendar.current
        let now = Date.now
        var filter = UsageFilter()
        filter.preset = .week
        let interval = try XCTUnwrap(filter.interval(now: now, calendar: calendar))
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: interval.start) }
        let series = [LedgerSeriesPoint(date: days[1], key: "", totals: totals(50)),
                      LedgerSeriesPoint(date: days[4], key: "", totals: totals(100))]
        let daily = [days[1]: totals(50), days[4]: totals(100), days[5]: LedgerTotals()]
        let data = ShareCardBuilder.make(dashboard: dashboard(models: [group("a", 150)], series: series), filter: filter,
                                         daily: daily, earliest: nil, projectName: nil, now: now)
        XCTAssertEqual(data.trend, [0, 0.5, 0, 0, 1, 0, 0])
        XCTAssertEqual(data.trendBucket, .day)
        XCTAssertEqual(data.activeDays, 2)
        XCTAssertEqual(data.spanDays, 7)
        filter.preset = .today
        let today = ShareCardBuilder.make(dashboard: dashboard(models: [group("a", 150)]), filter: filter,
                                          daily: daily, earliest: nil, projectName: nil, now: now)
        XCTAssertNil(today.activeDays)
        XCTAssertEqual(today.trendBucket, .hour)
    }

    func testInsightPriority() {
        var data = ShareCardData()
        data.tokens = 100
        data.cacheHitRate = "80%"
        data.sessions = "3"
        data.requests = "9"
        var cached = LedgerTotals()
        cached.input = 10
        cached.cacheRead = 90
        data.models.items = [ShareRank(id: "m", name: "m", share: 0.65, tokens: 65)]
        XCTAssertEqual(ShareCardBuilder.insight(data, totals: cached), String(localized: "\(SharePercent.text(0.65)) 的 token 来自 \("m")"))
        data.models.items = [ShareRank(id: "m", name: "m", share: 0.4, tokens: 40)]
        XCTAssertEqual(ShareCardBuilder.insight(data, totals: cached), String(localized: "缓存命中率 \("80%")，大部分输入来自缓存"))
        let plain = LedgerTotals()
        (data.activeDays, data.spanDays) = (25, 30)
        XCTAssertEqual(ShareCardBuilder.insight(data, totals: plain), String(localized: "\(30.formatted(.number.locale(AppLanguage.locale))) 天里有 \(25.formatted(.number.locale(AppLanguage.locale))) 天在用 AI 编程"))
        data.activeDays = 5
        data.tools.items = [ShareRank(id: "codex", name: "Codex", share: 0.6, tokens: 60), ShareRank(id: "dsh", name: "DSH", share: 0.4, tokens: 40)]
        XCTAssertEqual(ShareCardBuilder.insight(data, totals: plain), String(localized: "\(2.formatted(.number.locale(AppLanguage.locale))) 个工具并用，\("Codex") 用量最多"))
        data.tools.items = []
        XCTAssertEqual(ShareCardBuilder.insight(data, totals: plain), String(localized: "\("m") 领先，占 \(SharePercent.text(0.4))"))
        data.models.items = []
        XCTAssertEqual(ShareCardBuilder.insight(data, totals: plain), String(localized: "\("3") 个会话，\("9") 次请求"))
    }

    func testPalettesKeepReadableContrast() {
        for style in ShareCardStyle.allCases {
            for accent in ShareAccent.allCases {
                let p = SharePalette(style: style, accent: accent)
                let grounds = style == .receipt ? [p.surface] : [p.background, p.backgroundEnd] + (style == .terminal ? [p.surface] : [])
                for ground in grounds {
                    for (name, ink) in [("ink", p.ink), ("muted", p.muted), ("accent", p.accent)] {
                        let ratio = SharePalette.contrast(ink, ground)
                        XCTAssertGreaterThanOrEqual(ratio, 4.5, "\(style) \(accent) \(name) \(String(ground, radix: 16)) \(ratio)")
                    }
                }
            }
        }
    }

    func testEveryStyleRendersAtExportSizeAndIgnoresAppTheme() async throws {
        let store = try await workspaceFixture()
        let loaded = await store.loadShareCardData()
        let data = try XCTUnwrap(loaded)
        XCTAssertFalse(data.toolBreakdown.first?.models.isEmpty ?? true, "打开面板时应补查工具下的模型")
        XCTAssertNotNil(data.tokens)
        XCTAssertFalse(data.models.isEmpty)
        XCTAssertFalse(data.tools.isEmpty)
        try FileManager.default.createDirectory(at: Self.snapshots, withIntermediateDirectories: true)
        let appearance = AppearanceSettings.shared
        let saved = (appearance.pack, appearance.accentChoice, appearance.mode)
        defer { (appearance.pack, appearance.accentChoice, appearance.mode) = saved }
        for style in ShareCardStyle.allCases {
            for size in ShareCardSize.allCases {
                var options = ShareCardOptions()
                options.style = style
                options.size = size
                options.name = "Demo"
                options.showsProjects = true
                (appearance.pack, appearance.accentChoice, appearance.mode) = (.standard, .blue, .light)
                try await Task.sleep(for: .milliseconds(120))
                let first = try ShareCardExport.image(data, options: options)
                XCTAssertEqual(first.width, Int(size.points.width * 2))
                XCTAssertEqual(first.height, Int(size.points.height * 2))
                (appearance.pack, appearance.accentChoice, appearance.mode) = (.absolutely, .rose, .dark)
                try await Task.sleep(for: .milliseconds(120))
                let second = try ShareCardExport.image(data, options: options)
                XCTAssertLessThanOrEqual(maxDifference(first, second), 2, "\(style) \(size)")
                let name = "\(AppLanguage.current)-\(style.rawValue)-\(size.rawValue).png"
                try ShareCardExport.png(data, options: options).write(to: Self.snapshots.appending(path: name))
            }
        }
        var options = ShareCardOptions()
        options.accent = .teal
        XCTAssertGreaterThan(maxDifference(try ShareCardExport.image(data, options: options), try ShareCardExport.image(data, options: ShareCardOptions())), 40)
    }

    func testCopyWritesPNGAndTIFF() async throws {
        let store = try await workspaceFixture()
        let data = try XCTUnwrap(store.shareCardData())
        let pasteboard = NSPasteboard(name: .init("TokenDog.share.test." + UUID().uuidString))
        defer { pasteboard.releaseGlobally() }
        try ShareCardExport.copy(data, options: ShareCardOptions(), to: pasteboard)
        let png = try XCTUnwrap(pasteboard.data(forType: .png))
        XCTAssertEqual(NSBitmapImageRep(data: png)?.pixelsWide, 2160)
        XCTAssertNotNil(pasteboard.data(forType: .tiff))
        XCTAssertEqual(Array(png.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        if #available(macOS 15.2, *) {
            let shared = try await ShareCardImage(data: data, options: ShareCardOptions()).exported(as: .png)
            XCTAssertEqual(NSBitmapImageRep(data: shared)?.pixelsHigh, 2700)
        }
    }

    func testOptionsPersistAndSheetRenders() async throws {
        let suite = "TokenDog.test.share." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ShareCardOptions.load(from: defaults), ShareCardOptions())
        var options = ShareCardOptions()
        options.style = .terminal
        options.size = .square
        options.accent = .amber
        options.showsCost = false
        options.name = "  someone  "
        options.save(to: defaults)
        XCTAssertEqual(ShareCardOptions.load(from: defaults), options)
        XCTAssertEqual(options.displayName, "someone")
        defaults.set(Data(#"{"style":"neon","size":"square","accent":"rose","name":"old","showsCost":false,"showsModels":true,"showsTools":true,"showsProjects":true,"showsTrend":false,"showsInsight":true}"#.utf8), forKey: "share.options")
        let legacy = ShareCardOptions.load(from: defaults)
        XCTAssertEqual([legacy.style.rawValue, legacy.size.rawValue, legacy.accent.rawValue], ["neon", "square", "rose"], "旧版设置应保留")
        XCTAssertEqual([legacy.showsCost, legacy.showsProjects, legacy.showsTrend, legacy.showsMoreStats, legacy.showsToolModels], [false, true, false, true, true])
        XCTAssertEqual(legacy.rankBasis, .tokens)

        let store = try await workspaceFixture()
        let host = NSHostingView(rootView: ShareCardSheet(store: store).environment(\.locale, AppLanguage.locale))
        let size = CGSize(width: 800, height: 700)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(800))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try FileManager.default.createDirectory(at: Self.snapshots, withIntermediateDirectories: true)
        try bitmap.representation(using: .png, properties: [:])?.write(to: Self.snapshots.appending(path: "\(AppLanguage.current)-sheet.png"))
        if AppLanguage.current != "ko" {
            let labels = try visibleLabels(in: host).map(\.0).joined()
            XCTAssertTrue(labels.contains(String(localized: "拷贝图片")), labels)
        }
    }

    func testLongValuesRenderInEveryStyle() throws {
        var data = ShareCardData()
        data.periodTitle = String(localized: "自定义")
        data.periodRange = "2025/11/15 – 2026/11/14"
        data.periodCode = "custom"
        data.tokens = 12_345_678_901
        data.tokensShort = ShortFormat.tokens(12_345_678_901)
        data.tokensExact = 12_345_678_901.formatted(.number.locale(AppLanguage.locale))
        data.cost = "≥ $12,345.67 / ¥88,888.00"
        data.costNotes = [String(localized: "暂用 \("2026-10") 汇率")]
        data.coverage = SharePercent.text(0.613)
        data.cacheHitRate = SharePercent.text(0.912)
        data.composition = [0.3, 0.1, 0.55, 0.05].enumerated().map { ShareSlice(label: [String(localized: "输入"), String(localized: "输出"), String(localized: "缓存读取"), String(localized: "缓存写入")][$0.offset], share: $0.element) }
        let long = ["claude-opus-4-6-20261101-thinking-extended-preview", "gpt-6.1-codex-max-high-reasoning", "deepseek-v4-reasoner"]
        data.models.items = long.enumerated().map { ShareRank(id: $0.element, name: $0.element, share: [0.41, 0.33, 0.12][$0.offset], tokens: 1) }
        (data.models.otherCount, data.models.otherShare) = (12, 0.14)
        data.tools.items = ["DeepSeek Harness", "Factory Droid", "Devin Desktop"].map { ShareRank(id: $0, name: $0, share: 0.3, tokens: 1) }
        data.projects.items = ["一个非常非常长的项目名称用于检查截断", "Northwind-Platform-Monorepo", "Atlas"].map { ShareRank(id: $0, name: $0, share: 0.2, tokens: 1) }
        data.trend = (0..<60).map { Double(($0 * 37) % 11) / 10 }
        (data.sessions, data.requests, data.activeProjects) = ("12,345", "1,234,567", "88")
        (data.activeDays, data.spanDays) = (300, 365)
        data.filters = ["DeepSeek Harness", "deepseek-v4-reasoner", "GLM Coding Plan"]
        data.projectFilter = "Northwind-Platform-Monorepo"
        data.insight = String(localized: "\(SharePercent.text(0.41)) 的 token 来自 \(long[0])")
        (data.streakDays, data.dailyAverage, data.peakDay) = (300, "≥ $12,345.67", "11/05 · 1.23B")
        (data.failedRequests, data.outcomesPartial, data.unpricedRequests, data.medianSpeed) = (12_345, true, 123_456, "1,234 tok/s")
        (data.inputTokens, data.outputTokens, data.cacheReadTokens) = ("1.23B", "456M", "9.87B")
        data.toolBreakdown = data.tools.items.map { tool in
            ShareToolBreakdown(tool: ShareRank(id: tool.id, name: tool.name, share: tool.share, tokens: 9_876_543_210, cost: "≥ $12,345.67"),
                               models: long.map { ShareRank(id: $0, name: $0, share: 0.3, tokens: 1_234_567_890, cost: "¥88,888.00") }, otherCount: 9)
        }
        data.generatedAt = .now
        try FileManager.default.createDirectory(at: Self.snapshots, withIntermediateDirectories: true)
        for style in ShareCardStyle.allCases {
            for size in ShareCardSize.allCases {
                var options = ShareCardOptions()
                (options.style, options.size, options.showsProjects) = (style, size, true)
                options.name = String(repeating: "W", count: 40)
                let image = try ShareCardExport.image(data, options: options)
                XCTAssertEqual(image.height, Int(size.points.height * 2))
                try ShareCardExport.png(data, options: options).write(to: Self.snapshots.appending(path: "\(AppLanguage.current)-stress-\(style.rawValue)-\(size.rawValue).png"))
            }
        }
    }

    func testExtraStatsToolBreakdownAndCostRanking() throws {
        let calendar = Calendar.current
        let now = Date.now
        var filter = UsageFilter()
        filter.preset = .week
        let interval = try XCTUnwrap(filter.interval(now: now, calendar: calendar))
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: interval.start) }
        let daily = [days[0]: totals(10), days[2]: totals(20), days[3]: totals(90), days[4]: totals(30), days[6]: LedgerTotals()]
        var cheap = group("codex", 700), pricey = group("cursor", 300)
        cheap = LedgerGroup(displayName: "codex", key: "codex", totals: totals(700, usd: 1), sessionCount: 1, lastActive: nil, mainModel: nil, sources: [], unpricedReasons: [:])
        pricey = LedgerGroup(displayName: "cursor", key: "cursor", totals: totals(300, usd: 9), sessionCount: 1, lastActive: nil, mainModel: nil, sources: [], unpricedReasons: [:])
        var whole = totals(1000, events: 10, priced: 8, usd: 10)
        whole.known = 10
        let board = dashboard(models: [group("gpt", 700), group("glm", 300)], sources: [cheap, pricey], total: whole)
        let toolModels = ["codex": [group("gpt", 600), group("mini", 60), group("nano", 30), group("pico", 10)], "cursor": [group("glm", 300)]]
        let data = ShareCardBuilder.make(dashboard: board, filter: filter, daily: daily, earliest: nil, projectName: nil,
                                         toolModels: toolModels, outcomes: LedgerOutcomeCounts(completed: 5, failed: 2, cancelled: 1), now: now)
        XCTAssertEqual(data.streakDays, 3, "第 3–5 天连续")
        XCTAssertTrue(data.peakDay?.hasSuffix(ShortFormat.tokens(90)) == true, data.peakDay ?? "")
        XCTAssertEqual(data.unpricedRequests, 2)
        XCTAssertEqual(data.failedRequests, 2)
        XCTAssertTrue(data.outcomesPartial, "8 个有结果的请求少于 10 个请求")
        XCTAssertNotNil(data.dailyAverage)
        XCTAssertEqual(data.tools.items.map(\.id), ["codex", "cursor"])
        XCTAssertEqual(data.costTools.items.map(\.id), ["cursor", "codex"], "按金额排名时 Cursor 在前")
        XCTAssertEqual(data.toolBreakdown.first?.models.map(\.id), ["gpt", "mini", "nano"])
        XCTAssertEqual(data.toolBreakdown.first?.otherCount, 1)
        XCTAssertEqual(data.costToolBreakdown.first?.id, "cursor")
        var options = ShareCardOptions()
        let context = ShareCardContext(data: data, options: options)
        XCTAssertEqual(context.tools?.items.first?.detail, "gpt", "工具附主要模型")
        XCTAssertEqual(context.extraStats.map(\.label).first, String(localized: "连续使用"))
        options.showsToolModels = false
        options.showsMoreStats = false
        options.rankBasis = .cost
        let plain = ShareCardContext(data: data, options: options)
        XCTAssertNil(plain.tools?.items.first?.detail)
        XCTAssertTrue(plain.extraStats.isEmpty)
        XCTAssertEqual(plain.tools?.items.first?.id, "cursor")
        XCTAssertEqual(plain.toolBreakdown.first?.id, "cursor")
    }

    private func maxDifference(_ a: CGImage, _ b: CGImage) -> Int {
        let x = NSBitmapImageRep(cgImage: a), y = NSBitmapImageRep(cgImage: b)
        guard x.bytesPerRow * x.pixelsHigh == y.bytesPerRow * y.pixelsHigh, let p = x.bitmapData, let q = y.bitmapData else { return 255 }
        if memcmp(p, q, x.bytesPerRow * x.pixelsHigh) == 0 { return 0 }
        var result = 0
        for i in 0..<(x.bytesPerRow * x.pixelsHigh) { result = max(result, abs(Int(p[i]) - Int(q[i]))) }
        return result
    }
}
