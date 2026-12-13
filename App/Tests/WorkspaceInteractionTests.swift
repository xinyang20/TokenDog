import AppKit
import SwiftUI
import TokenDogCore
import Vision
import XCTest
@testable import TokenDog

@MainActor extension XCTestCase {
    func visibleLabels(in view: NSView) throws -> [(String, CGPoint)] {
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

    func visibleLabelPoint(_ text: String, in view: NSView) throws -> CGPoint? {
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([request])
        let found = (request.results ?? []).compactMap { observation in observation.topCandidates(1).first.map { (observation, $0) } }
        let exact = found.first { $0.1.string.replacingOccurrences(of: " ", with: "") == text }
        guard let (observation, candidate) = exact ?? found.first(where: { $0.1.string.contains(text) }) else { return nil }
        let range = candidate.string.range(of: text) ?? candidate.string.startIndex..<candidate.string.endIndex
        let bounds = try candidate.boundingBox(for: range)?.boundingBox ?? observation.boundingBox
        let point = CGPoint(x: bounds.midX * view.bounds.width,
                            y: (view.isFlipped ? 1 - bounds.midY : bounds.midY) * view.bounds.height)
        return view.convert(point, to: nil)
    }

    func scrollViews(in view: NSView) -> [NSScrollView] {
        ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrollViews(in: $0) }
    }

    /// The scroll view with the tallest content, which is the request list on a page that shows one.
    func tallestList(in view: NSView) -> NSScrollView? {
        scrollViews(in: view).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }
    }

    func scroll(_ list: NSScrollView, to offset: CGFloat) {
        list.contentView.scroll(to: CGPoint(x: 0, y: offset))
        list.reflectScrolledClipView(list.contentView)
    }

    func click(_ point: CGPoint, in window: NSWindow) throws {
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
        }
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        window.sendEvent(try event(.leftMouseDown))
    }

}

