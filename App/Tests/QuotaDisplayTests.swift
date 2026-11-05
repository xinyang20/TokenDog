import SwiftUI
import LocalAuthentication
import Security
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class QuotaDisplayTests: XCTestCase {
    func testAutomaticReadsDisableKeychainPrompts() throws {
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
            (-1, "已重置"), (0, "已重置"), (12, "不足1分钟"), (2520, "42分钟"),
            (8280, "2小时18分钟"), (10800, "0天3小时"), (86399, "0天23小时"),
            (86400, "1天0小时"), (190800, "2天5小时")
        ]
        for (seconds, expected) in cases {
            let reset = now.addingTimeInterval(Double(seconds))
            XCTAssertEqual(QuotaClock.remaining(until: reset, now: now), expected)
            XCTAssertTrue(QuotaClock.resetDescription(reset, now: now).contains(QuotaClock.time(reset)))
        }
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

    func testGridGivesShortAndLongCardsTheSameBounds() async throws {
        var sizes: [Int: CGSize] = [:]
        let heights: [CGFloat] = [26, 154, 67, 99]
        let layout = QuotaCardGrid {
            ForEach(heights.indices, id: \.self) { i in
                Text("方案 \(i)").frame(height: heights[i]).frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { sizes[i] = $0 }
            }
        }
        let host = NSHostingView(rootView: layout)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 850, height: 450),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertEqual(sizes.count, 4)
        let first = try XCTUnwrap(sizes[0])
        XCTAssertGreaterThanOrEqual(first.height, 154)
        for size in sizes.values { XCTAssertEqual(size, first) }
    }
}
