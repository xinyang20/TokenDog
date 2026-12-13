import AppKit
import SwiftUI
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class SessionProjectInteractionTests: XCTestCase {
    func testReviewVisibilityPersistsAndUpdatesSessionList() async throws {
        let key = "sessions.hideCodexAutoReview"
        let old = DemoMode.defaults.object(forKey: key)
        defer { DemoMode.defaults.set(old, forKey: key) }
        DemoMode.defaults.removeObject(forKey: key)
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let url = folder.appending(path: "ledger.sqlite")
        let service = try TokenDogService(databaseURL: url)
        removeFixture(folder, after: service)
        let ledger = try UsageLedger(url: url)
        for (id, title, model) in [("normal", "Human chat", "gpt-6-sol"), ("audit", "Guardian check", "codex-auto-review")] {
            try ledger.upsert([.init(id: id, source: .codex, sessionID: id, model: model, timestamp: .now, reportedTotal: 20)])
            try ledger.syncSessions([.init(source: .codex, id: id, title: title)], source: .codex)
        }
        let store = DesktopStore()
        XCTAssertFalse(store.hidesCodexAutoReview)
        try await store.useDemonstrationService(service)
        let previousGrouping = store.sessionGrouping
        defer { store.sessionGrouping = previousGrouping }
        store.sessionGrouping = .time
        let host = NSHostingView(rootView: SessionsView(store: store))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1000, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        for hidden in [false, true, false] {
            store.hidesCodexAutoReview = hidden
            XCTAssertEqual(DesktopStore().hidesCodexAutoReview, hidden)
            try await Task.sleep(for: .milliseconds(350))
            let labels = try visibleLabels(in: host).map(\.0).joined(separator: " ")
            XCTAssertTrue(labels.contains("Human chat"), labels)
            XCTAssertEqual(labels.contains("Guardian check"), !hidden, labels)
        }
    }

    func testPagingShowsTotalsAndPageWindow() async throws {
        XCTAssertEqual(PagingControls.slots(page: 0, pages: 5), [0, 1, 2, 3, 4])
        XCTAssertEqual(PagingControls.slots(page: 0, pages: 20), [0, 1, 2, 3, 4, 5, -2, 19])
        XCTAssertEqual(PagingControls.slots(page: 10, pages: 20), [0, -1, 8, 9, 10, 11, 12, -2, 19])
        XCTAssertEqual(PagingControls.slots(page: 19, pages: 20), [0, -1, 14, 15, 16, 17, 18, 19])
        XCTAssertEqual([0, 1, 100, 101, 205].map { PagingControls.lastPage(total: $0, pageSize: 100) }, [0, 0, 0, 1, 2])
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let url = folder.appending(path: "ledger.sqlite")
        let service = try TokenDogService(databaseURL: url)
        removeFixture(folder, after: service)
        let ledger = try UsageLedger(url: url)
        let now = Date.now.addingTimeInterval(-600)
        try ledger.upsert((0..<205).map {
            UsageEvent(id: "e\($0)", source: .dsh, sessionID: "s\($0)", model: "deepseek-flash", timestamp: now.addingTimeInterval(Double($0)), reportedTotal: 10)
        })
        let store = DesktopStore()
        try await store.useDemonstrationService(service)
        let previousGrouping = store.sessionGrouping
        defer { store.sessionGrouping = previousGrouping }
        store.sessionGrouping = .time
        let host = NSHostingView(rootView: SessionsView(store: store))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1000, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        func waitFor(_ parts: String...) async throws {
            for _ in 0..<40 {
                let text = try visibleLabels(in: host).map { $0.0.filter { !$0.isWhitespace } }
                if text.contains(where: { line in parts.allSatisfy(line.contains) }) { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTFail("缺少 \(parts)，当前显示 \(try visibleLabels(in: host).map(\.0))")
        }
        try await waitFor("第1/3页", "共205项")
        let next = try XCTUnwrap(try visibleLabels(in: host).first { $0.0 == "下一页" }?.1)
        try click(next, in: window)
        try await waitFor("第2/3页", "共205项")
    }

    func testProjectSectionsAndRequestTableNavigation() async throws {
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
        let previousGrouping = store.sessionGrouping
        defer { store.sessionGrouping = previousGrouping }
        store.sessionGrouping = .time
        store.page = .sessions
        let host = NSHostingView(rootView: MainWindow(store: store, quotaCenter: QuotaCenter(demoState: .empty)))
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 1150, height: 750),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(250))

        func labels() throws -> [String] { try visibleLabels(in: host).map(\.0) }
        // Every request of this fixture used the same model, so its name appears once in each row below the header.
        func requestRows() throws -> (rows: Int, titles: Set<String>) {
            let found = try visibleLabels(in: host).filter { $0.1.x > 200 }
            guard let header = found.first(where: { $0.0 == "模型" }) else { return (0, []) }
            let titles = found.filter { abs($0.1.y - header.1.y) < 16 }.map { $0.0.filter { !$0.isWhitespace } }
            return (found.filter { $0.0 == "deepseek-flash" && $0.1.y < header.1.y }.count, Set(titles))
        }
        let columns = ["时间", "模型", "输入", "窗口占用", "缓存命中率", "估值"]
        func verifyRequests(_ expected: Int) async throws {
            for _ in 0..<40 {
                let shown = try requestRows()
                let counted = try labels().contains { $0.filter { !$0.isWhitespace }.contains("共\(expected)项") }
                // The name that orders the list carries an arrow, which the text recognition reads as one more character.
                if shown.rows == expected, counted, columns.allSatisfy({ column in shown.titles.contains { $0.hasPrefix(column) } }) { return }
                try await Task.sleep(for: .milliseconds(50))
            }
            XCTFail("请求表应有 \(expected) 行和列名 \(columns)，实际显示 \(try labels())")
        }
        func tap(_ label: String, in view: NSView? = nil, window target: NSWindow? = nil) async throws {
            let text = try visibleLabels(in: view ?? host)
            let point = try XCTUnwrap(text.first { $0.0.localizedCaseInsensitiveContains(label) }?.1,
                                     "缺少可点击文字 \(label)，当前显示 \(text.map(\.0))")
            try click(point, in: target ?? window)
            try await Task.sleep(for: .milliseconds(280))
        }
        let filter = store.filter
        try await tap(title)
        try await verifyRequests(3)
        try await tap("返回列表")
        try await tap("按项目")
        XCTAssertEqual(store.sessionGrouping, .project)
        XCTAssertEqual(DesktopStore().sessionGrouping, .project)
        XCTAssertFalse(try labels().contains(title))
        try await tap("Atlas")
        try await tap(title)
        XCTAssertEqual(store.selectedSession?.id, "work")
        try await verifyRequests(3)
        try await tap("返回列表")
        XCTAssertTrue(try labels().contains(where: { $0.contains(title) }))
        XCTAssertEqual(store.filter, filter)
        try await tap("Atlas")
        XCTAssertFalse(try labels().contains(where: { $0.contains(title) }))
        store.openSessions(from: .dashboard, group: .project, project: "Boreal")
        try await Task.sleep(for: .milliseconds(350))
        XCTAssertTrue(try labels().contains(where: { $0.contains(title) }))
        XCTAssertEqual(store.filter, filter)
        try await tap("返回总览")
        XCTAssertEqual(store.page, .dashboard)
        store.openSidebar(.requests)
        try await Task.sleep(for: .milliseconds(300))
        try await verifyRequests(4)
        store.openSidebar(.sessions)
        try await Task.sleep(for: .milliseconds(300))
        func openActions() async throws -> (NSWindow,NSView) {
            let shown = try labels()
            let point = try XCTUnwrap(visibleLabelPoint("项目操作", in: host), "缺少项目操作，实际显示 \(shown)")
            try click(point, in: window)
            try await Task.sleep(for: .milliseconds(250))
            for popup in NSApp.windows where popup.isVisible {
                if let view = popup.contentView, view.bounds.width > 5, view.bounds.height > 5,
                   view.bitmapImageRepForCachingDisplay(in: view.bounds) != nil,
                   try visibleLabels(in: view).contains(where: { $0.0.contains("只看该项目") }) {
                    return (popup, view)
                }
            }
            XCTFail("项目操作弹窗未出现在测试宿主窗口树中，点击位置 \(point)")
            throw CocoaError(.coderInvalidValue)
        }
        let (popup, menu) = try await openActions()
        try await tap("只看该项目", in: menu, window: popup)
        let assigned = try XCTUnwrap(store.filter.project)
        let (secondPopup, secondMenu) = try await openActions()
        try await tap("更改归属", in: secondMenu, window: secondPopup)
        let sheet = try XCTUnwrap(window.attachedSheet)
        let sheetView = try XCTUnwrap(sheet.contentView)
        func editable(_ view: NSView) -> NSTextField? {
            if let field = view as? NSTextField, field.isEditable { return field }
            return view.subviews.lazy.compactMap(editable).first
        }
        let field = try XCTUnwrap(editable(sheetView))
        XCTAssertTrue(sheet.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText("Reassigned", replacementRange: editor.selectedRange())
        try await tap("保存", in: sheetView, window: sheet)
        for _ in 0..<40 where store.filter.project == assigned { try await Task.sleep(for: .milliseconds(40)) }
        XCTAssertEqual(store.filter.project, "alias:Reassigned")
        store.filter = filter
        store.openSessions(from: .requests, session: .init(source: .dsh, id: "work"))
        try await Task.sleep(for: .milliseconds(250))
        try await tap("返回请求分析")
        XCTAssertEqual(store.page, .requests)
        XCTAssertEqual(store.filter, filter)
    }
}
