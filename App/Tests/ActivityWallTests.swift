import AppKit
import SwiftUI
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class ActivityWallTests: XCTestCase {
    func testResizingKeepsTheRenderedDaySquareAndSelectable() async throws {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        let day = try XCTUnwrap(calendar.date(byAdding: .day, value: -182, to: today))
        var data: [Date: LedgerTotals] = [:]
        for offset in -364...0 {
            let date = try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: today))
            var total = LedgerTotals()
            total.known = 1
            total.tokens = date == day ? 1000 : 1
            data[date] = total
        }
        var clicked: Date?
        let wall = ActivityWall(data: data, dollars: false, selected: nil) { clicked = $0 }
        let host = NSHostingView(rootView: wall.background(Color.white).environment(\.colorScheme, .light))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 350),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        for width in [520, 900, 1400] {
            window.setContentSize(NSSize(width: width, height: 350))
            try await Task.sleep(for: .milliseconds(180))
            host.layoutSubtreeIfNeeded()
            XCTAssertEqual(host.bounds.width, CGFloat(width), accuracy: 1)
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let snapshot = NSImage(size: host.bounds.size)
            snapshot.addRepresentation(bitmap)
            let attachment = XCTAttachment(image: snapshot)
            attachment.name = "activity-wall-\(width)"
            attachment.lifetime = .keepAlways
            add(attachment)
            let cell = try XCTUnwrap(highUsageCell(in: bitmap), "未找到高用量日期，窗口宽度 \(width)")
            XCTAssertGreaterThan(cell.width, 5)
            XCTAssertEqual(cell.width, cell.height, accuracy: 1, "窗口宽度 \(width)，实际尺寸 \(cell.size)")
            print("用量墙 \(width) pt · 方格 \(Int(cell.width)) × \(Int(cell.height)) px")
            let x = cell.midX * host.bounds.width / CGFloat(bitmap.pixelsWide)
            let fromTop = cell.midY * host.bounds.height / CGFloat(bitmap.pixelsHigh)
            let point = host.convert(NSPoint(x: x, y: host.isFlipped ? fromTop : host.bounds.height - fromTop), to: nil)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
            }
            clicked = nil
            NSApp.postEvent(try event(.leftMouseUp), atStart: true)
            window.sendEvent(try event(.leftMouseDown))
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertEqual(clicked, day, "窗口宽度 \(width)，点击了绘制方格的中心")
        }
    }

    // The only high-usage day precedes the legend on the x-axis. Measure the painted
    // horizontal and vertical diameters through its centre, avoiding rounded corners.
    private func highUsageCell(in bitmap: NSBitmapImageRep) -> CGRect? {
        func isHighUsage(_ x: Int, _ y: Int) -> Bool {
            guard x >= 0, x < bitmap.pixelsWide, y >= 0, y < bitmap.pixelsHigh,
                  let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            return color.alphaComponent > 0.9 && color.redComponent < 0.5 && color.blueComponent - color.redComponent > 0.17
        }
        for x in stride(from: 0, to: bitmap.pixelsWide, by: 5) {
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 5) where isHighUsage(x, y) {
                var top = y, bottom = y
                while isHighUsage(x, top - 1) { top -= 1 }
                while isHighUsage(x, bottom + 1) { bottom += 1 }
                let midY = (top + bottom) / 2
                var left = x, right = x
                while isHighUsage(left - 1, midY) { left -= 1 }
                while isHighUsage(right + 1, midY) { right += 1 }
                let midX = (left + right) / 2
                top = midY
                bottom = midY
                while isHighUsage(midX, top - 1) { top -= 1 }
                while isHighUsage(midX, bottom + 1) { bottom += 1 }
                return CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1)
            }
        }
        return nil
    }
}
