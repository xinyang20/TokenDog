import AppKit
import SwiftUI
import TokenDogCore
import Vision
import XCTest

@testable import TokenDog

extension IslandLayout {
  var surface: CGRect { visibleRect.offsetBy(dx: frame.minX, dy: frame.minY) }
}

final class IslandPanelTests: XCTestCase {
  func testHoverChangesTheShapeButNeverTheWindowFrame() {
    let screen = CGRect(x: -1920, y: 100, width: 1920, height: 1080)
    let plain = IslandLayout(screen: screen, topInset: 0, left: nil, right: nil, expanded: false)
    let open = IslandLayout(screen: screen, topInset: 0, left: nil, right: nil, expanded: true)
    XCTAssertEqual(plain.frame, open.frame)
    XCTAssertEqual(plain.frame.midX, screen.midX)
    XCTAssertEqual(plain.surface.maxY, screen.maxY - 6)
    XCTAssertEqual(open.surface.maxY, screen.maxY - 6)
    XCTAssertEqual(plain.surface.midX, screen.midX)
    XCTAssertEqual(plain.gap, 0)
    XCTAssertTrue(plain.pill)
    XCTAssertLessThan(plain.visibleRect.width, open.visibleRect.width)
    XCTAssertLessThan(plain.visibleRect.height, open.visibleRect.height)
    XCTAssertFalse(plain.visibleRect.contains(CGPoint(x: open.visibleRect.midX, y: open.visibleRect.minY + 10)))
    XCTAssertTrue(open.frame.insetBy(dx: 1, dy: 1).contains(open.surface), "阴影需要窗口在可见形状外留出余量")
  }

  func testExpandedHeightFollowsThePageContent() {
    let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
    func open(_ body: CGFloat) -> IslandLayout {
      IslandLayout(screen: screen, topInset: 0, left: nil, right: nil, expanded: true, bodyHeight: body)
    }
    XCTAssertEqual(open(180).visibleRect.height, 32 + 180)
    XCTAssertEqual(open(371).visibleRect.height, 32 + 371)
    XCTAssertEqual(open(180).frame, open(371).frame)
    XCTAssertEqual(open(180).surface.maxY, open(371).surface.maxY)
    XCTAssertEqual(open(900).visibleRect.height, 32 + IslandLayout.maxBody)
    let single = IslandLayout(screen: screen, topInset: 0, left: nil, right: nil, expanded: false,
                              preferredWing: 60, preferredRightWing: 0)
    XCTAssertEqual(single.compactWidth, 60)
    XCTAssertEqual(single.compactRight, 0)
    let stub = IslandLayout(screen: screen, topInset: 32, left: CGRect(x: 0, y: 950, width: 660, height: 32),
                            right: CGRect(x: 850, y: 950, width: 662, height: 32), expanded: false,
                            preferredWing: 60, preferredRightWing: 0)
    XCTAssertEqual(stub.compactRight, 46, "刘海两侧保留对称的最小黑边")
  }

  func testActiveScreenFollowsFrontWindowAndSpaceMode() {
    let screens = [CGRect(x: 0, y: 0, width: 1000, height: 700), CGRect(x: -900, y: 0, width: 900, height: 600)]
    let front = CGRect(x: -800, y: 50, width: 1000, height: 400)
    XCTAssertEqual(IslandDisplaySelection.index(screens: screens, separateSpaces: true, frontWindow: front, fallback: 0), 1)
    XCTAssertEqual(IslandDisplaySelection.index(screens: screens, separateSpaces: false, frontWindow: front, fallback: 1), 0)
    XCTAssertEqual(IslandDisplaySelection.index(screens: screens, separateSpaces: true, frontWindow: nil, fallback: 1), 1)
    XCTAssertEqual(IslandDisplaySelection.index(screens: [screens[0]], separateSpaces: true, frontWindow: nil, fallback: 1), 0)
    let pill = IslandLayout(screen: screens[0], topInset: 32, left: screens[0], right: screens[0], expanded: false, shape: .pill, menuInset: 34)
    XCTAssertEqual(pill.surface.maxY, screens[0].maxY - 40)
    XCTAssertEqual(pill.barHeight, 32)
    XCTAssertFalse(IslandLayout(screen: screens[0], topInset: 0, left: nil, right: nil, expanded: false, shape: .notch).pill)
  }

