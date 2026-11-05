import AppKit
import SwiftUI
import TokenDogCore
import Vision
import XCTest
@testable import TokenDog

@MainActor final class WorkspaceInteractionTests: XCTestCase {
    private func visibleLabels(in view: NSView) throws -> [(String, CGPoint)] {
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([request])
        return (request.results ?? []).compactMap { observation in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            let bounds = observation.boundingBox
            let point = CGPoint(x: bounds.midX * view.bounds.width,
                                y: (view.isFlipped ? 1 - bounds.midY : bounds.midY) * view.bounds.height)
            return (text, view.convert(point, to: nil))
        }
    }

    private func click(_ point: CGPoint, in window: NSWindow) throws {
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
        }
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        window.sendEvent(try event(.leftMouseDown))
    }

    private func nativeTable(in view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        for child in view.subviews {
            if let table = nativeTable(in: child) { return table }
        }
        return nil
    }

    private func verifyPeriodSpeed(in window: NSWindow, view: NSView, store: DesktopStore) async throws {
        let labels = try visibleLabels(in: view)
        let speed = try XCTUnwrap(labels.first { $0.0.contains("输出速度中位数") }, "总览未显示速度入口")
        let previous = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        try click(speed.1, in: window)
        try await Task.sleep(for: .milliseconds(350))
        let visible = NSApp.windows.filter { $0.isVisible && !previous.contains(ObjectIdentifier($0)) }
        let surfaces = visible.compactMap(\.contentView) + [view]
        let (surface, popover) = try XCTUnwrap(try surfaces.lazy.map { view in (view, try self.visibleLabels(in: view).map(\.0)) }
            .first { $0.1.contains(where: { $0.contains("所选时段速度") }) }, "实际点击后未出现所选时段速度弹层")
        let bitmap = try XCTUnwrap(surface.bitmapImageRepForCachingDisplay(in: surface.bounds))
        surface.cacheDisplay(in: surface.bounds, to: bitmap)
        let snapshot = NSImage(size: surface.bounds.size)
        snapshot.addRepresentation(bitmap)
        let attachment = XCTAttachment(image: snapshot)
        attachment.name = "period-speed-popover"
        attachment.lifetime = .keepAlways
        add(attachment)
        let totals = try XCTUnwrap(store.query.dashboard?.totals)
        let tpm = try XCTUnwrap(totals.tpm)
        let text = popover.joined().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: ",", with: "")
        let speedValue = ShortFormat.speed(totals.speed).replacingOccurrences(of: " ", with: "")
        let tpmValue = tpm.formatted(.number.grouping(.never).precision(.fractionLength(0))) + "TPM"
        XCTAssertTrue(text.contains("加权输出速度") && text.contains(speedValue), "弹层未显示当前筛选的加权速度：\(popover)")
        XCTAssertTrue(text.contains(tpmValue), "弹层未显示当前筛选的 TPM：\(popover)")
    }

    func testSidebarNavigationAndSessionDrillDown() async throws {
        let store = try await workspaceFixture()
        let host = NSHostingView(rootView: MainWindow(store: store, quotaCenter: QuotaCenter(demoState: .ready)))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1180, height: 800),
                              styleMask: [.titled,.resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.setContentSize(NSSize(width: 1180, height: 800))
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(260))
        for page in [Page.projects,.sessions,.models,.quota,.dashboard] {
            let labels = try visibleLabels(in: host)
            let target = try XCTUnwrap(labels.first { $0.1.x < 160 && $0.0.contains(page.rawValue) },
                                       "侧栏未显示 \(page.rawValue)：\(labels.filter { $0.1.x < 160 }.map(\.0))")
            try click(target.1, in: window)
            try await Task.sleep(for: .milliseconds(250))
            XCTAssertEqual(store.page, page)
            if page == .projects || page == .sessions {
                let table = try XCTUnwrap(nativeTable(in: host))
                XCTAssertGreaterThan(table.numberOfRows, 0)
                table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
                try await Task.sleep(for: .milliseconds(250))
                if page == .projects {
                    XCTAssertNotNil(store.selectedProject)
                } else {
                    XCTAssertNotNil(store.selectedSession)
                    let detail = try visibleLabels(in: host)
                    XCTAssertTrue(detail.contains { $0.0.contains("首 token") || $0.0.contains("TPM") }, "未显示会话速度")
                    let back = try XCTUnwrap(detail.first { $0.0.contains("返回列表") })
                    try click(back.1, in: window)
                    try await Task.sleep(for: .milliseconds(100))
                    XCTAssertNil(store.selectedSession)
                }
            }
        }
        try await verifyPeriodSpeed(in: window, view: host, store: store)
    }
}
