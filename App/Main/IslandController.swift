import AppKit
import SwiftUI

enum IslandMetric: String, CaseIterable {
  case today = "今日 token"
  case cost = "API 估值"
  case speed = "最近速度"
  case quota = "订阅额度"
}

struct IslandWings: Equatable {
  var left: CGFloat
  var right: CGFloat
}

struct IslandLayout: Equatable {
  let frame: CGRect
  let gap: CGFloat
  let barHeight: CGFloat
  let compactWidth: CGFloat
  let visibleRect: CGRect

  let leftWing: CGFloat
  let rightWing: CGFloat
  static let shoulder: CGFloat = 12

  init(screen: CGRect, topInset: CGFloat, left: CGRect?, right: CGRect?, expanded: Bool,
       preferredWing: CGFloat = 56, preferredRightWing: CGFloat? = nil, bodyHeight: CGFloat = 275) {
    let notch = topInset > 0 && left != nil && right != nil
    let leftEdge = left?.maxX ?? screen.midX
    let rightEdge = right?.minX ?? screen.midX
    let center = notch ? (leftEdge + rightEdge) / 2 : screen.midX
    gap = notch ? max(0, rightEdge - leftEdge) + 4 : 8
    barHeight = max(26, topInset)
    let leading = min(175, max(46, preferredWing))
    let trailing = min(175, max(46, preferredRightWing ?? preferredWing))
    compactWidth = min(screen.width, gap + leading + trailing)
    let width = min(screen.width, max(450, compactWidth))
    let height = min(screen.height, barHeight + 385)
    frame = CGRect(
      x: min(max(screen.minX, center - width / 2), screen.maxX - width),
      y: screen.maxY - height, width: width, height: height)
    let visibleWidth = expanded ? width : compactWidth
    let visibleHeight = expanded ? min(height, barHeight + bodyHeight) : min(height, barHeight)
    let origin = expanded ? 0 : min(max(0, center - frame.minX - leading - gap / 2), width - visibleWidth)
    visibleRect = CGRect(x: origin, y: height - visibleHeight, width: visibleWidth, height: visibleHeight)
    leftWing = max(0, min(visibleWidth - gap, center - frame.minX - origin - gap / 2))
    rightWing = max(0, visibleWidth - leftWing - gap)
  }
}

