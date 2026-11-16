import AppKit
import SwiftUI
@testable import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class ThemedControlsTests: XCTestCase {
    private static let snapshots: URL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appending(path: "build/verification/controls")

    private final class Box<Value>: ObservableObject {
        @Published var value: Value
        init(_ value: Value) { self.value = value }
    }

    private func show<V: View>(_ view: V, size: CGSize) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: 240, y: 320, width: size.width, height: size.height),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(Theme.background))
        window.acceptsMouseMovedEvents = true
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        return window
    }

    private func popup(_ action: () throws -> Void) async throws -> NSWindow {
        let previous = Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
        try action()
        try await Task.sleep(for: .milliseconds(350))
        return try XCTUnwrap(NSApp.windows.first { $0.isVisible && !previous.contains(ObjectIdentifier($0)) }, "下拉列表没有弹出")
    }

    private func tap(_ text: String, in window: NSWindow) throws {
        let point = try XCTUnwrap(visibleLabelPoint(text, in: XCTUnwrap(window.contentView)), "没有找到 \(text)")
        try click(point, in: window)
    }

    private func key(_ code: UInt16, in window: NSWindow) throws {
        let characters = [36: "\r", 125: "\u{F701}", 126: "\u{F700}", 123: "\u{F702}", 124: "\u{F703}"][Int(code)] ?? ""
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: code == 36 ? [] : [.function, .numericPad],
                                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                                                       characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
            window.sendEvent(event)
        }
    }

    private func save(_ view: NSView, _ name: String) throws {
        view.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        try FileManager.default.createDirectory(at: Self.snapshots, withIntermediateDirectories: true)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: Self.snapshots.appending(path: name + ".png"))
    }

    func testPickerSelectsByClickAndKeyboardAndSkipsDisabledRows() async throws {
        let box = Box("bravo")
        struct Harness: View {
            @ObservedObject var box: Box<String>
            var body: some View {
                ThemedPicker("排序", selection: $box.value, options: [
                    .init(value: "alpha", title: "Alpha"), .init(value: "bravo", title: "Bravo"),
                    .init(value: "charlie", title: "Charlie", disabled: true), .init(value: "delta", title: "Delta", separated: true),
                ]).padding(30).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        let window = show(Harness(box: box), size: CGSize(width: 420, height: 320))
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(200))
        var list = try await popup { try tap("Bravo", in: window) }
        try save(XCTUnwrap(list.contentView), "dropdown-open")
        try tap("Alpha", in: list)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(box.value, "alpha")
        XCTAssertFalse(list.isVisible, "选中后应关闭")

        list = try await popup { try tap("Alpha", in: window) }
        try tap("Charlie", in: list)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(box.value, "alpha", "不可用的行不能选中")
        XCTAssertTrue(list.isVisible, "点不可用的行不应关闭列表")
        list.makeKey()
        try await Task.sleep(for: .milliseconds(120))
        try key(125, in: list)
        try await Task.sleep(for: .milliseconds(120))
        try key(36, in: list)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(box.value, "bravo", "下方向键加回车应选中下一项")
        XCTAssertFalse(list.isVisible)
    }

    func testMenuEntersSubmenuAndRunsActions() async throws {
        let box = Box("")
        struct Harness: View {
            @ObservedObject var box: Box<String>
            var body: some View {
                ThemedMenu(title: "Actions", entries: {
                    [DropdownEntry(id: "run", title: "Run", role: .action) { box.value = "run" },
                     DropdownEntry(id: "more", title: "Nested", separated: true, children: [
                        DropdownEntry(id: "inner", title: "Inner") { box.value = "inner" }]),
                     DropdownEntry(id: "empty", title: "Empty", children: []),
                     DropdownEntry(id: "erase", title: "Erase", role: .destructive) { box.value = "erase" }]
                }) { open, hovering in DropdownField(text: "Actions", open: open, hovering: hovering).fixedSize() }
                    .padding(30).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        let window = show(Harness(box: box), size: CGSize(width: 420, height: 320))
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(200))
        var list = try await popup { try tap("Actions", in: window) }
        try tap("Empty", in: list)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(list.isVisible, "没有子项的二级列表不可进入")
        try tap("Nested", in: list)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertNil(try visibleLabelPoint("Run", in: XCTUnwrap(list.contentView)), "进入二级列表后只显示子项")
        try tap("Inner", in: list)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(box.value, "inner")
        XCTAssertFalse(list.isVisible)

        list = try await popup { try tap("Actions", in: window) }
        try save(XCTUnwrap(list.contentView), "menu-actions")
        try tap("Erase", in: list)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(box.value, "erase")
    }

    func testDistributionAndCompositionStylesKeepCardHeight() async throws {
        let store = try await workspaceFixture()
        let data = try await XCTUnwrap(store.queryService).dashboard(.init())
        let key = "dashboard.chart.model", compositionKey = "dashboard.chart.composition"
        let saved = (DemoMode.defaults.string(forKey: key), DemoMode.defaults.string(forKey: compositionKey))
        defer { DemoMode.defaults.set(saved.0, forKey: key); DemoMode.defaults.set(saved.1, forKey: compositionKey) }
        var heights: Set<CGFloat> = [], compositionHeights: Set<CGFloat> = []
        for dark in [false, true] {
            for style in DistributionChart.allCases {
                DemoMode.defaults.set(style.rawValue, forKey: key)
                let host = NSHostingView(rootView: DistributionCard(title: "模型分布", groups: data.models, dimension: .model, total: data.totals.tokens) { _ in }
                    .frame(width: 520).padding(12).background(Theme.background).environment(\.colorScheme, dark ? .dark : .light))
                host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                host.frame = CGRect(origin: .zero, size: host.fittingSize)
                heights.insert(host.fittingSize.height)
                try save(host, "distribution-\(style.rawValue)-\(dark ? "dark" : "light")")
            }
            for style in CompositionChart.allCases {
                DemoMode.defaults.set(style.rawValue, forKey: compositionKey)
                let host = NSHostingView(rootView: CompositionCard(totals: data.totals)
                    .frame(width: 520).padding(12).background(Theme.background).environment(\.colorScheme, dark ? .dark : .light))
                host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                host.frame = CGRect(origin: .zero, size: host.fittingSize)
                compositionHeights.insert(host.fittingSize.height)
                try save(host, "composition-\(style.rawValue)-\(dark ? "dark" : "light")")
            }
        }
        XCTAssertEqual(heights.count, 1, "切换图表样式不应改变卡片高度：\(heights)")
        XCTAssertEqual(compositionHeights.count, 1, "切换构成样式不应改变卡片高度：\(compositionHeights)")
    }

    func testDonutSurvivesLosingSlicesWhileAnimationIsRunning() async throws {
        let key = "dashboard.chart.model"
        let saved = DemoMode.defaults.string(forKey: key)
        defer { DemoMode.defaults.set(saved, forKey: key) }
        DemoMode.defaults.set(DistributionChart.donut.rawValue, forKey: key)
        func group(_ name: String, _ tokens: Int) -> LedgerGroup {
            var totals = LedgerTotals()
            totals.tokens = tokens
            return LedgerGroup(displayName: name, key: name, totals: totals, sessionCount: 1, lastActive: nil,
                               mainModel: nil, sources: [], unpricedReasons: [:])
        }
        struct Harness: View {
            @ObservedObject var box: Box<[LedgerGroup]>
            var body: some View {
                DistributionCard(title: "模型分布", groups: box.value, dimension: .model,
                                 total: box.value.reduce(0) { $0 + $1.totals.tokens }) { _ in }
                    .padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        let month = [group("alpha", 600), group("bravo", 300), group("charlie", 100)]
        let box = Box(month)
        let window = show(Harness(box: box), size: CGSize(width: 560, height: 300))
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .milliseconds(300))
        for _ in 0..<3 {
            withAnimation(.linear(duration: 1)) { box.objectWillChange.send() }
            try await Task.sleep(for: .milliseconds(80))
            box.value = Array(month.prefix(1))
            try await Task.sleep(for: .milliseconds(250))
            box.value = month
            try await Task.sleep(for: .milliseconds(1100))
        }
        try save(XCTUnwrap(window.contentView), "distribution-donut-after-animation")
        XCTAssertEqual(box.value.count, 3, "时段切换的动画期间少了几块，环形图仍应正常显示")
    }

    func testTreemapCoversAreaProportionallyAndDonutHitsSlices() {
        let values = [50.0, 25, 15, 10]
        let bounds = CGRect(x: 0, y: 0, width: 400, height: 200)
        let rects = Treemap.layout(values, in: bounds)
        XCTAssertEqual(rects.count, values.count)
        for (value, rect) in zip(values, rects) {
            XCTAssertEqual(rect.width * rect.height / (bounds.width * bounds.height), value / 100, accuracy: 0.001)
            XCTAssertTrue(bounds.insetBy(dx: -0.01, dy: -0.01).contains(rect))
        }
        let size = CGSize(width: 100, height: 100), fractions = [0.5, 0.25, 0.25]
        XCTAssertEqual(DonutHit.index(at: CGPoint(x: 90, y: 50), in: size, inner: 0.6, fractions: fractions), 0)
        XCTAssertEqual(DonutHit.index(at: CGPoint(x: 40, y: 95), in: size, inner: 0.6, fractions: fractions), 1)
        XCTAssertEqual(DonutHit.index(at: CGPoint(x: 10, y: 40), in: size, inner: 0.6, fractions: fractions), 2)
        XCTAssertNil(DonutHit.index(at: CGPoint(x: 50, y: 50), in: size, inner: 0.6, fractions: fractions), "中心空洞不命中")
    }

    func testBubbleFloatsOverContentWithoutChangingLayout() throws {
        let base = Color.clear.frame(width: 300, height: 90)
        let plain = NSHostingView(rootView: base)
        let floating = NSHostingView(rootView: base.hoverBubble(at: CGRect(x: 290, y: 80, width: 8, height: 8)) {
            Text("Bubble detail")
        }.padding(.top, 70).padding(.trailing, 60).background(Theme.background))
        XCTAssertEqual(plain.fittingSize, CGSize(width: 300, height: 90))
        XCTAssertEqual(floating.fittingSize, CGSize(width: 360, height: 160), "气泡不应参与布局")
        floating.frame = CGRect(origin: .zero, size: floating.fittingSize)
        XCTAssertNotNil(try visibleLabelPoint("Bubble detail", in: floating))
    }

    func testWallAndTrendBubblesListDetails() async throws {
        let store = try await workspaceFixture()
        let service = try XCTUnwrap(store.queryService)
        let days = TrendRange(bucket: .day).periods(now: .now, calendar: TrendRange.calendar)
        let points = try await service.series(.init(interval: DateInterval(start: days.first!.start, end: days.last!.end)), bucket: .day, by: .source)
        let busiest = try XCTUnwrap(days.max { a, b in
            points.filter { $0.date == a.start }.count < points.filter { $0.date == b.start }.count
        })
        let trend = StackedTrend(points: points, periods: days, bucket: .day, by: .source, dollars: false) { _ in }
        let daily = try await service.series(.init(), bucket: .day, by: nil)
        let wallData = Dictionary(daily.map { ($0.date, $0.totals) }, uniquingKeysWith: { first, _ in first })
        let day = try XCTUnwrap(wallData.keys.max())
        let wall = ActivityWall(data: wallData, dollars: true, service: service, selected: nil) { _ in }
        for (name, view, expected) in [("trend", AnyView(HoverBubble { trend.bubble(for: busiest) }), "%"),
                                       ("wall", AnyView(HoverBubble { wall.bubble(for: day) }), "Token")] {
            for dark in [false, true] {
                let host = NSHostingView(rootView: view.padding(24).background(Theme.background).environment(\.colorScheme, dark ? .dark : .light))
                host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                host.frame = CGRect(origin: .zero, size: host.fittingSize)
                try save(host, "bubble-\(name)-\(dark ? "dark" : "light")")
                let labels = try visibleLabels(in: host).map(\.0).joined(separator: " ")
                XCTAssertTrue(labels.contains(expected), "\(name) 气泡应列出明细：\(labels)")
            }
        }
    }
}
