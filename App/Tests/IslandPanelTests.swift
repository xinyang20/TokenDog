import AppKit
import TokenDogCore
import Vision
import XCTest

@testable import TokenDog

final class IslandPanelTests: XCTestCase {
  func testHoverChangesTheShapeButNeverTheWindowFrame() {
    let screen = CGRect(x: -1920, y: 100, width: 1920, height: 1080)
    let plain = IslandLayout(screen: screen, topInset: 0, left: nil, right: nil, expanded: false)
    let open = IslandLayout(screen: screen, topInset: 0, left: nil, right: nil, expanded: true)
    XCTAssertEqual(plain.frame, open.frame)
    XCTAssertEqual(plain.frame.midX, screen.midX)
    XCTAssertEqual(plain.frame.maxY, screen.maxY - 6)
    XCTAssertEqual(plain.gap, 0)
    XCTAssertTrue(plain.pill)
    XCTAssertLessThan(plain.visibleRect.width, open.visibleRect.width)
    XCTAssertLessThan(plain.visibleRect.height, open.visibleRect.height)
    XCTAssertFalse(plain.visibleRect.contains(CGPoint(x: open.visibleRect.midX, y: 10)))
  }

  func testActiveScreenFollowsFrontWindowAndSpaceMode() {
    let screens = [CGRect(x: 0, y: 0, width: 1000, height: 700), CGRect(x: -900, y: 0, width: 900, height: 600)]
    let front = CGRect(x: -800, y: 50, width: 1000, height: 400)
    XCTAssertEqual(IslandDisplaySelection.index(screens: screens, separateSpaces: true, frontWindow: front, fallback: 0), 1)
    XCTAssertEqual(IslandDisplaySelection.index(screens: screens, separateSpaces: false, frontWindow: front, fallback: 1), 0)
    XCTAssertEqual(IslandDisplaySelection.index(screens: screens, separateSpaces: true, frontWindow: nil, fallback: 1), 1)
    XCTAssertEqual(IslandDisplaySelection.index(screens: [screens[0]], separateSpaces: true, frontWindow: nil, fallback: 1), 0)
    let pill = IslandLayout(screen: screens[0], topInset: 32, left: screens[0], right: screens[0], expanded: false, shape: .pill, menuInset: 34)
    XCTAssertEqual(pill.frame.maxY, screens[0].maxY - 40)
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
    XCTAssertEqual(shape.gap, 174)
    XCTAssertEqual(shape.barHeight, 32)
    let contour = IslandContour().path(in: CGRect(x: 0, y: 0, width: 200, height: 32))
    XCTAssertFalse(contour.contains(CGPoint(x: 1, y: 25)))
    XCTAssertTrue(contour.contains(CGPoint(x: 100, y: 15)))
  }

  @MainActor
  func testTransparentPanelLeavesTheWindowUnderneathHittable() throws {
    guard !NSScreen.screens.isEmpty else { throw XCTSkip("没有连接屏幕") }
    let store = DesktopStore()
    let island = store.island
    island.configure(enabled: true, store: store, onOpen: {})
    defer { island.configure(enabled: false, store: store, onOpen: {}) }
    let panel = try XCTUnwrap(NSApp.windows.first { $0.identifier?.rawValue == "TokenDog.Island" })
    guard panel.isVisible else { throw XCTSkip("全屏空间隐藏面板") }
    let frame = panel.frame
    let point = NSPoint(x: frame.minX + 16, y: frame.minY + 18)
    // Ask WindowServer which window lies under our own, without changing
    // another application's activation, cursor position or window ordering.
    let behind = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: panel.windowNumber)
    island.pointerChanged(at: point)
    XCTAssertTrue(panel.ignoresMouseEvents)
    XCTAssertNil(panel.contentView?.hitTest(panel.convertPoint(fromScreen: point)))
    // This asks the real window server which window is reachable at that
    // screen coordinate without posting an input event or moving the mouse.
    let target = NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0)
    XCTAssertNotEqual(target, panel.windowNumber)
    XCTAssertEqual(target, behind)
    island.pointerChanged(at: NSPoint(x: frame.midX, y: frame.maxY - 12))
    XCTAssertTrue(island.expanded)
    XCTAssertFalse(panel.ignoresMouseEvents)
    XCTAssertEqual(panel.frame, frame)
  }
}

