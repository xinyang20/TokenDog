import AppKit
import SwiftUI
import XCTest

@testable import TokenDog

@MainActor final class DesktopEntrypointTests: XCTestCase {
    func testBackgroundCalendarAndWakeNotificationsRefreshTheLedgerWithMenuOpen() async throws {
        let store = try await workspaceFixture()
        let panel = NSHostingView(rootView: StatusPanel(store: store, quotas: QuotaCenter(demoState: .empty)))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 332, height: 560),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = panel
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        let workspace = NSWorkspace.shared.notificationCenter
        for (center, notification) in [(NotificationCenter.default, Notification.Name.NSCalendarDayChanged),
                                       (.default, .NSSystemTimeZoneDidChange),
                                       (workspace, NSWorkspace.didWakeNotification)] {
            let before = store.revision
            await Task.detached {
                center.post(name: notification, object: nil)
            }.value
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while store.revision == before && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertGreaterThan(store.revision, before, notification.rawValue)
        }
    }

    func testChoicesDefaultOffAndReloadIndependently() {
        let defaults = DemoMode.defaults
        let keys = ["islandEnabled", "menuBarEnabled", "menuShowsTokens", "refreshOnOpen", "hideDockIcon"]
        let original = keys.map { defaults.object(forKey: $0) }
        for key in keys { defaults.removeObject(forKey: key) }
        defer {
            for (key, value) in zip(keys, original) { defaults.set(value, forKey: key) }
        }
        // Older installations can have a number-display preference without opting into the entry point.
        defaults.set(true, forKey: "menuShowsTokens")
        let store = DesktopStore()
        XCTAssertTrue(store.refreshOnOpen)
        XCTAssertFalse(store.hideDockIcon)
        store.refreshOnOpen = false
        store.hideDockIcon = true
        XCTAssertFalse(DesktopStore().refreshOnOpen)
        XCTAssertTrue(DesktopStore().hideDockIcon)
        XCTAssertFalse(store.islandEnabled)
        XCTAssertFalse(store.menuBarEnabled)
        defaults.set(true, forKey: "islandEnabled")
        XCTAssertTrue(DesktopStore().islandEnabled)
        XCTAssertFalse(DesktopStore().menuBarEnabled)
        store.islandEnabled = false
        for (menu, island) in [(true, false), (true, true), (false, true), (false, false)] {
            store.menuBarEnabled = menu
            store.islandEnabled = island
            let reloaded = DesktopStore()
            XCTAssertEqual(reloaded.menuBarEnabled, menu)
            XCTAssertEqual(reloaded.islandEnabled, island)
        }
        XCTAssertTrue(defaults.bool(forKey: "menuShowsTokens"))
    }

    private var menuBarActive: Bool {
        // AppKit keeps a backing NSStatusBarButton window after removal.
        // The application's extras menu reports only items actually inserted.
        NSApp.accessibilityExtrasMenuBar() != nil
    }

    private var islandActive: Bool {
        NSApp.windows.contains { $0.isVisible && $0.identifier?.rawValue == "TokenDog.Island" }
    }

    private func waitForMenuBar(_ inserted: Bool) async throws {
        for _ in 0..<40 {
            if menuBarActive == inserted { return }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    private func scrollingPane(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, let document = scroll.documentView,
           document.frame.height > scroll.contentView.bounds.height + 1 {
            return scroll
        }
        for child in view.subviews {
            if let scroll = scrollingPane(in: child) { return scroll }
        }
        return nil
    }

    private func clickLabel(_ label: String, in window: NSWindow) async throws {
        let host = try XCTUnwrap(window.contentView)
        func location() throws -> CGPoint? {
            let labels = try visibleLabels(in: host).map { ($0.0.replacingOccurrences(of: " ", with: ""), $0.1) }
            return labels.first { $0.0 == label }?.1 ?? labels.first { $0.0.contains(label) }?.1
        }
        var point = try location()
        if point == nil, let scroll = scrollingPane(in: host), let document = scroll.documentView {
            let clip = scroll.contentView
            let maximum = max(0, document.frame.height - clip.bounds.height)
            let step = max(1, clip.bounds.height * 0.65)
            for offset in stride(from: 0, through: maximum + step, by: step) {
                clip.scroll(to: CGPoint(x: 0, y: min(offset, maximum)))
                scroll.reflectScrolledClipView(clip)
                try await Task.sleep(for: .milliseconds(100))
                point = try location()
                if point != nil { break }
            }
        }
        try click(XCTUnwrap(point, "在实际设置页面中没有找到 \(label)"), in: window)
        try await Task.sleep(for: .milliseconds(350))
    }

    func testSettingsInsertAndRemoveActualMenuItemAndIslandPanel() async throws {
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("需要 macOS 窗口服务") }
        let windowsBefore = Set(NSApp.windows.filter(\.isVisible).map(\.windowNumber))
        let appMenu = try XCTUnwrap(NSApp.mainMenu?.items.first?.submenu)
        let index = try XCTUnwrap(appMenu.items.firstIndex { $0.keyEquivalent == "," })
        appMenu.performActionForItem(at: index)
        try await Task.sleep(for: .milliseconds(450))
        let settings = try XCTUnwrap(NSApp.windows.first { $0.isVisible && !windowsBefore.contains($0.windowNumber) && $0.frame.width >= 800 })
        defer { settings.close() }
        try await clickLabel("显示", in: settings)
        let host = try XCTUnwrap(settings.contentView)
        XCTAssertFalse(menuBarActive)
        let originalConfiguration = MenuBarConfiguration.load(from: DemoMode.defaults)
        defer {
#if DEBUG
            MenuTestScene.store?.menuConfiguration = originalConfiguration
#endif
            originalConfiguration.save(to: DemoMode.defaults)
        }
        let inlineLabels = try visibleLabels(in: host).map(\.0).joined().replacingOccurrences(of: " ", with: "")
        for title in ["图标", "指标排列", "第一项", "第二项"] {
            XCTAssertTrue(inlineLabels.contains(title), "关闭菜单栏时应能直接在显示页看到 \(title)：\(inlineLabels)")
        }
        try await clickLabel(originalConfiguration.stacked ? "单行" : "上下两行", in: settings)
        var edited = originalConfiguration
        edited.stacked.toggle()
        XCTAssertEqual(MenuBarConfiguration.load(from: DemoMode.defaults), edited)
        XCTAssertNil(settings.attachedSheet)
        XCTAssertFalse(menuBarActive, "预先配置指标不应开启系统菜单栏入口")
        let appearance = AppearanceSettings.shared
        let originalPack = appearance.pack, originalMode = appearance.mode
        let originalAccent = appearance.accentChoice
        defer { appearance.pack = originalPack; appearance.mode = originalMode; appearance.accentChoice = originalAccent }
        try await clickLabel("紫罗兰", in: settings)
        XCTAssertEqual(appearance.accentChoice, .violet)
        XCTAssertEqual(DemoMode.defaults.string(forKey: "accentChoice"), AccentChoice.violet.rawValue)
        try await clickLabel("深色", in: settings)
        XCTAssertEqual(NSApp.appearance?.name, .darkAqua)
        try await clickLabel("Absolutely", in: settings)
        XCTAssertEqual(appearance.pack, .absolutely)
        XCTAssertEqual(appearance.accentChoice, .violet)
        try await clickLabel("随主题", in: settings)
        XCTAssertEqual(appearance.accentChoice, .automatic)
        try await clickLabel("跟随系统", in: settings)
        XCTAssertNil(NSApp.appearance)
        try await clickLabel("浅色", in: settings)
        XCTAssertEqual(NSApp.appearance?.name, .aqua)
        XCTAssertFalse(menuBarActive)
        XCTAssertFalse(islandActive)
        try await clickLabel("菜单栏入口", in: settings)
        try await waitForMenuBar(true)
        XCTAssertTrue(menuBarActive, "菜单栏图标应实际出现")
        XCTAssertEqual(MenuBarConfiguration.load(from: DemoMode.defaults), edited)
        XCTAssertFalse(islandActive)
        try await clickLabel("显示灵动岛", in: settings)
        XCTAssertTrue(menuBarActive)
        XCTAssertTrue(islandActive, "灵动岛面板应实际出现")
        try await clickLabel("菜单栏入口", in: settings)
        try await waitForMenuBar(false)
        XCTAssertFalse(menuBarActive, "关闭菜单栏后系统状态项应移除")
        XCTAssertEqual(MenuBarConfiguration.load(from: DemoMode.defaults), edited, "关闭入口应保留图标、排列和两个指标位")
        XCTAssertTrue(islandActive)
        try await clickLabel("显示灵动岛", in: settings)
        XCTAssertFalse(menuBarActive)
        XCTAssertFalse(islandActive)
        XCTAssertTrue(settings.isVisible)
    }
}