  func testNotchOnSecondaryDisplayUsesActualSafeAreas() {
    let screen = CGRect(x: 700, y: -210, width: 1440, height: 900)
    let left = CGRect(x: 700, y: 658, width: 530, height: 32)
    let right = CGRect(x: 1400, y: 658, width: 740, height: 32)
    let shape = IslandLayout(
      screen: screen, topInset: 32, left: left, right: right, expanded: false)
    XCTAssertEqual(shape.frame.midX, (left.maxX + right.minX) / 2)
    XCTAssertEqual(shape.frame.maxY, screen.maxY)
    XCTAssertEqual(shape.surface.maxY, screen.maxY)
    XCTAssertEqual(shape.gap, 174)
    XCTAssertEqual(shape.barHeight, 32)
    let contour = IslandContour().path(in: CGRect(x: 0, y: 0, width: 200, height: 32))
    XCTAssertFalse(contour.contains(CGPoint(x: 1, y: 25)))
    XCTAssertTrue(contour.contains(CGPoint(x: 100, y: 15)))
  }

  func testWingsRespectOffCenterNotchAndSmallScreen() {
    let screen = CGRect(x: 820, y: -80, width: 420, height: 300)
    let left = CGRect(x: 820, y: 188, width: 70, height: 32)
    let right = CGRect(x: 1010, y: 188, width: 230, height: 32)
    for open in [false, true] {
      let shape = IslandLayout(screen: screen, topInset: 32, left: left, right: right,
                               expanded: open, preferredWing: 150, bodyHeight: 370)
      XCTAssertTrue(screen.contains(shape.surface))
      XCTAssertEqual(shape.surface.minX + shape.leftWing + shape.gap / 2, (left.maxX + right.minX) / 2)
      XCTAssertEqual(shape.leftWing + shape.gap + shape.rightWing, shape.visibleRect.width)
      XCTAssertLessThanOrEqual(shape.compactLeft, shape.leftWing)
      XCTAssertLessThanOrEqual(shape.compactRight, shape.rightWing)
      XCTAssertLessThanOrEqual(shape.visibleRect.height, shape.frame.height)
    }
  }

  func testHorizontalSwipeTurnsOnePagePerGesture() {
    var swipe = IslandSwipe()
    func move(_ dx: CGFloat, _ dy: CGFloat = 0, began: Bool = false, momentum: Bool = false) -> Int? {
      swipe.turn(deltaX: dx, deltaY: dy, began: began, phased: true, momentum: momentum, precise: true)
    }
    XCTAssertNil(move(-12, began: true))
    XCTAssertNil(move(-12))
    XCTAssertEqual(move(-12), 1, "向左滑到下一页")
    XCTAssertNil(move(-40), "同一次手势只翻一页")
    XCTAssertNil(move(-40, momentum: true), "惯性滚动不再翻页")
    XCTAssertEqual(move(45, began: true), -1, "向右滑回上一页")
    XCTAssertNil(move(3, 60, began: true), "纵向滚动不翻页")
    XCTAssertNil(move(-20, 50))
    var wheel = IslandSwipe()
    XCTAssertEqual(wheel.turn(deltaX: -1, deltaY: 0, began: false, phased: false, momentum: false, precise: false), 1)
    XCTAssertEqual(wheel.turn(deltaX: -1, deltaY: 0, began: false, phased: false, momentum: false, precise: false), 1, "滚轮每格翻一页")
    XCTAssertNil(wheel.turn(deltaX: 0, deltaY: -3, began: false, phased: false, momentum: false, precise: false))
  }

  @MainActor
  func testLegacyMetricsMigrateToTheSharedChoices() throws {
    let suite = "TokenDog.test.island." + UUID().uuidString
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    XCTAssertEqual(IslandConfiguration.load(from: defaults), IslandConfiguration(left: .tokens(.today, nil), right: .dollars(.today, nil)))
    XCTAssertNil(defaults.object(forKey: "island.configuration.v1"))
    defaults.set("speed", forKey: "islandLeftMetric")
    defaults.set("quota", forKey: "islandRightMetric")
    let quota = MenuQuotaID(provider: "go", scope: "demo", kind: .window, key: ["openCodeGo", "plan", "weekly", "weekly"])
    let migrated = IslandConfiguration.load(from: defaults) { quota }
    XCTAssertEqual(migrated, IslandConfiguration(left: .speed(nil), right: .percent(quota)))
    XCTAssertEqual(IslandConfiguration.load(from: defaults), migrated, "迁移结果已保存，不再依赖旧键")
    defaults.removeObject(forKey: "island.configuration.v1")
    XCTAssertEqual(IslandConfiguration.load(from: defaults).right, .tokens(.today, nil), "没有可用额度时退回今日 Token")
    var cleared = migrated
    cleared.right = nil
    cleared.save(to: defaults)
    XCTAssertEqual(IslandConfiguration.load(from: defaults), cleared)
    XCTAssertEqual(cleared.metrics, [.speed(nil)])
  }
}