extension IslandPanelTests {
  @MainActor
  func testExpandedPagesSwitchInsideTheIsland() async throws {
    let store = try await workspaceFixture()
    var pointer = CGPoint(x: -10000, y: -10000)
    let controller = IslandController(pointerLocation: { pointer })
    var opened = false
    let previous = Set(NSApp.windows.map(ObjectIdentifier.init))
    controller.configure(enabled: true, store: store, quotas: QuotaCenter(demoState: .ready)) { opened = true }
    defer { controller.configure(enabled: false, store: store, onOpen: {}) }
    let panel = try XCTUnwrap(NSApp.windows.first { $0.identifier?.rawValue == "TokenDog.Island" && !previous.contains(ObjectIdentifier($0)) })
    let host = try XCTUnwrap(panel.contentView)
    pointer = CGPoint(x: panel.frame.midX, y: panel.frame.maxY - 6)
    controller.pointerChanged()
    for (page, expected) in [("额度", "12.50 USD"), ("分布", "今日模型"), ("总览", "近 24 小时")] {
      try await Task.sleep(for: .milliseconds(250))
      // Click the centre of the native tab rather than asking Vision to separate its icon from the label.
      let layout = try XCTUnwrap(controller.layout)
      let index = try XCTUnwrap(IslandContent.Page.allCases.firstIndex { $0.rawValue == page })
      let target = CGPoint(x: layout.visibleRect.minX + 24 + 28 + CGFloat(index) * 59,
                           y: layout.visibleRect.maxY - layout.barHeight - 3 - 12)
      try click(target, in: panel)
      try await Task.sleep(for: .milliseconds(300))
      let contents = try visibleLabels(in: host).map(\.0)
      XCTAssertTrue(contents.contains { $0.replacingOccurrences(of: " ", with: "").contains(expected.replacingOccurrences(of: " ", with: "")) }, "\(page)：\(contents)")
      XCTAssertFalse(opened)
      if page == "额度" {
        func horizontalScroll(in view: NSView) -> NSScrollView? {
          if let scroll = view as? NSScrollView, let document = scroll.documentView,
             document.bounds.width > scroll.contentSize.width + 50 { return scroll }
          return view.subviews.lazy.compactMap(horizontalScroll).first
        }
        let scroll = try XCTUnwrap(horizontalScroll(in: host))
        let frame = controller.layout?.visibleRect
        let clip = scroll.contentView
        clip.scroll(to: CGPoint(x: 35, y: clip.bounds.minY))
        scroll.reflectScrolledClipView(clip)
        XCTAssertEqual(clip.bounds.minX, 35, accuracy: 1)
        clip.scroll(to: CGPoint(x: scroll.documentView!.bounds.width - clip.bounds.width, y: clip.bounds.minY))
        scroll.reflectScrolledClipView(clip)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertTrue(try visibleLabels(in: host).contains { $0.0.contains("GLM") })
        XCTAssertEqual(controller.layout?.visibleRect, frame)
      }
      let bounds = host.bounds
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: bounds))
      host.cacheDisplay(in: bounds, to: bitmap)
      let image = NSImage(size: bounds.size)
      image.addRepresentation(bitmap)
      let attachment = XCTAttachment(image: image)
      attachment.name = "island-tab-" + page
      attachment.lifetime = .keepAlways
      add(attachment)
    }
  }

  func testWingsRespectOffCenterNotchAndSmallScreen() {
    let screen = CGRect(x: 820, y: -80, width: 420, height: 300)
    let left = CGRect(x: 820, y: 188, width: 70, height: 32)
    let right = CGRect(x: 1010, y: 188, width: 230, height: 32)
    for open in [false, true] {
      let shape = IslandLayout(screen: screen, topInset: 32, left: left, right: right,
                               expanded: open, preferredWing: 150, bodyHeight: 370)
      XCTAssertTrue(screen.contains(shape.frame))
      XCTAssertEqual(shape.frame.minX + shape.visibleRect.minX + shape.leftWing + shape.gap / 2,
                     (left.maxX + right.minX) / 2)
      XCTAssertEqual(shape.leftWing + shape.gap + shape.rightWing, shape.visibleRect.width)
      XCTAssertLessThanOrEqual(shape.visibleRect.height, shape.frame.height)
    }
  }

  @MainActor
  func testEntireCostRemainsVisibleInBothHeaders() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let url = folder.appending(path: "synthetic.sqlite")
    let ledger = try UsageLedger(url: url)
    try ledger.upsert([UsageEvent(id: "large", source: .codex, sessionID: "synthetic", model: "gpt-5.3-codex",
                                  provider: "openai", timestamp: .now, input: 0, output: 87_535_714,
                                  cacheRead: 0, cacheWrite: 0)])
    let service = try TokenDogService(databaseURL: url)
    removeFixture(folder, after: service)
    let store = DesktopStore()
    try await store.useDemonstrationService(service)
    let cost = store.query.compact.today.costText
    XCTAssertEqual(store.query.compact.today.usd, 1225.5, accuracy: 0.01)
    let defaults = DemoMode.defaults
    let previous = defaults.object(forKey: "islandRightMetric")
    defaults.set(IslandMetric.cost.rawValue, forKey: "islandRightMetric")
    defer { defaults.set(previous, forKey: "islandRightMetric") }
    var pointer = CGPoint(x: -10000, y: -10000)
    let island = IslandController(pointerLocation: { pointer })
    let previousWindows = Set(NSApp.windows.map(ObjectIdentifier.init))
    island.configure(enabled: true, store: store, quotas: QuotaCenter(demoState: .ready), onOpen: {})
    defer { island.configure(enabled: false, store: store, onOpen: {}) }
    let panel = try XCTUnwrap(NSApp.windows.first {
      $0.identifier?.rawValue == "TokenDog.Island" && !previousWindows.contains(ObjectIdentifier($0))
    })
    guard panel.isVisible else { throw XCTSkip("全屏空间隐藏面板") }
    let host = try XCTUnwrap(panel.contentView)
    for expanded in [false, true] {
      if expanded {
        pointer = CGPoint(x: panel.frame.midX, y: panel.frame.maxY - 7)
        island.pointerChanged()
      }
      try await Task.sleep(for: .milliseconds(300))
      XCTAssertEqual(island.expanded, expanded)
      let geometry = try XCTUnwrap(island.layout)
      let surface = geometry.visibleRect
      let wing = CGRect(x: surface.maxX - geometry.rightWing, y: surface.maxY - geometry.barHeight,
                        width: geometry.rightWing, height: geometry.barHeight)
      let rect = host.isFlipped ? NSRect(x: wing.minX, y: host.bounds.height - wing.maxY,
                                         width: wing.width, height: wing.height) : wing
      host.layoutSubtreeIfNeeded()
      let surfaceRect = host.isFlipped ? NSRect(x: surface.minX, y: host.bounds.height - surface.maxY,
                                                width: surface.width, height: surface.height) : surface
      let full = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: surfaceRect))
      host.cacheDisplay(in: surfaceRect, to: full)
      let screenshot = NSImage(size: surface.size)
      screenshot.addRepresentation(full)
      let attachment = XCTAttachment(image: screenshot)
      attachment.name = expanded ? "island-expanded-cost" : "island-collapsed-cost"
      attachment.lifetime = .keepAlways
      add(attachment)
      let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: rect))
      host.cacheDisplay(in: rect, to: bitmap)
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([request])
      let labels = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
      XCTAssertTrue(labels.joined().replacingOccurrences(of: " ", with: "").contains(cost), "右侧金额不完整：\(labels)")
    }
  }
}
