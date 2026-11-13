import AppKit
import SwiftUI
import Vision
import XCTest
@testable import TokenDog

@MainActor final class CalendarFieldTests: XCTestCase {
    func testRepeatedPeriodSelectsCalendarWeekAndMonthAcrossNewYear() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        func date(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day)))
        }
        let now = try date(2026, 1, 1)
        let end = try date(2026, 1, 2)
        var filter = UsageFilter()
        for (button, expected, start) in [(DatePreset.week, DatePreset.week, try date(2025, 12, 26)),
                                          (.week, .thisWeek, try date(2025, 12, 29)),
                                          (.week, .week, try date(2025, 12, 26)),
                                          (.month, .month, try date(2025, 12, 3)),
                                          (.month, .thisMonth, now),
                                          (.month, .month, try date(2025, 12, 3))] {
            filter.preset = button.selecting(from: filter.preset)
            XCTAssertEqual(filter.preset, expected)
            XCTAssertEqual(filter.preset.toolbarSlot, button)
            XCTAssertEqual(filter.interval(now: now, calendar: calendar), DateInterval(start: start, end: end))
        }
    }

    func testGridCoversLeapDayAndCrossesMonthAndYearBoundaries() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        func date(_ y: Int, _ m: Int, _ d: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: y, month: m, day: d)))
        }
        let leap = CalendarEditor.grid(for: try date(2024, 2, 12), calendar: calendar)
        XCTAssertEqual(leap.count, 42)
        XCTAssertEqual(leap.first, try date(2024, 1, 29))
        XCTAssertTrue(leap.contains(try date(2024, 2, 29)))
        let december = CalendarEditor.grid(for: try date(2024, 12, 8), calendar: calendar)
        XCTAssertTrue(december.contains(try date(2025, 1, 1)))
    }

    func testClockRejectsInvalidTimeFutureObservationAndDSTGap() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 3, day: 10)))
        let latest = try XCTUnwrap(calendar.date(bySettingHour: 8, minute: 5, second: 0, of: day))
        func selected(_ hour: String, _ minute: String) -> Date? {
            CalendarEditor.value(day: day, hour: hour, minute: minute, latest: latest, calendar: calendar)
        }
        XCTAssertNil(selected("02", "30"))
        XCTAssertNil(selected("08", "06"))
        XCTAssertNil(selected("24", "00"))
        XCTAssertNil(selected("08", "60"))
        XCTAssertEqual(selected("08", "05"), latest)
    }

    func testCalendarInFilterPopoverCommitsTheStartAndMovesAnEarlierEnd() async throws {
        let calendar = CalendarEditor.civilCalendar
        let today = calendar.startOfDay(for: .now)
        let earlier = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 2, day: 15)))
        let store = DesktopStore()
        store.filter.start = earlier
        store.filter.end = earlier
        let bar = NSHostingView(rootView: WindowFilterBar(store: store))
        let anchor = NSWindow(contentRect: .init(x: 200, y: 300, width: 540, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
        anchor.contentView = bar
        anchor.makeKeyAndOrderFront(nil)
        defer { anchor.orderOut(nil); anchor.contentView = nil }
        try await Task.sleep(for: .milliseconds(100))
        let previous = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        store.filter.preset = .custom
        try await Task.sleep(for: .milliseconds(250))
        let popup = try XCTUnwrap(NSApp.windows.first { $0.isVisible && !previous.contains(ObjectIdentifier($0)) })
        let content = try XCTUnwrap(popup.contentView)
        func clickText(_ text: String) throws {
            content.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
            content.cacheDisplay(in: content.bounds, to: bitmap)
            if text == "今天" {
                let preview = NSImage(size: content.bounds.size)
                preview.addRepresentation(bitmap)
                let attachment = XCTAttachment(image: preview)
                attachment.name = "date-filter"
                attachment.lifetime = .keepAlways
                add(attachment)
            }
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([request])
            let labels = (request.results ?? []).map { ($0.topCandidates(1).first?.string ?? "", $0.boundingBox) }
            let bounds = try XCTUnwrap(labels.filter { $0.0.contains(text) }.min { $0.1.midX < $1.1.midX },
                                       "未找到 \(text)，可见文本 \(labels.map(\.0))").1
            let p = CGPoint(x: bounds.midX * content.bounds.width,
                            y: (content.isFlipped ? 1 - bounds.midY : bounds.midY) * content.bounds.height)
            let location = content.convert(p, to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: popup.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            }
            NSApp.postEvent(try event(.leftMouseUp), atStart: true)
            popup.sendEvent(try event(.leftMouseDown))
        }
        try clickText("2024")
        try await Task.sleep(for: .milliseconds(200))
        try clickText("今天")
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(store.filter.start, today)
        XCTAssertEqual(store.filter.end, today)
        XCTAssertTrue(popup.isVisible)
    }
}
