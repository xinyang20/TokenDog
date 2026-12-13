import AppKit
import SwiftUI
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class ModelTableStabilityTests: XCTestCase {
    func testBackgroundReloadPreservesTableScrollAndRowHeights() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "TokenDog-model-scroll-" + UUID().uuidString)
        let file = folder.appending(path: "test.sqlite")
        let service = try TokenDogService(databaseURL: file)
        removeFixture(folder, after: service)
        let ledger = try UsageLedger(url: file)
        let now = Date.now
        let events = (1...80).map { i in
            UsageEvent(id: "row-\(i)", source: .codex, sessionID: "demo", model: "demo-model-\(i)",
                       timestamp: now, input: i, output: 100)
        }
        try ledger.upsert(events + [UsageEvent(id: "priced", source: .codex, sessionID: "demo", model: "gpt-6-sol",
            provider: "openai", timestamp: now, input: 5, output: 500_000, cacheRead: 0, cacheWrite: 0)])
        let store = DesktopStore()
        try await store.useDemonstrationService(service)
        let host = NSHostingView(rootView: ModelsView(store: store))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1050, height: 650),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        // Every model row is 46 points and a separator tall, with or without the second line of a pricing gap.
        let rowHeight = 46.7
        for _ in 0..<80 where (tallestList(in: host)?.documentView?.frame.height ?? 0) < 80 * rowHeight {
            try await Task.sleep(for: .milliseconds(25))
        }
        let table = try XCTUnwrap(tallestList(in: host))
        let document = try XCTUnwrap(table.documentView)
        XCTAssertEqual(document.frame.height / rowHeight, 81, accuracy: 1)
        scroll(table, to: 70 * rowHeight - table.contentView.bounds.height)
        try await Task.sleep(for: .milliseconds(150))
        let clip = table.contentView
        let offset = clip.bounds.minY
        XCTAssertGreaterThan(offset, 0)
        for i in 0..<3 {
            if i == 2 {
                try ledger.upsert([UsageEvent(id: "refresh", source: .codex, sessionID: "demo", model: "gpt-6-sol",
                    provider: "openai", timestamp: now, input: 12, output: 16, cacheRead: 0, cacheWrite: 0)])
            }
            try await store.reload()
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertTrue(tallestList(in: host) === table)
            XCTAssertEqual(clip.bounds.minY, offset, accuracy: 1)
        }
        XCTAssertEqual(document.frame.height / rowHeight, 81, accuracy: 1)
    }
}
