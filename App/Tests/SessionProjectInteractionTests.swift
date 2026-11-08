import AppKit
import SwiftUI
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class SessionProjectInteractionTests: XCTestCase {
    func testProjectsOpenTheirOwnSessionRecordsAndCanReturnToWholeSession() async throws {
        let previousAliases = DemoMode.defaults.object(forKey: "projectAliases")
        defer { DemoMode.defaults.set(previousAliases, forKey: "projectAliases") }
        let folder = FileManager.default.temporaryDirectory.appending(path: "TokenDog-session-projects-" + UUID().uuidString)
        let url = folder.appending(path: "ledger.sqlite")
        let service = try TokenDogService(databaseURL: url)
        removeFixture(folder, after: service)
        let db = try UsageLedger(url: url)
        let now = Date.now.addingTimeInterval(-90)
        let title = "Workbench session"
        func event(_ id: String, _ session: String, _ project: String, _ output: Int) -> UsageEvent {
            UsageEvent(id: id, source: .dsh, sessionID: session, project: project, model: "deepseek-flash",
                       provider: "deepseek", timestamp: now, input: 120, output: output, durationMS: 1000)
        }
        try db.upsert([event("alpha-1", "work", "Atlas", 70), event("alpha-2", "work", "Atlas", 80),
                       event("beta", "work", "Boreal", 55), event("outside", "other", "Atlas", 180)])
        try db.syncSessions([.init(source: .dsh, id: "work", title: title),
                             .init(source: .dsh, id: "other", title: "Review session")], source: .dsh)
        let store = DesktopStore()
        try await store.useDemonstrationService(service)
        store.page = .sessions
        let host = NSHostingView(rootView: MainWindow(store: store, quotaCenter: QuotaCenter(demoState: .empty)))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1150, height: 750),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(250))

        func labels() throws -> [String] { try visibleLabels(in: host).map(\.0) }
        func requestTable(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            return view.subviews.lazy.compactMap(requestTable).first
        }
        func verifyRequests(_ expected: Int) async throws {
            for _ in 0..<40 {
                if requestTable(in: host)?.numberOfRows == expected { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTFail("请求表应有 \(expected) 行，实际显示 \(try labels())")
        }
        func tap(_ label: String, in view: NSView? = nil, window target: NSWindow? = nil) async throws {
            let text = try visibleLabels(in: view ?? host)
            let point = try XCTUnwrap(text.first { $0.0.localizedCaseInsensitiveContains(label) }?.1,
                                     "缺少可点击文字 \(label)，当前显示 \(text.map(\.0))")
            try click(point, in: target ?? window)
            try await Task.sleep(for: .milliseconds(280))
        }
        XCTAssertEqual(store.librarySection, .sessions)
        try await tap(title)
        try await verifyRequests(3)
        try await tap("返回列表")
        let tabLabels = try visibleLabels(in: host)
        let projectTab = try XCTUnwrap(tabLabels.first { $0.0 == "项目" }?.1)
        try click(projectTab, in: window)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(store.librarySection, .projects)
        try await tap("Atlas")
        XCTAssertEqual(store.selectedProject, "Atlas")
        try await tap(title)
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let snapshot = NSImage(size: host.bounds.size)
        snapshot.addRepresentation(image)
        let attachment = XCTAttachment(image: snapshot)
        attachment.name = "session-projects"
        attachment.lifetime = .keepAlways
        add(attachment)

        XCTAssertEqual(store.selectedSession?.id, "work")
        XCTAssertEqual(store.selectedProject, "Atlas")
        try await verifyRequests(2)
        XCTAssertTrue(try labels().contains { $0.contains(title) })
        XCTAssertTrue(try labels().contains { $0.lowercased().contains("390 token") })
        let detailBitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: detailBitmap)
        let detailImage = NSImage(size: host.bounds.size)
        detailImage.addRepresentation(detailBitmap)
        let detailAttachment = XCTAttachment(image: detailImage)
        detailAttachment.name = "project-scoped-session-heading"
        detailAttachment.lifetime = .keepAlways
        add(detailAttachment)
        try await tap("整场会话")
        XCTAssertNil(store.selectedProject)
        XCTAssertTrue(try labels().contains { $0.contains("TPM") || $0.contains("首 token") })
        try await verifyRequests(3)
        try await tap("返回列表")
        XCTAssertEqual(store.librarySection, .sessions)
        let tabs = try visibleLabels(in: host)
        try click(try XCTUnwrap(tabs.first { $0.0 == "项目" }?.1), in: window)
        try await Task.sleep(for: .milliseconds(300))
        try await tap("Atlas")
        try await tap("更改归属")
        let sheet = try XCTUnwrap(window.attachedSheet)
        let sheetView = try XCTUnwrap(sheet.contentView)
        XCTAssertTrue(try visibleLabels(in: sheetView).contains { $0.0.contains("更改项目归属") })
        func editableField(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap(editableField).first
        }
        let field = try XCTUnwrap(editableField(sheetView))
        XCTAssertTrue(sheet.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Atlas Renamed", replacementRange: editor.selectedRange())
        try await tap("保存", in: sheetView, window: sheet)
        for _ in 0..<60 where window.attachedSheet != nil || store.selectedProject != "alias:Atlas Renamed" {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(store.selectedProject, "alias:Atlas Renamed")

    }
}