/// Upper shoulders curve into the black surface; the lower corners curve out.
struct IslandContour: Shape {
  func path(in rect: CGRect) -> Path {
    let r = min(10, rect.height / 3)
    var path = Path()
    path.move(to: CGPoint(x: rect.minX, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
    path.addQuadCurve(
      to: CGPoint(x: rect.maxX - r, y: rect.minY + r),
      control: CGPoint(x: rect.maxX - r, y: rect.minY))
    path.addLine(to: CGPoint(x: rect.maxX - r, y: rect.maxY - r))
    path.addQuadCurve(
      to: CGPoint(x: rect.maxX - 2 * r, y: rect.maxY),
      control: CGPoint(x: rect.maxX - r, y: rect.maxY))
    path.addLine(to: CGPoint(x: rect.minX + 2 * r, y: rect.maxY))
    path.addQuadCurve(
      to: CGPoint(x: rect.minX + r, y: rect.maxY - r),
      control: CGPoint(x: rect.minX + r, y: rect.maxY))
    path.addLine(to: CGPoint(x: rect.minX + r, y: rect.minY + r))
    path.addQuadCurve(
      to: CGPoint(x: rect.minX, y: rect.minY), control: CGPoint(x: rect.minX + r, y: rect.minY))
    path.closeSubpath()
    return path
  }
}

private final class IslandPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

@MainActor private final class IslandHitView: NSView {
  weak var controller: IslandController?
  var activeRect = CGRect.zero {
    didSet { if activeRect != oldValue { rebuildTracking() } }
  }
  private var area: NSTrackingArea?

  private func rebuildTracking() {
    if let area { removeTrackingArea(area) }
    guard !activeRect.isEmpty else {
      area = nil
      return
    }
    let next = NSTrackingArea(
      rect: activeRect, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil
    )
    area = next
    addTrackingArea(next)
  }

  func interactive(_ point: NSPoint) -> Bool {
    guard activeRect.contains(point) else { return false }
    let flippedPoint = CGPoint(x: point.x - activeRect.minX, y: activeRect.maxY - point.y)
    return IslandContour().path(in: CGRect(origin: .zero, size: activeRect.size)).contains(
      flippedPoint)
  }
  override func hitTest(_ point: NSPoint) -> NSView? {
    interactive(point) ? super.hitTest(point) : nil
  }
  override func mouseEntered(with event: NSEvent) { controller?.pointerChanged() }
  override func mouseExited(with event: NSEvent) { controller?.pointerChanged() }
}

@MainActor final class IslandController: ObservableObject {
  @Published private(set) var expanded = false
  @Published private(set) var layout: IslandLayout?
  private var preferredWings = IslandWings(left: 56, right: 56)
  private var panel: IslandPanel?
  private var hitView: IslandHitView?
  private var onExpand: (() -> Void)?
  private var onOpen: (() -> Void)?
  private weak var harnessMonitor: HarnessMonitor?
  private var observers: [(NotificationCenter, NSObjectProtocol)] = []
  private var monitors: [Any] = []
  private var screen: NSScreen?
  private let pointerLocation: () -> NSPoint

  init(pointerLocation: @escaping () -> NSPoint = { NSEvent.mouseLocation }) {
    self.pointerLocation = pointerLocation
  }

  func configure(enabled: Bool, store: DesktopStore, quotas: QuotaCenter = .shared, onOpen: @escaping () -> Void) {
    self.onOpen = onOpen
    onExpand = { [weak store, weak quotas] in if let quotas { store?.refreshOpenedSurface(quotas: quotas) } }
    harnessMonitor = enabled ? store.scans.harnessMonitor : nil
    guard enabled else {
      if panel != nil { disable() }
      return
    }
    if panel == nil {
      let p = IslandPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
        defer: false)
      p.identifier = NSUserInterfaceItemIdentifier("TokenDog.Island")
      p.isFloatingPanel = true
      p.level = .statusBar
      p.backgroundColor = .clear
      p.isOpaque = false
      p.hasShadow = false
      p.hidesOnDeactivate = false
      p.isMovableByWindowBackground = false
      p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
      let hit = IslandHitView()
      hit.controller = self
      let host = NSHostingView(rootView: IslandContent(store: store, controller: self, quotas: quotas))
      host.translatesAutoresizingMaskIntoConstraints = false
      hit.addSubview(host)
      NSLayoutConstraint.activate([
        host.leadingAnchor.constraint(equalTo: hit.leadingAnchor),
        host.trailingAnchor.constraint(equalTo: hit.trailingAnchor),
        host.topAnchor.constraint(equalTo: hit.topAnchor),
        host.bottomAnchor.constraint(equalTo: hit.bottomAnchor),
      ])
      p.contentView = hit
      panel = p
      hitView = hit
      installObservers()
    }
    updateScreen()
  }

  private func installObservers() {
    func observe(_ center: NotificationCenter, _ name: Notification.Name) {
      let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.updateScreen() }
      }
      observers.append((center, token))
    }
    observe(.default, NSApplication.didChangeScreenParametersNotification)
    let workspace = NSWorkspace.shared.notificationCenter
    for name in [
      NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didActivateApplicationNotification,
      NSWorkspace.didWakeNotification,
    ] {
      observe(workspace, name)
    }
    // NSTrackingArea receives enter/exit on the black surface. While the window
    // is fully click-through a mouse move re-arms it on entering that surface.
    if let global = NSEvent.addGlobalMonitorForEvents(
      matching: .mouseMoved,
      handler: { [weak self] _ in
        MainActor.assumeIsolated { self?.pointerChanged() }
      })
    {
      monitors.append(global)
    }
    if let local = NSEvent.addLocalMonitorForEvents(
      matching: .mouseMoved,
      handler: { [weak self] event in
        MainActor.assumeIsolated { self?.pointerChanged() }
        return event
      })
    {
      monitors.append(local)
    }
  }

  private func disable() {
    for (center, token) in observers { center.removeObserver(token) }
    observers.removeAll()
    for token in monitors { NSEvent.removeMonitor(token) }
    monitors.removeAll()
    panel?.orderOut(nil)
    panel?.contentView = nil
    panel = nil
    hitView = nil
    screen = nil
    expanded = false
    onOpen = nil
  }

  private func updateScreen() {
    guard let panel,
      let chosen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main
    else {
      panel?.orderOut(nil)
      return
    }
    screen = chosen
    guard !isFullscreen(on: chosen) else {
      panel.orderOut(nil)
      if expanded { expanded = false }
      return
    }
    updateGeometry()
    if !panel.isVisible { panel.orderFrontRegardless() }
    pointerChanged()
  }

  private func isFullscreen(on screen: NSScreen) -> Bool {
    if NSApp.currentSystemPresentationOptions.contains(.fullScreen) { return true }
    guard let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
      let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
      let windows = CGWindowListCopyWindowInfo(
        [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    else { return false }
    let target = CGDisplayBounds(display.uint32Value)
    return windows.contains { window in
      guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == front,
        (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
        let bounds = window[kCGWindowBounds as String] as? NSDictionary,
        let rect = CGRect(dictionaryRepresentation: bounds)
      else { return false }
      return rect.equalTo(target)
    }
  }

  private func updateGeometry() {
    guard let screen, let panel, let hitView else { return }
    let layout = IslandLayout(
      screen: screen.frame, topInset: screen.safeAreaInsets.top, left: screen.auxiliaryTopLeftArea,
      right: screen.auxiliaryTopRightArea, expanded: expanded, preferredWing: preferredWings.left,
      preferredRightWing: preferredWings.right)
    if self.layout != layout { self.layout = layout }
    if panel.frame != layout.frame { panel.setFrame(layout.frame, display: true) }
    hitView.activeRect = layout.visibleRect
  }

  func pointerChanged() { pointerChanged(at: pointerLocation()) }

  func pointerChanged(at location: NSPoint) {
    guard let panel, let hitView, panel.isVisible else { return }
    let local = panel.convertPoint(fromScreen: location)
    let inside = hitView.interactive(local)
    if expanded != inside {
      expanded = inside
      if inside { harnessMonitor?.refreshProcesses(); onExpand?() }
      updateGeometry()
    }
    let passthrough = !hitView.interactive(local)
    if panel.ignoresMouseEvents != passthrough { panel.ignoresMouseEvents = passthrough }
  }

  func fitWings(_ widths: IslandWings) {
    guard widths != preferredWings else { return }
    preferredWings = widths
    updateGeometry()
  }

  func openMain() { onOpen?() }
}
