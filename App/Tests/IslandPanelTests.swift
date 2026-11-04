import AppKit
import XCTest

@testable import TokenDog

final class IslandPanelTests: XCTestCase {
  func testHoverChangesTheShapeButNeverTheWindowFrame() {
    let screen = CGRect(x: -1920, y: 100, width: 1920, height: 1080)
    let plain = IslandLayout(screen: screen, topInset: 0, left: nil, right: nil, expanded: false)
    let open = IslandLayout(screen: screen, topInset: 0, left: nil, right: nil, expanded: true)
    XCTAssertEqual(plain.frame, open.frame)
    XCTAssertEqual(plain.frame.midX, screen.midX)
    XCTAssertEqual(plain.frame.maxY, screen.maxY)
    XCTAssertLessThan(plain.visibleRect.width, open.visibleRect.width)
    XCTAssertLessThan(plain.visibleRect.height, open.visibleRect.height)
    XCTAssertFalse(plain.visibleRect.contains(CGPoint(x: open.visibleRect.midX, y: 10)))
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