@MainActor private struct IslandFixture {
  let store: DesktopStore
  let quotas: QuotaCenter
  let controller: IslandController
  let panel: NSWindow

  var host: NSView { panel.contentView! }
  var layout: IslandLayout { controller.layout! }

  var bar: NSPoint { NSPoint(x: layout.surface.midX, y: layout.surface.maxY - 8) }

  func image(_ rect: CGRect? = nil) throws -> NSImage {
    host.layoutSubtreeIfNeeded()
    let area = (rect ?? host.bounds).intersection(host.bounds)
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: area))
    host.cacheDisplay(in: area, to: bitmap)
    let image = NSImage(size: area.size)
    image.addRepresentation(bitmap)
    return image
  }

  func verticalOverflow() -> CGFloat {
    func walk(_ view: NSView) -> CGFloat {
      var overflow: CGFloat = 0
      if let scroll = view as? NSScrollView, let document = scroll.documentView {
        overflow = max(0, document.frame.height - scroll.contentSize.height)
      }
      return view.subviews.map(walk).reduce(overflow, max)
    }
    return walk(host)
  }

  func text(_ value: String) throws -> CGPoint? {
    host.layoutSubtreeIfNeeded()
    let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["zh-Hans", "en-US"]
    try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([request])
    let points = (request.results ?? []).compactMap { observation -> CGPoint? in
      guard let candidate = observation.topCandidates(1).first,
            let range = candidate.string.range(of: value, options: [.diacriticInsensitive, .caseInsensitive]),
            let box = try? candidate.boundingBox(for: range)?.boundingBox else { return nil }
      let point = CGPoint(x: box.midX * host.bounds.width,
                          y: (host.isFlipped ? 1 - box.midY : box.midY) * host.bounds.height)
      return host.convert(point, to: nil)
    }
    return points.max { $0.y < $1.y }
  }
}

extension IslandPanelTests {
  @MainActor private func fixture(shape: IslandShape = .automatic, expandDelay: TimeInterval = 0, collapseDelay: TimeInterval = 0,
                                  onOpen: @escaping () -> Void = {}) async throws -> (IslandFixture, () -> Void, (NSPoint) -> Void) {
    guard !NSScreen.screens.isEmpty else { throw XCTSkip("没有连接屏幕") }
    let store = try await workspaceFixture()
    let wasEnabled = store.islandEnabled
    store.islandEnabled = true
    store.scans.harnessMonitor.configure(watching: true, sources: [.dsh], demo: true)
    let quotas = QuotaCenter(demoState: .ready)
    final class Pointer { var location = NSPoint(x: -10000, y: -10000) }
    let pointer = Pointer()
    let controller = IslandController(pointerLocation: { pointer.location }, expandDelay: expandDelay, collapseDelay: collapseDelay)
    let before = Set(NSApp.windows.map(ObjectIdentifier.init))
    controller.setShape(shape)
    controller.configure(enabled: true, store: store, quotas: quotas, onOpen: onOpen)
    let close = {
      controller.configure(enabled: false, store: store, onOpen: {})
      store.islandEnabled = wasEnabled
    }
    guard let panel = NSApp.windows.first(where: { $0.identifier?.rawValue == "TokenDog.Island" && !before.contains(ObjectIdentifier($0)) }),
          panel.isVisible else {
      close()
      throw XCTSkip("全屏空间隐藏面板")
    }
    let island = IslandFixture(store: store, quotas: quotas, controller: controller, panel: panel)
    return (island, close, { pointer.location = $0; controller.pointerChanged() })
  }

  @MainActor private func press(_ label: String, in island: IslandFixture) async throws {
    var target: CGPoint?
    for _ in 0..<10 where target == nil {
      target = try island.text(label)
      if target == nil { try await Task.sleep(for: .milliseconds(100)) }
    }
    try click(XCTUnwrap(target, "未找到 \(label)"), in: island.panel)
  }

