import AppKit
import SwiftUI
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class RequestAnalyticsInteractionTests: XCTestCase {
    func testRequestPageDisplaysDistinctPercentagesAndOpensTheSelectedSession() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let database = root.appending(path: "ledger.sqlite")
        let service = try TokenDogService(databaseURL: database)
        removeFixture(root, after: service)
        let db = try UsageLedger(url: database)
        let row = UsageEvent(id: "example", source: .dsh, sessionID: "selected", project: "Notebook", model: "deepseek-flash",
                             timestamp: .now, input: 600, output: 200, cacheRead: 200, cacheWrite: 0, reasoning: 50,
                             reportedTotal: 1000, durationMS: 2000, firstTokenMS: 400, contextTokens: 1000,
                             contextWindow: 10_000)
        try db.upsert([row])
        let store = DesktopStore()
        try await store.useDemonstrationService(service)
        store.page = .requests
        let host = NSHostingView(rootView: MainWindow(store: store, quotaCenter: QuotaCenter(demoState: .empty)))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1320, height: 740), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(450))
        let labels = try visibleLabels(in: host)
        let text = labels.map(\.0).joined(separator: " ").replacingOccurrences(of: " ", with: "")
        XCTAssertTrue(text.contains("10%") && text.contains("25%"), text)
        XCTAssertTrue(text.contains("100tok/s"), text)
        let point = try XCTUnwrap(labels.first { $0.0.localizedCaseInsensitiveContains("deepseek-flash") }?.1)
        try click(point, in: window)
        try await Task.sleep(for: .milliseconds(300))
        let options = try visibleLabels(in: host)
        let link = try XCTUnwrap(options.first { $0.0.contains("查看会话") }, options.map(\.0).joined(separator: " · "))
        try click(link.1, in: window)
        try await Task.sleep(for: .milliseconds(260))
        XCTAssertEqual(store.page, .sessions)
        XCTAssertEqual(store.selectedSession, SessionSelection(source: .dsh, id: "selected"))
    }

    func testColumnNamesSortTheListAndTheInspectorFollowsTheWindowWidth() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let database = root.appending(path: "ledger.sqlite")
        let service = try TokenDogService(databaseURL: database)
        removeFixture(root, after: service)
        let now = Date.now
        func request(_ id: String, _ model: String, _ age: Double, _ output: Int) -> UsageEvent {
            UsageEvent(id: id, source: .dsh, sessionID: "sorted", project: "Notebook", model: model,
                       timestamp: now.addingTimeInterval(-age), input: 100, output: output, cacheRead: 0, cacheWrite: 0, durationMS: 1000)
        }
        try UsageLedger(url: database).upsert([request("a", "alpha-one", 30, 900), request("b", "beta-two", 20, 100), request("c", "gamma-three", 10, 500)])
        let store = DesktopStore()
        try await store.useDemonstrationService(service)
        store.page = .requests
        let host = NSHostingView(rootView: MainWindow(store: store, quotaCenter: QuotaCenter(demoState: .empty)))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1320, height: 740), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }

        // Model names from the top row down, as the list shows them.
        func models() throws -> [String] {
            try visibleLabels(in: host).filter { $0.1.x > 200 }.sorted { $0.1.y > $1.1.y }
                .compactMap { label in ["alpha", "beta", "gamma"].first { label.0.lowercased().contains($0) } }
        }
        func expect(_ order: [String], _ sort: TableSort<LedgerDetailSortKey>, file: StaticString = #filePath, line: UInt = #line) async throws {
            for _ in 0..<40 {
                if try store.requestSort == sort && models() == order { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTFail("应按 \(sort) 显示 \(order)，实际为 \(store.requestSort) \(try models())", file: file, line: line)
        }
        func clickTitle(_ title: String) throws {
            let labels = try visibleLabels(in: host)
            // The name that orders the list carries an arrow, which the text recognition reads as one more character.
            let point = try XCTUnwrap(labels.first { $0.0.hasPrefix(title) && $0.0.count <= title.count + 1 && $0.1.x > 200 }?.1,
                                      "缺少列名 \(title)：\(labels.map(\.0))")
            try click(point, in: window)
        }
        try await expect(["gamma", "beta", "alpha"], .recent)
        try clickTitle("Token")
        try await expect(["alpha", "gamma", "beta"], TableSort(key: .tokens, ascending: false))
        try clickTitle("Token")
        try await expect(["beta", "gamma", "alpha"], TableSort(key: .tokens, ascending: true))
        try clickTitle("模型")
        try await expect(["alpha", "beta", "gamma"], TableSort(key: .model, ascending: true))
        try clickTitle("时间")
        try await expect(["gamma", "beta", "alpha"], .recent)

        // The card beside the list takes a share of the page, between its bounds, at every window width.
        store.requestSelection = MeasurementRow.ID(source: .dsh, event: "b")
        var widths: [CGFloat] = []
        for width in [900.0, 1320, 1900] {
            window.setContentSize(NSSize(width: width, height: 740))
            try await Task.sleep(for: .milliseconds(350))
            host.layoutSubtreeIfNeeded()
            let frames = scrollViews(in: host).map { $0.convert($0.bounds, to: host) }.sorted { $0.minX < $1.minX }
            let list = try XCTUnwrap(frames.first), card = try XCTUnwrap(frames.last)
            XCTAssertEqual(frames.count, 2, "列表右侧应显示所选请求的明细")
            XCTAssertEqual(card.width, RequestInspector.width(in: card.maxX - list.minX), accuracy: 1, "窗口宽 \(width)")
            XCTAssertGreaterThan(list.width, 300, "窗口宽 \(width) 时列表仍应可读")
            widths.append(card.width)
        }
        XCTAssertEqual(widths[0], RequestInspector.minimumWidth, accuracy: 1)
        XCTAssertEqual(widths[2], RequestInspector.maximumWidth, accuracy: 1)
        XCTAssertTrue(widths[0] < widths[1] && widths[1] < widths[2], "\(widths)")
    }
}
