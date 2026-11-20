import AppKit
import SwiftUI
import TokenDogCore

enum IslandPage: String, CaseIterable {
  case overview, quota, breakdown
  var title: String {
    switch self {
    case .overview: String(localized: "总览")
    case .quota: String(localized: "额度")
    case .breakdown: String(localized: "分布")
    }
  }
}

enum IslandDestination {
  case dashboard, quota
  case tool(SourceKind, MenuPeriod)
  case model(String, MenuPeriod)
}

struct IslandContent: View {
  @ObservedObject var store: DesktopStore
  @ObservedObject var controller: IslandController
  @ObservedObject var quotas: QuotaCenter
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorScheme) private var appScheme
  @State private var selected = IslandPage.overview
  @State private var today: MenuUsageSummary?
  @State private var rankings: [MenuPeriod: IslandBreakdown.Ranking] = [:]

  var body: some View {
    if let layout = controller.layout {
      let contour = IslandContour(pill: layout.pill)
      let expanded = controller.expanded
      VStack(spacing: 0) {
        IslandBar(store: store, controller: controller, quotas: quotas, layout: layout)
          .frame(height: layout.barHeight).contentShape(Rectangle())
          .onTapGesture { open(.dashboard) }
        if expanded {
          expandedContent(layout)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controller.fitBody($0) }
        }
      }
      .frame(width: layout.visibleRect.width, height: layout.visibleRect.height, alignment: .top)
      .font(Theme.label).foregroundStyle(Theme.ink)
      .clipShape(contour).contentShape(contour)
      .background {
        contour.fill(layout.pill ? Theme.surface : Theme.notchSurface)
          .shadow(color: .black.opacity(expanded ? 0.2 : layout.pill ? 0.14 : 0), radius: expanded ? 10 : 5, y: expanded ? 4 : 2)
      }
      .overlay { if layout.pill { contour.stroke(Theme.border, lineWidth: 1) } }
      .environment(\.colorScheme, layout.pill ? appScheme : .dark)
      .animation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.86), value: layout.visibleRect.size)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .offset(x: layout.visibleRect.minX, y: layout.frame.height - layout.visibleRect.maxY)
    }
  }

  private func expandedContent(_ layout: IslandLayout) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 6) {
        SegmentStrip(options: IslandPage.allCases, value: $selected) { $0.title }
          .accessibilityIdentifier("island.pages")
        Spacer(minLength: 6)
        Button { refresh() } label: {
          Image(systemName: "arrow.clockwise").frame(width: 17, height: 19)
        }
        .buttonStyle(DashboardButton())
        .help("刷新数据和已启用的额度").accessibilityLabel("刷新").accessibilityIdentifier("island.refresh")
        .disabled(store.isScanning)
        Button { controller.openSettings() } label: {
          Image(systemName: "gearshape").frame(width: 17, height: 19)
        }
        .buttonStyle(DashboardButton())
        .help("设置").accessibilityLabel("设置").accessibilityIdentifier("island.settings")
        Button { open(.dashboard) } label: {
          Image(systemName: "house.fill").frame(width: 30, height: 19)
        }
        .buttonStyle(DashboardButton(prominent: true))
        .help("主页面").accessibilityLabel("主页面").accessibilityIdentifier("island.home")
      }
      switch selected {
      case .overview: IslandOverview(store: store, quotas: quotas, today: $today, open: open)
      case .quota: IslandQuotaPage(quotas: quotas, open: open) { controller.onSwipe = $0 }
      case .breakdown:
        IslandBreakdown(service: store.queryService, revision: store.revision, rankings: $rankings, open: open)
      }
      Divider()
      footer
    }
    .padding(.horizontal, layout.pill ? 16 : 24).padding(.top, 2).padding(.bottom, 12)
  }

  private var footer: some View {
    let live = store.scans.live
    return HStack(spacing: 7) {
      Image(systemName: "waveform.path.ecg").foregroundStyle(Theme.accent)
      Text(live.headline).lineLimit(1)
      if let rate = live.measuredRate {
        Text(ShortFormat.speed(rate)).foregroundStyle(Theme.accent).monospacedDigit().fixedSize()
      }
      Spacer(minLength: 6)
      if let updated = store.query.compact.updated {
        Text("更新于 \(updated.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: AppLanguage.locale)))")
          .foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
      }
    }
    .font(Theme.small).help(live.detail)
  }

  private func refresh() {
    if store.queryService == nil { Task { await store.bootstrap() } }
    else { store.refresh() }
    quotas.refreshAll()
  }

  private func open(_ destination: IslandDestination) {
    switch destination {
    case .dashboard: store.openSidebar(.dashboard)
    case .quota: store.openSidebar(.quota)
    case let .tool(source, period):
      store.openSidebar(.dashboard)
      focus(period) { $0.source = source }
    case let .model(model, period):
      store.openSidebar(.models)
      focus(period) { $0.model = model }
    }
    controller.openMain()
  }

  private func focus(_ period: MenuPeriod, _ change: (inout UsageFilter) -> Void) {
    var filter = store.filter
    filter.focusedDate = nil
    filter.preset = period == .today ? .today : .week
    change(&filter)
    store.filter = filter
  }
}