  @MainActor private func attach(_ image: NSImage, _ name: String) {
    let attachment = XCTAttachment(image: image)
    attachment.name = name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  @MainActor
  func testTransparentPanelLeavesTheWindowUnderneathHittable() async throws {
    let (island, close, move) = try await fixture()
    defer { close() }
    let panel = island.panel
    let frame = panel.frame
    let point = NSPoint(x: frame.minX + 16, y: frame.minY + 18)
    // Ask WindowServer which window lies under our own, without changing
    // another application's activation, cursor position or window ordering.
    let behind = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: panel.windowNumber)
    move(point)
    XCTAssertTrue(panel.ignoresMouseEvents)
    XCTAssertNil(panel.contentView?.hitTest(panel.convertPoint(fromScreen: point)))
    // This asks the real window server which window is reachable at that
    // screen coordinate without posting an input event or moving the mouse.
    let target = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
    XCTAssertNotEqual(target, panel.windowNumber)
    XCTAssertEqual(target, behind)
    move(island.bar)
    XCTAssertTrue(island.controller.expanded)
    XCTAssertFalse(panel.ignoresMouseEvents)
    XCTAssertEqual(panel.frame, frame)
  }

  @MainActor
  func testHoverWaitsBeforeExpandingAndCollapsing() async throws {
    var opened = 0
    let (island, close, move) = try await fixture(expandDelay: 0.12, collapseDelay: 0.2) { opened += 1 }
    defer { close() }
    let controller = island.controller
    let outside = NSPoint(x: -10000, y: -10000)
    move(island.bar)
    XCTAssertFalse(controller.expanded, "指针路过不应立即展开")
    XCTAssertFalse(island.panel.ignoresMouseEvents, "收起的入口仍可点击")
    move(outside)
    try await Task.sleep(for: .milliseconds(260))
    XCTAssertFalse(controller.expanded, "延迟内移出后不展开")
    move(island.bar)
    try await Task.sleep(for: .milliseconds(260))
    XCTAssertTrue(controller.expanded)
    move(outside)
    XCTAssertTrue(controller.expanded, "移出后先保留展开状态")
    XCTAssertTrue(island.panel.ignoresMouseEvents)
    try await Task.sleep(for: .milliseconds(80))
    move(island.bar)
    try await Task.sleep(for: .milliseconds(260))
    XCTAssertTrue(controller.expanded, "延迟内返回则保持展开")
    controller.openMain()
    XCTAssertEqual(opened, 1)
    XCTAssertFalse(controller.expanded, "打开主窗口后立即收起")
    move(island.bar)
    try await Task.sleep(for: .milliseconds(260))
    XCTAssertFalse(controller.expanded, "指针离开之前不再展开")
    move(outside)
    move(island.bar)
    try await Task.sleep(for: .milliseconds(260))
    XCTAssertTrue(controller.expanded)
    move(outside)
    try await Task.sleep(for: .milliseconds(330))
    XCTAssertFalse(controller.expanded)
  }

