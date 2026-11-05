import AppKit
import SwiftUI
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class UsageTrendTests: XCTestCase {
    func testDailyLabelsThinAsPlotNarrowsWithoutRemovingPeriods() async throws {
        let periods = TrendRange(bucket: .day).periods(now: .now, calendar: TrendRange.calendar)
        let directory = FileManager.default.temporaryDirectory.appending(path: "TokenDogAxis-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = try UsageLedger(url: directory.appending(path: "trend.sqlite"))
        try ledger.upsert(periods.enumerated().map { i, period in
            UsageEvent(id: String(i), source: .codex, sessionID: "axis", timestamp: period.start.addingTimeInterval(60), input: 100 + i, output: i)
        })
        let points = try ledger.series(bucket: .day, by: .source)
        XCTAssertEqual(points.count, 30)
        let chart = StackedTrend(points: points, periods: periods, bucket: .day, by: .source, dollars: false) { _ in }
        let host = NSHostingView(rootView: chart.padding(12).background(.white).environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 730, height: 210), styleMask: [.resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        var counts: [Int] = []
        for width in [730, 310] {
            window.setContentSize(.init(width: width, height: 210))
            try await Task.sleep(for: .milliseconds(220))
            let labels = try visibleLabels(in: host)
            let dates = labels.filter { $0.0.range(of: #"^\d{1,2}[/.-]\d{1,2}$"#, options: .regularExpression) != nil }
                .sorted { $0.1.x < $1.1.x }
            XCTAssertGreaterThan(dates.count, 1, "未识别到日期：\(labels.map(\.0))")
            XCTAssertLessThan(dates.count, periods.count)
            for pair in zip(dates, dates.dropFirst()) { XCTAssertGreaterThan(pair.1.1.x - pair.0.1.x, 34) }
            counts.append(dates.count)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let shot = NSImage(size: host.bounds.size)
            shot.addRepresentation(bitmap)
            let attachment = XCTAttachment(image: shot)
            attachment.name = "day-axis-\(width)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        XCTAssertGreaterThan(counts[0], counts[1])
    }

    func testNaturalMonthsPreserveGapsAndClampHistoryToFourThroughTwelve() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 4, day: 15)))
        let range = TrendRange(bucket: .month)
        let months = range.periods(now: now, calendar: calendar)
        XCTAssertEqual(months.count, 12)
        XCTAssertEqual(calendar.component(.month, from: months[0].start), 5)
        XCTAssertEqual(calendar.component(.year, from: months[0].start), 2023)
        for (prior, next) in zip(months, months.dropFirst()) {
            XCTAssertEqual(prior.end, next.start)
            XCTAssertEqual(calendar.component(.day, from: next.start), 1)
        }
        XCTAssertEqual(range.visiblePeriods(months, earliest: nil).count, 4)
        XCTAssertEqual(range.visiblePeriods(months, earliest: months.last?.start).count, 4)
        XCTAssertEqual(range.visiblePeriods(months, earliest: months[5].start).count, 7)
        XCTAssertEqual(range.visiblePeriods(months, earliest: months[0].start).count, 12)
        XCTAssertEqual(range.visiblePeriods(months, earliest: months[0].start.addingTimeInterval(-86400)).count, 12)
        let leapFebruary = months[9]
        let days = TrendRange(bucket: .day, focus: leapFebruary).periods(now: now, calendar: calendar)
        XCTAssertEqual(days.count, 29)
        XCTAssertEqual(days.first?.start, leapFebruary.start)
        XCTAssertEqual(days.last?.end, leapFebruary.end)
        XCTAssertEqual(TrendRange(bucket: .day).periods(now: now, calendar: calendar).count, 30)
        XCTAssertEqual(TrendRange(bucket: .hour).periods(now: now, calendar: calendar).count, 24)
        let bounds = DateInterval(start: months[0].start, end: months[11].end)
        var filter = UsageFilter()
        filter.source = .codex
        filter.preset = .today
        let todayChart = filter.ledger(interval: bounds)
        filter.preset = .year
        XCTAssertEqual(todayChart, filter.ledger(interval: bounds))
        XCTAssertEqual(todayChart.interval, bounds)
        XCTAssertEqual(todayChart.source, .codex)
    }

    func testMonthBarCenterSelectsItsWholeMonthWithEmptyNeighbours() async throws {
        let calendar = TrendRange.calendar
        let range = TrendRange(bucket: .month)
        let months = range.visiblePeriods(range.periods(now: .now, calendar: calendar), earliest: nil)
        let expected = months[1]
        let directory = FileManager.default.temporaryDirectory.appending(path: "TokenDogTrend-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let ledger = try UsageLedger(url: directory.appending(path: "trend.sqlite"))
        try ledger.upsert([UsageEvent(id: "sample", source: .codex, sessionID: "sample",
                                    timestamp: expected.start.addingTimeInterval(3600), input: 100, output: 100)])
        let points = try ledger.series(bucket: .month, by: .source)
        var clicked: DateInterval?
        let chart = StackedTrend(points: points, periods: months, bucket: .month, by: .source, dollars: false) { clicked = $0 }
        let host = NSHostingView(rootView: chart.padding(18).background(Color.white).environment(\.colorScheme, .light))
        let frame = NSRect(x: 0, y: 0, width: 760, height: 240)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.setContentSize(frame.size)
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(260))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let shot = NSImage(size: host.bounds.size)
        shot.addRepresentation(bitmap)
        let attachment = XCTAttachment(image: shot)
        attachment.name = "UsageTrend-month"
        attachment.lifetime = .keepAlways
        add(attachment)
        // Find the blue Codex column at mid-height, separate from its legend swatch.
        let y = bitmap.pixelsHigh / 2
        let painted = (0..<bitmap.pixelsWide).filter { x in
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            return color.alphaComponent > 0.8 && color.blueComponent - color.redComponent > 0.20
        }
        let left = try XCTUnwrap(painted.first), right = try XCTUnwrap(painted.last)
        XCTAssertGreaterThan(right - left, 10)
        XCTAssertLessThanOrEqual(CGFloat(right - left + 1) * host.bounds.width / CGFloat(bitmap.pixelsWide), 25)
        let x = CGFloat(left + right) / 2 * host.bounds.width / CGFloat(bitmap.pixelsWide)
        let point = host.convert(CGPoint(x: x, y: host.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
        }
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        window.sendEvent(try event(.leftMouseDown))
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        let selectedImage = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: selectedImage)
        let centre = (left + right) / 2
        let touched = ((centre - 3)...(centre + 3)).contains { x in
            let marked = ((y - 32)...(y + 32)).filter { y in
                guard let base = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                    let current = selectedImage.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return base.blueComponent - current.blueComponent > 0.16
            }
            return marked.count > 4
        }
        XCTAssertTrue(touched, "选中指示应穿过柱子的像素中心")
        let selectionShot = NSImage(size: host.bounds.size)
        selectionShot.addRepresentation(selectedImage)
        let selectionAttachment = XCTAttachment(image: selectionShot)
        selectionAttachment.name = "UsageTrend-month-selection"
        selectionAttachment.lifetime = .keepAlways
        add(selectionAttachment)
        XCTAssertEqual(clicked, expected)
    }
}
