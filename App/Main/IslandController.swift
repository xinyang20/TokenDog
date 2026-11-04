import AppKit
import SwiftUI

enum IslandMetric: String, CaseIterable {
    case today = "今日 token", cost = "API 估值", speed = "最近速度", quota = "订阅额度"
}

struct IslandLayout {
    let frame: CGRect
    let gap: CGFloat
    let barHeight: CGFloat

    init(screen: CGRect, topInset: CGFloat, left: CGRect?, right: CGRect?, expanded: Bool) {
        let hasNotch = topInset > 0 && left != nil && right != nil
        let leftEdge = left?.maxX ?? screen.midX
        let rightEdge = right?.minX ?? screen.midX
        let center = hasNotch ? (leftEdge + rightEdge) / 2 : screen.midX
        gap = hasNotch ? max(0, rightEdge - leftEdge) + 4 : 10
        barHeight = max(26, topInset)
        let width = min(screen.width, max(gap + 190, expanded ? 400 : 0))
        let height = expanded ? barHeight + 200 : barHeight
        frame = CGRect(x: min(max(screen.minX, center - width / 2), screen.maxX - width),
                       y: screen.maxY - height, width: width, height: height)
    }
}

@MainActor final class IslandController: ObservableObject {
    @Published private(set) var expanded = false
    @Published private(set) var gap: CGFloat = 10
    @Published private(set) var barHeight: CGFloat = 26
    private var panel: NSPanel?
    private var timer: Timer?
    private var onOpen: (() -> Void)?
    private var lastFrame: CGRect = .zero

    func configure(enabled: Bool, store: DesktopStore, onOpen: @escaping () -> Void) {
        self.onOpen = onOpen
        guard enabled else {
            timer?.invalidate()
            timer = nil
            panel?.orderOut(nil)
            panel = nil
            expanded = false
            lastFrame = .zero
            return
        }
        if panel == nil {
            let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                 backing: .buffered, defer: false)
            window.isFloatingPanel = true
            window.identifier = NSUserInterfaceItemIdentifier("TokenDog.Island")
            window.level = .statusBar
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = false
            window.hidesOnDeactivate = false
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            window.contentView = NSHostingView(rootView: IslandView(store: store, controller: self))
            panel = window
            timer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateFrame() }
            }
        }
        updateFrame()
    }

    func hover(_ flag: Bool) {
        guard expanded != flag else { return }
        expanded = flag
        updateFrame()
    }

    func openMain() { onOpen?() }

    private func updateFrame() {
        guard let panel,
              let screen = NSScreen.screens.first(where: { $0.safeAreaInsets.top > 0 }) ?? NSScreen.main else { return }
        if NSApp.currentSystemPresentationOptions.contains(.fullScreen) {
            if panel.isVisible { panel.orderOut(nil); expanded = false }
            return
        }
        let layout = IslandLayout(screen: screen.frame, topInset: screen.safeAreaInsets.top,
                                  left: screen.auxiliaryTopLeftArea, right: screen.auxiliaryTopRightArea,
                                  expanded: expanded)
        if gap != layout.gap { gap = layout.gap }
        if barHeight != layout.barHeight { barHeight = layout.barHeight }
        if lastFrame != layout.frame {
            panel.setFrame(layout.frame, display: true)
            lastFrame = layout.frame
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
        // Rounded, transparent corner pixels must leave the menu bar beneath clickable.
        let mouse = NSEvent.mouseLocation
        let local = CGPoint(x: mouse.x - layout.frame.minX, y: mouse.y - layout.frame.minY)
        let visibleShape = NSBezierPath(roundedRect: CGRect(origin: .zero, size: layout.frame.size), xRadius: 10, yRadius: 10)
        panel.ignoresMouseEvents = layout.frame.contains(mouse) && !visibleShape.contains(local)
    }
}

private struct IslandView: View {
    @ObservedObject var store: DesktopStore
    @ObservedObject var controller: IslandController
    @ObservedObject private var quotas = QuotaCenter.shared
    @AppStorage("islandLeftMetric") private var leftMetric = IslandMetric.today
    @AppStorage("islandRightMetric") private var rightMetric = IslandMetric.cost

    init(store: DesktopStore, controller: IslandController) {
        self.store = store
        self.controller = controller
    }

    private func display(_ item: IslandMetric) -> String {
        switch item {
        case .today: store.overview.today.tokenText
        case .cost: store.overview.today.costText
        case .speed: store.overview.latestTimed.map { "最近 " + speedLabel($0.1, "tok/s") } ?? "无计时"
        case .quota: quotas.summary
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text(display(leftMetric))
                    .foregroundStyle(.mint).accessibilityLabel(leftMetric.rawValue)
                    .frame(maxWidth: .infinity)
                Color.clear.frame(width: controller.gap)
                Text(display(rightMetric))
                    .frame(maxWidth: .infinity).accessibilityLabel(rightMetric.rawValue)
            }
            .font(.system(size: 11, weight: .semibold)).monospacedDigit()
            .lineLimit(1).minimumScaleFactor(0.6).padding(.horizontal, 5).frame(height: controller.barHeight)
            if controller.expanded {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach([("今日", store.overview.today), ("近 7 天", store.overview.week),
                             ("近 30 天", store.overview.month), ("全部", store.overview.all)], id: \.0) { label, values in
                        HStack { Text(label); Spacer(); Text(values.tokenText); Text(values.costText).foregroundStyle(.gray) }
                    }
                    Divider().overlay(.gray)
                    if let (stamp, speed, source) = store.overview.latestTimed {
                        Text("最近一次 · \(source.label) · \(speedLabel(speed, "tok/s")) · \(stamp.formatted(date: .abbreviated, time: .shortened))")
                    } else { Text("尚无有效计时").foregroundStyle(.gray) }
                    Text(quotas.summary).lineLimit(2).foregroundStyle(.mint)
                    Button("打开用量总览") { controller.openMain() }
                }
                .font(.caption).monospacedDigit().padding(.horizontal, 18).padding(.vertical, 8)
                Spacer(minLength: 0)
            }
        }.foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.black, in: RoundedRectangle(cornerRadius: 10))
        .onHover { controller.hover($0) }
        .onTapGesture { controller.openMain() }
    }
}