  @MainActor
  func testPagesFitTheirContentWithoutVerticalScrolling() async throws {
    var opened = 0
    let (island, close, move) = try await fixture(shape: .pill) { opened += 1 }
    defer { close() }
    let frame = island.panel.frame
    move(island.bar)
    XCTAssertTrue(island.controller.expanded)
    try await Task.sleep(for: .milliseconds(600))
    var heights: [IslandPage: CGFloat] = [:]
    for (page, expected) in [(IslandPage.quota, "OpenCode Go"), (.breakdown, "claude-opus"), (.overview, "Cursor")] {
      try await press(page.title, in: island)
      try await Task.sleep(for: .milliseconds(700))
      let labels = try visibleLabels(in: island.host)
      let text = labels.map(\.0).joined(separator: " ").replacingOccurrences(of: " ", with: "")
      func shows(_ value: String) -> Bool {
        text.range(of: value.replacingOccurrences(of: " ", with: ""), options: [.caseInsensitive, .diacriticInsensitive]) != nil
      }
      XCTAssertTrue(shows(expected), "\(page)：\(labels.map(\.0))")
      XCTAssertTrue(shows(page.title), "分页名称应完整显示：\(labels.map(\.0))")
      XCTAssertEqual(island.verticalOverflow(), 0, "\(page) 不应出现纵向滚动")
      XCTAssertEqual(island.panel.frame, frame)
      let surface = island.layout.visibleRect
      XCTAssertLessThanOrEqual(surface.height, island.layout.barHeight + IslandLayout.maxBody)
      let footer = try XCTUnwrap(labels.filter { $0.0.contains("DeepSeek Harness") }.min { $0.1.y < $1.1.y }, "\(page) 底栏应完整可见：\(labels.map(\.0))")
      XCTAssertTrue(surface.contains(footer.1))
      XCTAssertLessThan(footer.1.y - surface.minY, 30, "\(page) 底栏下方不应留出大片空白")
      heights[page] = surface.height
      attach(try island.image(surface.insetBy(dx: -IslandLayout.bleed, dy: -IslandLayout.bleed)), "island-page-" + page.rawValue)
      if page == .quota {
        XCTAssertFalse(text.contains("GLM"))
        let arrow = CGSize(width: 22, height: 16), pager = 2 * arrow.width + 2 * 5 + 3 * 7
        let row = footer.1.y + 7 + 10 + 1 + 10 + arrow.height / 2
        try click(CGPoint(x: surface.midX + pager / 2 - arrow.width / 2, y: row), in: island.panel)
        try await Task.sleep(for: .milliseconds(600))
        let next = try visibleLabels(in: island.host)
        XCTAssertTrue(next.contains { $0.0.contains("GLM") }, "箭头应翻到下一页：\(next.map(\.0))")
        XCTAssertFalse(next.contains { $0.0.contains("OpenCode Go") })
        XCTAssertEqual(island.verticalOverflow(), 0)
        let turned = island.layout.visibleRect
        XCTAssertGreaterThan(turned.height, surface.height + 40, "翻页后高度跟随当前页的卡片")
        let bottom = try XCTUnwrap(next.filter { $0.0.contains("DeepSeek Harness") }.min { $0.1.y < $1.1.y })
        XCTAssertLessThan(bottom.1.y - turned.minY, 30, "翻页后底栏下方不应留白")
        attach(try island.image(turned.insetBy(dx: -IslandLayout.bleed, dy: -IslandLayout.bleed)), "island-page-quota-2")
        let swipe = try XCTUnwrap(island.controller.onSwipe, "额度页应接收横向滑动")
        swipe(1)
        swipe(-1)
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(try visibleLabels(in: island.host).contains { $0.0.contains("OpenCode Go") }, "横向滑动应翻回上一页")
        XCTAssertEqual(island.layout.visibleRect, surface)
      }
    }
    XCTAssertEqual(opened, 0)
    XCTAssertGreaterThan(try XCTUnwrap(heights[.overview]), try XCTUnwrap(heights[.breakdown]) + 60, "各页按内容定高")
    let tabs = try XCTUnwrap(try island.text(IslandPage.overview.title))
    try click(CGPoint(x: island.layout.visibleRect.maxX - 16 - 25, y: tabs.y), in: island.panel)
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertEqual(opened, 1)
    XCTAssertEqual(island.store.page, .dashboard)
    XCTAssertFalse(island.controller.expanded)
  }

