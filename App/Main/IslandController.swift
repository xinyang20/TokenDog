import AppKit
import SwiftUI

enum IslandMetric: String, CaseIterable {
  case today = "今日 token"
  case cost = "API 估值"
  case speed = "最近速度"
  case quota = "订阅额度"
}

struct IslandLayout {
  let frame: CGRect
  let gap: CGFloat
  let barHeight: CGFloat
  let compactWidth: CGFloat
  let visibleRect: CGRect

  init(screen: CGRect, topInset: CGFloat, left: CGRect?, right: CGRect?, expanded: Bool) {
    let notch = topInset > 0 && left != nil && right != nil
    let leftEdge = left?.maxX ?? screen.midX
    let rightEdge = right?.minX ?? screen.midX
    let center = notch ? (leftEdge + rightEdge) / 2 : screen.midX
    gap = notch ? max(0, rightEdge - leftEdge) + 4 : 8
    barHeight = max(26, topInset)
    compactWidth = min(screen.width, gap + (notch ? 136 : 148))
    let width = min(screen.width, max(360, compactWidth + 16))
    let height = min(screen.height, barHeight + 214)
    frame = CGRect(
      x: min(max(screen.minX, center - width / 2), screen.maxX - width),
      y: screen.maxY - height, width: width, height: height)
    let visibleWidth = expanded ? width : compactWidth
    let visibleHeight = expanded ? height : barHeight
    // Window coordinates are bottom-left based. The black surface remains top-anchored.
    visibleRect = CGRect(
      x: (width - visibleWidth) / 2, y: height - visibleHeight, width: visibleWidth,
      height: visibleHeight)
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
  @Published private(set) var gap: CGFloat = 8
  @Published private(set) var compactWidth: CGFloat = 156
  @Published private(set) var barHeight: CGFloat = 26
  private var panel: IslandPanel?
  private var hitView: IslandHitView?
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
    harnessMonitor = enabled ? store.scans.harnessMonitor : nil
    guard enabled else {
      disable()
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
      right: screen.auxiliaryTopRightArea, expanded: expanded)
    if gap != layout.gap { gap = layout.gap }
    if barHeight != layout.barHeight { barHeight = layout.barHeight }
    if compactWidth != layout.compactWidth { compactWidth = layout.compactWidth }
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
      if inside { harnessMonitor?.refreshProcesses() }
      updateGeometry()
    }
    let passthrough = !hitView.interactive(local)
    if panel.ignoresMouseEvents != passthrough { panel.ignoresMouseEvents = passthrough }
  }

  func openMain() { onOpen?() }
}

private struct IslandContent: View {
  @ObservedObject var store: DesktopStore
  @ObservedObject var controller: IslandController
  @ObservedObject var quotas: QuotaCenter
  @AppStorage("islandLeftMetric", store: DemoMode.defaults) private var leftMetric = IslandMetric.today
  @AppStorage("islandRightMetric", store: DemoMode.defaults) private var rightMetric = IslandMetric.cost
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    GeometryReader { bounds in
      let width = controller.expanded ? bounds.size.width : controller.compactWidth
      let height = controller.expanded ? bounds.size.height : controller.barHeight
      VStack(spacing: 0) {
        HStack(spacing: 0) {
          metric(leftMetric)
          Color.clear.frame(width: controller.gap)
          metric(rightMetric)
        }.font(.system(size: 10, weight: .semibold)).monospacedDigit().frame(
          height: controller.barHeight)
        if controller.expanded {
          VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
            row("今日", store.query.compact.today.tokenText, store.query.compact.today.costText)
            row("近 7 天", store.query.compact.week.tokenText, store.query.compact.week.costText)
            row("近 30 天", store.query.compact.month.tokenText, store.query.compact.month.costText)
            }
            ForEach(quotas.favorites.prefix(3)) { item in
              VStack(spacing: 2) {
                HStack {
                  Text(item.label).lineLimit(1)
                  Spacer()
                  Text(item.value)
                }
                .font(.caption2)
                if let percent = item.usedPercent {
                  SignalBar(ratio: percent / 100, color: percent < 70 ? Theme.mint : (percent < 90 ? .orange : .red), height: 3)
                }
              }.help(item.observedAt.formatted())
            }
            HStack(spacing: 7) {
              Image(systemName: "waveform.path.ecg").foregroundStyle(Theme.mint)
              VStack(alignment: .leading, spacing: 1) {
                Text(store.scans.live.headline).font(.system(size: 11, weight: .semibold))
                Text(store.scans.live.detail).font(.system(size: 10)).foregroundStyle(.white.opacity(0.68)).lineLimit(1)
              }
            }
          }.padding(.horizontal, 26).padding(.top, 5)
        }
      }
      .frame(width: width, height: height, alignment: .top)
      .foregroundStyle(.white).background(Color(red: 0.025, green: 0.049, blue: 0.040), in: IslandContour())
      .overlay { IslandContour().stroke(Color.white.opacity(controller.expanded ? 0.16 : 0.04), lineWidth: 1) }
      .clipShape(IslandContour()).contentShape(IslandContour())
      .onTapGesture { controller.openMain() }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: controller.expanded)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
  }

  private func row(_ title: String, _ tokens: String, _ cost: String) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title).font(.system(size: 10)).foregroundStyle(.white.opacity(0.70))
      Text(tokens).font(.system(size: 17, weight: .bold, design: .rounded)).monospacedDigit()
      Text(cost).font(.system(size: 10)).foregroundStyle(Theme.mint)
    }.lineLimit(1).minimumScaleFactor(0.65)
      .frame(maxWidth: .infinity, alignment: .leading).padding(7)
      .background(.white.opacity(0.085), in: RoundedRectangle(cornerRadius: 8))
  }

  private func metric(_ metric: IslandMetric) -> some View {
    let value: String
    let icon: String
    switch metric {
    case .today:
      value = store.query.compact.today.tokenText
      icon = "circle.grid.cross"
    case .cost:
      value = store.query.compact.today.costText
      icon = "dollarsign.circle"
    case .speed:
      value = store.scans.live.compactValue
      icon = "gauge.with.dots.needle.50percent"
    case .quota:
      value = quotas.favorites.first.map { ($0.retained ? "旧 " : "") + $0.value } ?? "—"
      icon = "chart.bar.xaxis"
    }
    return HStack(spacing: 3) {
      Image(systemName: icon).foregroundStyle(.mint)
      Text(value).lineLimit(1).minimumScaleFactor(0.6)
    }.frame(maxWidth: .infinity).accessibilityLabel(metric.rawValue)
  }
}
