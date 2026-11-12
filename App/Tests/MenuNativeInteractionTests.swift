import AppKit
import SwiftUI
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class MenuNativeInteractionTests: XCTestCase {
    private func wait<T>(_ message: @autoclosure () -> String, for read: () -> T?) async throws -> T {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(4)
        while clock.now < deadline {
            if let value = read() { return value }
            try await Task.sleep(for: .milliseconds(70))
        }
        return try XCTUnwrap(read(), message())
    }

    private func snapshot(_ view: NSView) throws -> NSImage {
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let image = NSImage(size: view.bounds.size)
        image.addRepresentation(bitmap)
        return image
    }

    private func attach(_ view: NSView, _ name: String) throws {
        attach(try snapshot(view), name)
    }

    private func attach(_ image: NSImage, _ name: String) {
        let attachment = XCTAttachment(image: image)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func attachWindowPair(_ panel: NSWindow, _ popover: NSWindow) throws {
        let elements = try [panel, popover].map { window in
            let view = try XCTUnwrap(window.contentView)
            let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
            return (try snapshot(view), rect)
        }
        let union = elements[0].1.union(elements[1].1).integral
        let composite = NSImage(size: union.size, flipped: false) { _ in
            for (image, rect) in elements {
                image.draw(in: rect.offsetBy(dx: -union.minX, dy: -union.minY))
            }
            return true
        }
        attach(composite, "屏幕边缘宿主与原生气泡-按实测位置合成")
    }

    private func statusButton(in view: NSView) -> NSStatusBarButton? {
        if let button = view as? NSStatusBarButton { return button }
        for child in view.subviews {
            if let button = statusButton(in: child) { return button }
        }
        return nil
    }

    private func statusButton() -> NSStatusBarButton? {
        guard NSApp.accessibilityExtrasMenuBar() != nil else { return nil }
        for window in NSApp.windows where window.isVisible {
            if let content = window.contentView, let button = statusButton(in: content) { return button }
        }
        return nil
    }

    func testRealMenuItemSwitchAndLayouts() async throws {
#if DEBUG
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("需要 macOS 窗口服务") }
        let store = try await wait("未找到测试应用的主场景") { MenuTestScene.store }
        let originalConfiguration = store.menuConfiguration
        let originalEnabled = store.menuBarEnabled
        let originalDefaults = ["menuBar.configuration.v1", "menuBarEnabled"].map { ($0, DemoMode.defaults.object(forKey: $0)) }
        defer {
            store.menuConfiguration = originalConfiguration
            store.menuBarEnabled = originalEnabled
            for (key, value) in originalDefaults { DemoMode.defaults.set(value, forKey: key) }
        }
        store.menuBarEnabled = false
        _ = try await wait("菜单开关关闭后状态项应移除") {
            NSApp.accessibilityExtrasMenuBar() == nil ? true : nil
        }
        let folder = FileManager.default.temporaryDirectory.appending(path: "TokenDog-menu-ui-" + UUID().uuidString)
        let url = folder.appending(path: "test.sqlite")
        let service = try TokenDogService(databaseURL: url)
        removeFixture(folder, after: service)
        let ledger = try UsageLedger(url: url)
        try ledger.upsert([UsageEvent(id: "ui", source: .codex, sessionID: "fixture", model: "gpt-5.3-codex",
                                      provider: "openai", timestamp: .now, input: 0, output: 87_535_714, cacheRead: 0, cacheWrite: 0)])
        store.menuConfiguration = MenuBarConfiguration()
        store.menuBarEnabled = true
        let button = try await wait("菜单开关开启后应有实际状态栏按钮") { statusButton() }
        // Only replace the status totals query input. The app's dashboard service and source paths remain its own.
        func apply(_ configuration: MenuBarConfiguration, named name: String) async throws -> CGFloat {
            store.menuConfiguration = configuration
            store.menuTotals.reload(service: service, metrics: configuration.metrics, revision: store.revision)
            if !configuration.metrics.isEmpty {
                _ = try await wait("合成账本查询未完成") {
                    store.menuTotals.values.values.contains { $0.tokens == 87_535_714 && $0.usdEvents > 0 } ? true : nil
                }
            }
            try await Task.sleep(for: .milliseconds(300))
            try attach(button, "系统状态项-" + name)
            return button.bounds.width
        }
        let initialWidth = try await apply(.init(), named: "默认")
        let pair = MenuBarConfiguration(icon: .dog, first: .tokens(.today, nil), second: .dollars(.week, nil))
        let horizontalWidth = try await apply(pair, named: "单行长数字")
        var stacked = pair
        stacked.stacked = true
        let stackedWidth = try await apply(stacked, named: "双行长数字")
        let iconWidth = try await apply(.init(icon: .paw, first: nil), named: "纯爪印")
        XCTAssertGreaterThan(horizontalWidth, stackedWidth, "同一组读数在单行下应更宽")
        XCTAssertGreaterThan(initialWidth, iconWidth, "默认应实际显示今日 token")
        XCTAssertGreaterThan(stackedWidth, iconWidth, "双行状态项应容得下数字")

#else
        throw XCTSkip("真实菜单场景测试使用 Debug 宿主")
#endif
    }

    func testHostedHomeButtonReusesAndReopensTheRealDashboardScene() async throws {
#if DEBUG
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("需要 macOS 窗口服务") }
        let store = try await wait("未找到主场景") { MenuTestScene.store }
        let environment = try await wait("未获取主场景的窗口环境") { MenuTestScene.environment }
        func dashboards() -> [NSWindow] {
            NSApp.windows.filter { $0.isVisible && $0.identifier?.rawValue == "dashboard" }
        }
        let wasOpen = !dashboards().isEmpty
        let originalPage = store.page
        defer {
            store.page = originalPage
            if !wasOpen { dashboards().forEach { $0.close() } }
        }
        environment.openWindow(id: "dashboard")
        let initial = try await wait("测试启动时应能找到主窗口") { dashboards().first }
        // openWindow is read-only in EnvironmentValues. Install the real scene environment in this
        // independent NSHostingView so the production house button dispatches to the app's Window.
        let host = NSHostingView(rootView: StatusPanel(store: store, quotas: QuotaCenter(demoState: .empty))
            .environment(\.self, environment).fixedSize())
        let panel = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                             styleMask: [.titled], backing: .buffered, defer: false)
        panel.contentView = host
        defer { panel.orderOut(nil); panel.contentView = nil }

        for startClosed in [false, true] {
            store.page = .models
            if startClosed {
                initial.close()
                _ = try await wait("关闭后应暂时没有可见主窗口") { dashboards().isEmpty ? true : nil }
            }
            panel.makeKeyAndOrderFront(nil)
            try await Task.sleep(for: .milliseconds(200))
            panel.setContentSize(host.fittingSize)
            host.layoutSubtreeIfNeeded()
            try attach(host, startClosed ? "主页按钮点击前-主窗已关闭" : "主页按钮点击前-主窗已打开")
            // The primary button occupies the leading 72 pt of the panel footer. One in-window
            // mouse click exercises the button action, without calling store.page or openWindow here.
            let point = CGPoint(x: 46, y: host.isFlipped ? host.bounds.maxY - 30 : host.bounds.minY + 30)
            try click(host.convert(point, to: nil), in: panel)
            _ = try await wait("未命中主页按钮。点击 \(point)，面板 \(host.bounds)，页面 \(store.page)，主窗原先关闭 \(startClosed)") {
                store.page == .dashboard ? true : nil
            }
            // A locally delivered NSEvent can leave the entire XCTest app inactive. Its windows
            // still have a verifiable order. Assert key-window status whenever the app has focus.
            let actual = try await wait("主页按钮已选中总览，主窗原先关闭 \(startClosed)，可见主窗数 \(dashboards().count)，窗口顺序 \(NSApp.orderedWindows.map { $0.identifier?.rawValue ?? $0.className })，宿主活动 \(NSApp.isActive)") {
                let windows = dashboards()
                guard windows.count == 1, let dashboard = windows.first else { return nil as NSWindow? }
                let front = NSApp.orderedWindows.first { $0.isVisible && ($0 === dashboard || $0 === panel) }
                return front === dashboard && (!NSApp.isActive || dashboard.isKeyWindow) ? dashboard : nil
            }
            if !startClosed { XCTAssertTrue(initial === actual, "应复用原先显示模型页的主窗口") }
            try attach(try XCTUnwrap(actual.contentView), startClosed ? "主页按钮-重开主窗" : "主页按钮-复用主窗")
        }