private struct IslandBar: View {
  @ObservedObject var store: DesktopStore
  @ObservedObject var controller: IslandController
  @ObservedObject var quotas: QuotaCenter
  let layout: IslandLayout

  private struct Wing {
    enum Icon {
      case symbol(String)
      case tool(SourceKind)
      case provider(String)
      case brand
    }
    var icon: Icon?
    var value = ""
    var label = ""

    var idealWidth: CGFloat {
      let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
      let text = value.isEmpty ? 0 : ceil((value as NSString).size(withAttributes: [.font: font]).width)
      let mark: CGFloat = icon == nil ? 0 : 14
      guard text + mark > 0 else { return 0 }
      return text + mark + (text > 0 && mark > 0 ? 4 : 0) + 2 * IslandLayout.shoulder
    }
  }

  var body: some View {
    let date = Date.now
    let metrics = store.islandConfiguration.metrics
    let usesAccount = metrics.contains { metric in
      switch metric { case .percent, .reset, .balance: true; default: false }
    }
    let options = usesAccount ? quotas.menuQuotaOptions(at: date) : []
    let timeline = MenuQuotaTimeline(metrics: metrics, options: options)
    if timeline.resets.contains(where: { $0 > date }) {
      TimelineView(timeline) { context in
        let tick = max(context.date, .now)
        wings(at: tick, options: quotas.menuQuotaOptions(at: tick))
      }.id(timeline)
    } else {
      wings(at: date, options: options)
    }
  }

  private func wings(at now: Date, options: [MenuQuotaOption]) -> some View {
    let config = store.islandConfiguration
    let left = wing(config.left, leading: true, options: options, at: now)
    let right = wing(config.right, leading: false, options: options, at: now)
    let tint = layout.pill ? Theme.accent : Theme.heroAccent
    let widths = IslandWings(left: left.idealWidth, right: right.idealWidth)
    if widths != controller.wings { DispatchQueue.main.async { controller.fitWings(widths) } }
    return HStack(spacing: 0) {
      content(left, tint: tint, active: store.scans.live.active)
        .frame(width: layout.compactLeft).frame(width: layout.leftWing, alignment: .trailing)
      Color.clear.frame(width: layout.gap)
      content(right, tint: tint, active: false)
        .frame(width: layout.compactRight).frame(width: layout.rightWing, alignment: .leading)
    }
  }

  private func wing(_ metric: MenuMetricChoice?, leading: Bool, options: [MenuQuotaOption], at now: Date) -> Wing {
    guard let metric else { return leading ? Wing(icon: .brand, label: "TokenDog") : Wing() }
    var reading = store.metricReading(metric, options: options, at: now, paired: false)
    let icon: Wing.Icon
    switch metric {
    case .tokens(_, let tool): icon = tool.map(Wing.Icon.tool) ?? .symbol("circle.grid.cross")
    case .dollars(_, let tool): icon = tool.map(Wing.Icon.tool) ?? .symbol("dollarsign.circle")
    case .speed(let tool):
      icon = tool.map(Wing.Icon.tool) ?? .symbol("speedometer")
      if reading.short == ShortFormat.speed(nil) {
        if tool == nil, let rate = store.scans.live.measuredRate {
          reading = .init(short: ShortFormat.speed(rate), description: store.scans.live.detail, scope: reading.scope)
        } else if let (date, rate, source) = store.query.compact.latestTimed, tool == nil || tool?.tool == source.tool {
          let stamp = date.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale))
          reading = .init(short: String(localized: "上次 ") + ShortFormat.speed(rate),
                          description: source.label + " · " + stamp, scope: reading.scope)
        }
      }
    case .percent(let id), .reset(let id), .balance(let id): icon = .provider(id.provider)
    }
    return Wing(icon: icon, value: reading.short, label: reading.description)
  }

  private func content(_ wing: Wing, tint: Color, active: Bool) -> some View {
    HStack(spacing: 4) {
      if let icon = wing.icon {
        Group {
          switch icon {
          case .symbol(let name): Image(systemName: name).foregroundStyle(tint)
          case .tool(let source): SourceBrandMark(source: source, size: 14)
          case .provider(let key): ProviderTile(key: key, size: 14)
          case .brand: Image(nsImage: TokenDogMark.image).resizable().scaledToFit().foregroundStyle(tint)
          }
        }
        .frame(width: 14, height: 14)
        .overlay(alignment: .topTrailing) {
          if active { Circle().fill(tint).frame(width: 5, height: 5).offset(x: 3, y: -3) }
        }
      }
      if !wing.value.isEmpty { Text(wing.value).lineLimit(1).minimumScaleFactor(0.7) }
    }
    .font(.system(size: 11, weight: .semibold)).monospacedDigit()
    .padding(.horizontal, IslandLayout.shoulder)
    .accessibilityElement(children: .ignore).accessibilityLabel(wing.label)
    .help(wing.label)
  }
}