@MainActor final class WorkspaceInteractionTests: XCTestCase {
    func testSummarySwitchesUnitsAndExactCountInPlace() async throws {
        let store = try await workspaceFixture()
        let data = try XCTUnwrap(store.query.dashboard)
        let original = NumberDisplay.shared.units
        defer { NumberDisplay.shared.units = original }
        let host = NSHostingView(rootView: UsageSummaryBanner(data: data))
        let window = NSWindow(contentRect: .init(x: 80, y: 80, width: 850, height: 210),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        func locate(_ value: String) async throws -> CGPoint {
            try await Task.sleep(for: .milliseconds(160))
            let labels = try visibleLabels(in: host)
            return try XCTUnwrap(labels.first { $0.0.replacingOccurrences(of: " ", with: "") == value }?.1,
                                 "未找到 \(value)：\(labels.map(\.0))")
        }
        NumberDisplay.shared.units = .international
        let compact = try await locate(data.totals.tokenText)
        try click(compact, in: window)
        let exact = try await locate(data.totals.tokens.formatted())
        NumberDisplay.shared.units = .chinese
        _ = try await locate(data.totals.tokens.formatted())
        try click(exact, in: window)
        _ = try await locate(data.totals.tokenText)
        NumberDisplay.shared.units = .international
        _ = try await locate(data.totals.tokenText)
    }

    private func verifyPeriodSpeed(in window: NSWindow, view: NSView, store: DesktopStore) async throws {
        let labels = try visibleLabels(in: view)
        let speed = try XCTUnwrap(labels.first { $0.0.contains("中位数") || $0.0.contains("tok/s") }?.1, "总览未显示速度入口：\(labels.map(\.0))")
        let previous = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        try click(speed, in: window)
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

    func testSessionShowsLocalConversationAndHidesItWhenSourceIsDisabled() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let url = folder.appending(path: "synthetic.sqlite")
        let service = try TokenDogService(databaseURL: url)
        removeFixture(folder, after: service)
        let db = try UsageLedger(url: url)
        try db.upsert([UsageEvent(id: "one", source: .codex, sessionID: "chat", timestamp: .now, input: 12, output: 8)])
        let log = folder.appending(path: "rollout-chat.jsonl")
        try Data("""
            {"type":"session_meta","payload":{"id":"chat"}}
            {"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Synthetic question"}],"internal_chat_message_metadata_passthrough":{"content_item_kinds":["user.text"]}}}
            {"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"Synthetic answer"}],"internal_chat_message_metadata_passthrough":{"content_item_kinds":["unknown"]}}}
            """.utf8).write(to: log)
        let previous = ["enabledSources", "sourcePaths"].map { ($0, DemoMode.defaults.object(forKey: $0)) }
        defer { for (key, value) in previous { DemoMode.defaults.set(value, forKey: key) } }
        let store = DesktopStore()
        store.scans.setLocation(.codex, log)
        store.scans.enable(.codex, true)
        try await store.useDemonstrationService(service)
        store.page = .sessions
        store.selectedSession = .init(source: .codex, id: "chat")
        let host = NSHostingView(rootView: MainWindow(store: store, quotaCenter: QuotaCenter(demoState: .empty)))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1160, height: 820), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(400))
        let messages = try visibleLabels(in: host).map(\.0).joined(separator: " ")
        XCTAssertTrue(messages.contains("Synthetic question") && messages.contains("Synthetic answer"), messages)
        store.scans.enable(.codex, false)
        try await Task.sleep(for: .milliseconds(180))
        let disabled = try visibleLabels(in: host).map(\.0).joined(separator: " ")
        XCTAssertTrue(disabled.contains("请求明细") && !disabled.contains("Synthetic answer"), disabled)
    }

    func testLongSessionHeaderRemainsLegibleAboveScrolledRequests() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "TokenDog-session-title-" + UUID().uuidString)
        let file = folder.appending(path: "synthetic.sqlite")
        let service = try TokenDogService(databaseURL: file)
        removeFixture(folder, after: service)
        let db = try UsageLedger(url: file)
        let now = Date.now
        let title = "Verify readable session title " + String(repeating: "long synthetic session name ", count: 36)
        try db.upsert((0..<150).map { i in
            UsageEvent(id: "\(i)", source: .codex, sessionID: "long", timestamp: now.addingTimeInterval(-Double(i)),
                       input: 100, output: 50)
        })
        try db.syncSessions([.init(source: .codex, id: "long", title: title)], source: .codex)
        let store = DesktopStore()
        try await store.useDemonstrationService(service)
        store.page = .sessions
        store.selectedSession = .init(source: .codex, id: "long")
        let host = NSHostingView(rootView: MainWindow(store: store, quotaCenter: QuotaCenter(demoState: .empty)))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1090, height: 760),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(300))
        let list = try XCTUnwrap(tallestList(in: host))
        XCTAssertGreaterThan(try XCTUnwrap(list.documentView).frame.height, 50 * 44, "请求表应有超过 50 行")
        scroll(list, to: 50 * 44.7)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertGreaterThan(list.contentView.bounds.minY, 2_000)
        let labels = try visibleLabels(in: host)
        XCTAssertTrue(labels.contains { $0.0.lowercased().contains("readable session title") }, "滚动请求后应仍能读出标题首行")
        XCTAssertLessThanOrEqual(labels.filter { $0.0.lowercased().contains("synthetic session") }.count, 2)
        XCTAssertTrue(labels.contains { $0.0.contains("请求明细") })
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
        for page in [Page.sessions,.models,.quota,.dashboard] {
            let labels = try visibleLabels(in: host)
            let target = try XCTUnwrap(labels.first { $0.1.x < 160 && $0.0.contains(page.title) },
                                       "侧栏未显示 \(page.title)：\(labels.filter { $0.1.x < 160 }.map(\.0))")
            try click(target.1, in: window)
            try await Task.sleep(for: .milliseconds(250))
            XCTAssertEqual(store.page, page)
            if page == .models {
                let shown = try visibleLabels(in: host)
                XCTAssertTrue(shown.contains { $0.1.x < 160 && $0.0.contains("请求分析") })
                XCTAssertTrue(shown.contains { $0.0.contains("全部工具") })
                let scroll = try XCTUnwrap(scrollViews(in: host).max { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
                let viewport = scroll.convert(scroll.bounds, to: host)
                XCTAssertGreaterThan(viewport.height, 100)
                XCTAssertTrue(host.bounds.insetBy(dx: -1, dy: -1).contains(viewport))
            }
            if page == .sessions {
                store.sessionGrouping = .time
                try await Task.sleep(for: .milliseconds(220))
                let list = try visibleLabels(in: host)
                let recent = try XCTUnwrap(store.query.dashboard?.recentSessions).map { $0.displayTitle.replacingOccurrences(of: " ", with: "").lowercased() }
                let open = try XCTUnwrap(list.first { item in
                    let text = item.0.replacingOccurrences(of: " ", with: "").lowercased()
                    return recent.contains { text.contains(String($0.prefix(6))) }
                }, String(describing: list))
                try click(open.1, in: window)
                try await Task.sleep(for: .milliseconds(250))
                XCTAssertNotNil(store.selectedSession)
                let detail = try visibleLabels(in: host)
                XCTAssertTrue(detail.contains { $0.0.contains("首 token") || $0.0.contains("TPM") }, "未显示会话速度")
                let back = try XCTUnwrap(detail.first { $0.0.contains("返回列表") })
                try click(back.1, in: window)
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertNil(store.selectedSession)
            }
        }
        try await verifyPeriodSpeed(in: window, view: host, store: store)
    }
}
