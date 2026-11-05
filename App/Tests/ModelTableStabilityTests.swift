import AppKit
import SwiftUI
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class ModelTableStabilityTests: XCTestCase {
    private func findTable(_ view: NSView) -> NSTableView? {
        if let table = view as? NSTableView { return table }
        return view.subviews.lazy.compactMap { self.findTable($0) }.first
    }

    func testBackgroundReloadPreservesNativeTableScrollAndRowHeights() async throws {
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
        for _ in 0..<80 where findTable(host)?.numberOfRows != 81 {
            try await Task.sleep(for: .milliseconds(25))
        }
        let table = try XCTUnwrap(findTable(host))
        XCTAssertEqual(table.numberOfRows, 81)
        table.scrollRowToVisible(70)
        try await Task.sleep(for: .milliseconds(150))
        let clip = try XCTUnwrap(table.enclosingScrollView?.contentView)
        let offset = clip.bounds.minY
        XCTAssertGreaterThan(offset, 0)
        for i in 0..<3 {
            if i == 2 {
                try ledger.upsert([UsageEvent(id: "refresh", source: .codex, sessionID: "demo", model: "gpt-6-sol",
                    provider: "openai", timestamp: now, input: 12, output: 16, cacheRead: 0, cacheWrite: 0)])
            }
            try await store.reload()
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertTrue(findTable(host) === table)
            XCTAssertEqual(clip.bounds.minY, offset, accuracy: 1)
        }
        XCTAssertEqual(table.rect(ofRow: 0).height, table.rect(ofRow: 80).height, accuracy: 1)
    }
}
