import SwiftUI
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class ForecastInteractionTests: XCTestCase {
    func testThreeForecastStatesAndCurveInBothAppearances() async throws {
        let store = try await workspaceFixture()
        let center = QuotaCenter(demoState: .empty)
        let now = Date.now
        for (key, plan, used, age) in [("go", SubscriptionPlan.openCodeGo, 60.0, 0.0),
                                        ("devin", .devin, 10.0, 0.0), ("glmCN", .glmDomestic, 30.0, 1200.0)] {
            center.applyReadingEnabled(true, for: try XCTUnwrap(QuotaProvider(rawValue: key)))
            for step in (0...6).reversed() {
                let time = now.addingTimeInterval(-age - Double(step * 600))
                let sample = SubscriptionWindowSample(plan: plan, pool: .plan, scope: "demo", windowKey: "fiveHours",
                    label: "5 小时", cycle: .fiveHours, observedAt: time, resetsAt: now.addingTimeInterval(10800),
                    durationMinutes: 300, percentUsed: used - Double(step))
                try center.keep(.init(observedAt: time, metrics: [.init(sample.label, used - Double(step), "%", sample.resetsAt)], windowSamples: [sample]), key: key, scopeOverride: "demo")
            }
        }
        for dark in [false, true] {
            let mode = dark ? "dark" : "light"
            let menu = host(StatusPanel(store: store, quotas: center), size: .init(width: 332, height: 560), dark: dark)
            let page = host(QuotaView(center: center), size: .init(width: 1150, height: 760), dark: dark)
            defer { for window in [menu,page] { window.orderOut(nil); window.contentView = nil } }
            try await Task.sleep(for: .milliseconds(250))
            for (name, window) in [("menu",menu), ("quota",page)] {
                let content = try XCTUnwrap(window.contentView)
                let labels = try visibleLabels(in: content).map(\.0).joined().filter { !$0.isWhitespace }
                for state in ["用完", "重置时约剩", "读数陈旧"] { XCTAssertTrue(labels.contains(state), labels) }
                try retainImage(content, "r5-\(name)-\(mode)")
            }
            menu.makeKeyAndOrderFront(nil)
            let link = try XCTUnwrap(try visibleLabels(in: XCTUnwrap(menu.contentView)).first { $0.0.contains("OpenCode") })
            let existing = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
            try click(link.1, in: menu)
            try await Task.sleep(for: .milliseconds(450))
            let popup = try XCTUnwrap(NSApp.windows.first { $0.isVisible && !existing.contains(ObjectIdentifier($0)) && $0.className.contains("Popover") })
            let content = try XCTUnwrap(popup.contentView)
            let labels = try visibleLabels(in: content).map(\.0).joined()
            XCTAssertTrue(labels.contains("每小时"), labels)
            try retainImage(content, "r5-forecast-detail-\(mode)")
            menu.orderOut(nil)
        }
    }

    private func host<V: View>(_ view: V, size: CGSize, dark: Bool) -> NSWindow {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, dark ? .dark : .light))
        let window = NSWindow(contentRect: CGRect(origin: .init(x: 40, y: 80), size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderBack(nil)
        return window
    }

    private func retainImage(_ content: NSView, _ name: String) throws {
        let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let attachment = XCTAttachment(data: try XCTUnwrap(bitmap.representation(using: .png, properties: [:])), uniformTypeIdentifier: "public.png")
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
