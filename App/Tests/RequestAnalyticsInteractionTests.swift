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
}