#else
        throw XCTSkip("真实窗口路由测试使用 Debug 宿主")
#endif
    }

    func testHostedMenuPeriodAndNativeQuotaPopoverDismissal() async throws {
        guard !NSScreen.screens.isEmpty else { throw XCTSkip("需要 macOS 窗口服务") }
        let oldPeriod = DemoMode.defaults.object(forKey: "menuPanelPeriod")
        defer { DemoMode.defaults.set(oldPeriod, forKey: "menuPanelPeriod") }
        DemoMode.defaults.set(MenuPeriod.today.rawValue, forKey: "menuPanelPeriod")
        let store = try await workspaceFixture()
        let quotas = QuotaCenter(demoState: .empty)
        quotas.pinned = "go"
        quotas.applyReadingEnabled(true, for: .go)
        let now = Date.now, reset = now.addingTimeInterval(3600)
        let sample = SubscriptionWindowSample(plan: .openCodeGo, pool: .plan, scope: "test", windowKey: "fixture",
            label: "Fixture", cycle: .fiveHours, observedAt: now, resetsAt: reset, percentUsed: 37,
            cap: 100, used: 37, unit: "credits")
        try quotas.keep(.init(observedAt: now, metrics: [QuotaMetric("Fixture", 37, "%", reset)], windowSamples: [sample]),
                        key: "go", scopeOverride: sample.scope)
        let quota = try XCTUnwrap(quotas.favoriteLines(at: now, forMenu: true).first)
        XCTAssertEqual(MenuQuotaDetail(line: quota, now: now).quantities, "37 / 100 credits")
        let host = NSHostingView(rootView: StatusPanel(store: store, quotas: quotas))
        let window = NSWindow(contentRect: NSRect(x: 100, y: 120, width: 332, height: 510),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(350))

        func tapText(_ text: String) throws {
            let labels = try visibleLabels(in: host)
            let point = try XCTUnwrap(labels.first { $0.0.replacingOccurrences(of: " ", with: "").contains(text) }?.1,
                                      "找不到 \(text)，当前显示 \(labels.map(\.0))")
            try click(point, in: window)
        }
        try tapText("近7天")
        _ = try await wait("点击时段后应保存近 7 天并切换为每日用量") {
            guard DemoMode.defaults.string(forKey: "menuPanelPeriod") == MenuPeriod.week.rawValue else { return nil as Bool? }
            return (try? visibleLabels(in: host).contains { $0.0.contains("每日用量") }) == true ? true : nil
        }
        let panelFields = try visibleLabels(in: host).map(\.0).joined()
        XCTAssertTrue(panelFields.contains("重置"), panelFields)
        try attach(host, "独立宿主菜单面板-近7天")

        let previous = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        let screen = try XCTUnwrap(window.screen ?? NSScreen.main).visibleFrame
        for escape in [true, false] {
            let x = escape ? screen.minX + 8 : screen.maxX - window.frame.width - 8
            window.setFrameOrigin(CGPoint(x: x, y: screen.midY - window.frame.height / 2))
            try await Task.sleep(for: .milliseconds(150))
            let anchor = window.frame
            try tapText("Fixture")
            let popover = try await wait("点击额度行应打开新的原生气泡窗口") {
                NSApp.windows.first { $0.isVisible && !previous.contains(ObjectIdentifier($0)) && $0.className.contains("Popover") }
            }
            let content = try XCTUnwrap(popover.contentView)
            let fields = try visibleLabels(in: content).map(\.0).joined()
            XCTAssertEqual(window.frame, anchor, "气泡展开应保持宿主窗口位置")
            XCTAssertTrue(screen.insetBy(dx: -1, dy: -1).contains(popover.frame),
                          "气泡 \(popover.frame) 应位于屏幕 \(screen) 内")
            XCTAssertFalse(fields.contains("重置"), fields)
            XCTAssertTrue(fields.contains("上次成功读取"), fields)
            XCTAssertTrue(fields.contains("读数来源"), fields)
            let compactFields = fields.filter { !$0.isWhitespace }
            XCTAssertTrue(compactFields.contains("用／上限") || compactFields.contains("用/上限"), fields)
            XCTAssertTrue(compactFields.contains("37/100"), fields)
            if !escape { try attachWindowPair(window, popover) }
            if escape { try attach(content, "原生额度气泡") }
            if escape {
                let key = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: popover.windowNumber,
                    context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
                // This test hosts the popover in-process. Deliver Escape to its own window, even
                // if XCTest launched the app behind the user's current application.
                popover.sendEvent(key)
            } else {
                // Post through NSApplication so the native popover sees the outside click.
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: 3, y: 3),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0))
                    NSApp.postEvent(event, atStart: false)
                }
            }
            _ = try await wait("\(escape ? "Esc" : "点击外部")应关闭额度气泡，宿主活动 \(NSApp.isActive)，气泡 first responder=\(String(describing: popover.firstResponder))") {
                popover.isVisible ? nil : true
            }
            XCTAssertTrue(window.isVisible, "关闭子气泡应保留菜单面板")
        }
    }
}
