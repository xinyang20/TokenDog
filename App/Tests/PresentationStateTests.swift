import AppKit
import SwiftUI
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class PresentationStateTests: XCTestCase {
    func testAllFivePagesHaveLoadingEmptyAndFailureStates() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "TokenDog-presentation-\(UUID())")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let service = try TokenDogService(databaseURL: root.appending(path: "synthetic.sqlite"))
        for phase in [QueryPhase.loading, .empty, .failed] {
            let store = DesktopStore(demonstrationPhase: phase)
            try await store.useDemonstrationService(service)
            XCTAssertEqual(store.query.phase, phase)
            let quotas = QuotaCenter(demoState: DemoMode.State(rawValue: phase.rawValue))
            for page in Page.allCases {
                store.page = page
                let name = ["dashboard","projects","sessions","models","quota"][Page.allCases.firstIndex(of: page)!]
                try await capture(MainWindow(store: store, quotaCenter: quotas), name: "\(phase.rawValue)-\(name)")
            }
        }
        for dark in [false, true] {
            try await capture(QuotaView(center: QuotaCenter(demoState: .ready)), name: "\(dark ? "dark" : "light")-quota", dark: dark)
        }
    }

    private func capture<V: View>(_ view: V, name: String, dark: Bool = false) async throws {
        let frame = NSRect(x: 0, y: 0, width: 1140, height: 740)
        let host = NSHostingView(rootView: view.frame(width: frame.width, height: frame.height)
            .environment(\.colorScheme, dark ? .dark : .light))
        let window = NSWindow(contentRect: frame, styleMask: [.titled,.closable,.resizable], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = host
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(130))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let result = NSImage(size: host.bounds.size)
        result.addRepresentation(bitmap)
        let attachment = XCTAttachment(image: result)
        attachment.name = "R4-" + name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