  @MainActor
  func testWingsUseTheMenuBarChoicesAndStayVisible() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let url = folder.appending(path: "synthetic.sqlite")
    let ledger = try UsageLedger(url: url)
    try ledger.upsert([UsageEvent(id: "large", source: .codex, sessionID: "synthetic", model: "gpt-5.3-codex",
                                  provider: "openai", timestamp: .now, input: 0, output: 87_535_714,
                                  cacheRead: 0, cacheWrite: 0)])
    let service = try TokenDogService(databaseURL: url)
    removeFixture(folder, after: service)
    let (island, close, move) = try await fixture()
    defer { close() }
    let store = island.store
    let previous = store.islandConfiguration
    defer { store.islandConfiguration = previous }
    store.islandConfiguration = .init(left: .tokens(.today, .codex), right: .dollars(.today, nil))
    try await store.useDemonstrationService(service)
    let cost = store.query.compact.today.costText
    XCTAssertEqual(store.query.compact.today.usd, 1225.5, accuracy: 0.01)
    for _ in 0..<100 where store.menuTotals.values.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
    XCTAssertEqual(store.menuTotals.values.count, 2, "灵动岛的指标与菜单栏共用同一份合计")
    for expanded in [false, true] {
      if expanded { move(island.bar) }
      try await Task.sleep(for: .milliseconds(500))
      XCTAssertEqual(island.controller.expanded, expanded)
      let geometry = island.layout
      let surface = geometry.visibleRect
      let wing = CGRect(x: surface.maxX - geometry.rightWing, y: surface.maxY - geometry.barHeight,
                        width: geometry.rightWing, height: geometry.barHeight)
      attach(try island.image(surface), expanded ? "island-expanded-cost" : "island-collapsed-cost")
      let bitmap = try XCTUnwrap(try island.image(wing).representations.first as? NSBitmapImageRep)
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([request])
      let labels = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      func compact(_ value: String) -> String { value.filter { !$0.isWhitespace } }
      XCTAssertTrue(compact(labels.joined()).contains(compact(cost)), "右侧金额不完整：\(labels)")
    }
    let before = island.layout.compactWidth
    store.islandConfiguration = .init(left: .tokens(.today, nil), right: nil)
    try await Task.sleep(for: .milliseconds(200))
    XCTAssertLessThan(island.layout.compactWidth, before, "去掉一项指标后入口相应变窄")
  }

  @MainActor
  func testAppearancesOfBothShapes() async throws {
    let appearance = AppearanceSettings.shared
    let previousPack = appearance.pack, previousMode = appearance.mode
    defer { appearance.pack = previousPack; appearance.mode = previousMode }
    for (pack, shape, dark) in [(ThemePack.standard, IslandShape.notch, false), (.standard, .pill, false), (.standard, .pill, true),
                                (.broadsheet, .pill, false), (.terminal, .pill, true), (.absolutely, .notch, true)] {
      appearance.pack = pack
      appearance.mode = dark ? .dark : .light
      let (island, close, move) = try await fixture(shape: shape)
      defer { close() }
      if shape == .pill { island.panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua) }
      let name = "island-" + pack.rawValue + "-" + shape.rawValue + (dark ? "-dark" : "-light")
      try await Task.sleep(for: .milliseconds(300))
      XCTAssertEqual(island.layout.pill, shape == .pill)
      attach(try island.image(island.layout.visibleRect.insetBy(dx: -IslandLayout.bleed, dy: -IslandLayout.bleed)), name + "-collapsed")
      move(island.bar)
      XCTAssertTrue(island.controller.expanded)
      try await Task.sleep(for: .milliseconds(600))
      for page in IslandPage.allCases {
        try await press(page.title, in: island)
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(island.verticalOverflow(), 0)
        attach(try island.image(island.layout.visibleRect.insetBy(dx: -IslandLayout.bleed, dy: -IslandLayout.bleed)), name + "-" + page.rawValue)
      }
      close()
    }
  }
}

extension IslandPanelTests {
  @MainActor
  func testButtonsReachTheRealDashboardAndSettingsScenes() async throws {
#if DEBUG
    guard !NSScreen.screens.isEmpty else { throw XCTSkip("需要 macOS 窗口服务") }
    var scene: DesktopStore?
    for _ in 0..<100 where scene == nil {
      scene = MenuTestScene.store
      if scene == nil { try await Task.sleep(for: .milliseconds(50)) }
    }
    let store = try XCTUnwrap(scene, "未找到测试应用的主场景")
    let wasEnabled = store.islandEnabled, page = store.page
    defer { store.islandEnabled = wasEnabled; store.page = page }
    store.islandEnabled = true
    try await Task.sleep(for: .milliseconds(300))
    func settings() -> [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.frame.width >= 800 && $0.identifier?.rawValue != "dashboard" } }
    func dashboards() -> [NSWindow] { NSApp.windows.filter { $0.isVisible && $0.identifier?.rawValue == "dashboard" } }
    let openBefore = Set(settings().map(\.windowNumber))
    store.island.openSettings()
    var opened: NSWindow?
    for _ in 0..<60 where opened == nil {
      try await Task.sleep(for: .milliseconds(50))
      opened = settings().first { !openBefore.contains($0.windowNumber) }
    }
    XCTAssertNotNil(opened, "设置按钮应打开设置窗口")
    opened?.close()
    let hadDashboard = !dashboards().isEmpty
    dashboards().forEach { $0.close() }
    store.page = .quota
    store.island.openMain()
    var dashboard: NSWindow?
    for _ in 0..<60 where dashboard == nil {
      try await Task.sleep(for: .milliseconds(50))
      dashboard = dashboards().first
    }
    XCTAssertNotNil(dashboard, "主页面按钮应重新打开主窗口")
    XCTAssertEqual(store.page, .quota, "打开主窗口不改动调用方选好的页面")
    if !hadDashboard { dashboard?.close() }
#else
    throw XCTSkip("真实场景测试使用 Debug 宿主")
#endif
  }
}
