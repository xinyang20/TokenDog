import AppKit
import Vision
import XCTest

@testable import TokenDog

@MainActor final class DesktopEntrypointTests: XCTestCase {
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

    private func clickLabel(_ label: String, in window: NSWindow) async throws {
        let host = try XCTUnwrap(window.contentView)
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([request])
        let match = try XCTUnwrap(request.results?.first { $0.topCandidates(1).first?.string.replacingOccurrences(of: " ", with: "").contains(label) == true },
                                  "在实际设置窗口中没有找到 \(label)")
        let x = host.bounds.minX + match.boundingBox.midX * host.bounds.width
        let yFraction = host.isFlipped ? 1 - match.boundingBox.midY : match.boundingBox.midY
        let point = host.convert(NSPoint(x: x, y: host.bounds.minY + yFraction * host.bounds.height), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
        }
        NSApp.postEvent(try event(.leftMouseUp), atStart: true)
        window.sendEvent(try event(.leftMouseDown))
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
        try await clickLabel("显示菜单栏图标", in: settings)
        XCTAssertTrue(menuBarActive, "菜单栏图标应实际出现")
        XCTAssertFalse(islandActive)
        try await clickLabel("显示灵动岛", in: settings)
        XCTAssertTrue(menuBarActive)
        XCTAssertTrue(islandActive, "灵动岛面板应实际出现")
        try await clickLabel("显示菜单栏图标", in: settings)
        XCTAssertFalse(menuBarActive, "关闭菜单栏后系统状态项应移除")
        XCTAssertTrue(islandActive)
        try await clickLabel("显示灵动岛", in: settings)
        XCTAssertFalse(menuBarActive)
        XCTAssertFalse(islandActive)
        XCTAssertTrue(settings.isVisible)
    }
}
