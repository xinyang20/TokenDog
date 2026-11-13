import AppKit
import SwiftUI

enum IslandShape: String, CaseIterable {
  case automatic, notch, pill
    var title: String {
        switch self {
        case .automatic: String(localized: "自动")
        case .notch: String(localized: "刘海")
        case .pill: String(localized: "药丸")
        }
    }
}

struct IslandDisplaySelection {
  /// Screen frames and the front window must both use Quartz global coordinates.
  static func index(screens: [CGRect], separateSpaces: Bool, frontWindow: CGRect?, fallback: Int?) -> Int? {
    guard !screens.isEmpty else { return nil }
    guard separateSpaces else { return 0 }
    if let window = frontWindow {
      var largest: CGFloat = 0
      var best: Int?
      for (index, screen) in screens.enumerated() {
        let overlap = screen.intersection(window)
        guard !overlap.isNull else { continue }
        let area = overlap.width * overlap.height
        if area > largest { largest = area; best = index }
      }
      if let best { return best }
    }
    return fallback.flatMap { screens.indices.contains($0) ? $0 : nil } ?? 0
  }
}

enum IslandMetric: String, CaseIterable {
  case today, cost, speed, quota
    var title: String {
        switch self {
        case .today: String(localized: "今日 token")
        case .cost: String(localized: "API 估值")
        case .speed: String(localized: "最近速度")
        case .quota: String(localized: "订阅额度")
        }
    }
}

struct IslandWings: Equatable {
  var left: CGFloat
  var right: CGFloat
}

struct IslandLayout: Equatable {
  let frame: CGRect
  let gap: CGFloat
  let barHeight: CGFloat
  let pill: Bool
  let compactWidth: CGFloat
  let visibleRect: CGRect

  let leftWing: CGFloat
  let rightWing: CGFloat
  static let shoulder: CGFloat = 12

  init(screen: CGRect, topInset: CGFloat, left: CGRect?, right: CGRect?, expanded: Bool,
       preferredWing: CGFloat = 56, preferredRightWing: CGFloat? = nil, bodyHeight: CGFloat = 275, shape: IslandShape = .automatic, menuInset: CGFloat = 0) {
    let notch = topInset > 0 && left != nil && right != nil
    pill = shape == .pill || (shape == .automatic && !notch)
    let topMargin = pill ? max(topInset, menuInset) + 6 : 0
    let leftEdge = left?.maxX ?? screen.midX
    let rightEdge = right?.minX ?? screen.midX
    let center = notch && !pill ? (leftEdge + rightEdge) / 2 : screen.midX
    gap = notch && !pill ? max(0, rightEdge - leftEdge) + 4 : 0
    barHeight = pill ? 32 : max(26, topInset)
    let leading = min(175, max(46, preferredWing))
    let trailing = min(175, max(46, preferredRightWing ?? preferredWing))
    compactWidth = min(screen.width, gap + leading + trailing)
    let width = min(screen.width, max(450, compactWidth))
    let height = min(max(0, screen.height - topMargin), barHeight + 385)
    frame = CGRect(
      x: min(max(screen.minX, center - width / 2), screen.maxX - width),
      y: screen.maxY - topMargin - height, width: width, height: height)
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
  var pill = false
  func path(in rect: CGRect) -> Path {
    if pill { return RoundedRectangle(cornerRadius: min(rect.height / 2, 22), style: .continuous).path(in: rect) }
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
    return IslandContour(pill: controller?.layout?.pill == true).path(in: CGRect(origin: .zero, size: activeRect.size)).contains(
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
  private var focusTimer: Timer?
  private var displayShape = IslandShape.automatic

  func setShape(_ shape: IslandShape) { displayShape = shape; updateGeometry() }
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
    observe(.default, NSWindow.didBecomeKeyNotification)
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
    focusTimer?.invalidate()
    focusTimer = nil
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
    guard let panel else { return }
    let screens = NSScreen.screens
    if screens.count > 1, focusTimer == nil {
      // Keyboard focus can move between windows of the same foreground application.
      let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
        MainActor.assumeIsolated { self?.updateScreen() }
      }
      timer.tolerance = 0.2
      focusTimer = timer
    } else if screens.count < 2 {
      focusTimer?.invalidate()
      focusTimer = nil
    }
    let bounds = screens.map { screen in
      let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
      return id.map { CGDisplayBounds($0.uint32Value) } ?? .zero
    }
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let normalWindows: [(pid: Int32, rect: CGRect)] = windows.compactMap { info in
      guard (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
            let pid = info[kCGWindowOwnerPID as String] as? NSNumber,
            let raw = info[kCGWindowBounds as String] as? NSDictionary,
            let rect = CGRect(dictionaryRepresentation: raw), !rect.isEmpty else { return nil }
      return (pid.int32Value, rect)
    }
    let fallback = screens.firstIndex { $0.frame.contains(NSEvent.mouseLocation) }
    guard let index = IslandDisplaySelection.index(screens: bounds, separateSpaces: NSScreen.screensHaveSeparateSpaces,
        frontWindow: normalWindows.first { $0.pid == front }?.rect, fallback: fallback) else { panel.orderOut(nil); return }
    let chosen = screens[index]
    if screen != chosen { expanded = false }
    screen = chosen
    let foremost = normalWindows.first { $0.rect.intersects(bounds[index]) }
    if foremost?.rect == bounds[index] || (foremost?.pid == front && NSApp.currentSystemPresentationOptions.contains(.fullScreen) && foremost?.rect.contains(CGPoint(x: bounds[index].midX, y: bounds[index].minY)) == true) {
      panel.orderOut(nil)
      expanded = false
      return
    }
    updateGeometry()
    if !panel.isVisible { panel.orderFrontRegardless() }
    pointerChanged()
  }

  private func updateGeometry() {
    guard let screen, let panel, let hitView else { return }
    let layout = IslandLayout(
      screen: screen.frame, topInset: screen.safeAreaInsets.top, left: screen.auxiliaryTopLeftArea,
      right: screen.auxiliaryTopRightArea, expanded: expanded, preferredWing: preferredWings.left,
      preferredRightWing: preferredWings.right, shape: displayShape,
      menuInset: max(0, screen.frame.maxY - screen.visibleFrame.maxY))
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
