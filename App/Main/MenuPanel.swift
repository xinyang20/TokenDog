import AppKit
import Charts
import SwiftUI

/// A small template mark so the system supplies the correct menu-bar appearance.
@MainActor enum TokenDogMark {
  static let image: NSImage = {
    let icon = NSImage(size: NSSize(width: 19, height: 17), flipped: false) { _ in
      let line = NSBezierPath()
      line.move(to: NSPoint(x: 2, y: 11))
      line.line(to: NSPoint(x: 4.3, y: 7.8))
      line.line(to: NSPoint(x: 9.2, y: 7.8))
      line.line(to: NSPoint(x: 11.7, y: 12))
      line.line(to: NSPoint(x: 12.4, y: 15.1))
      line.line(to: NSPoint(x: 15.3, y: 12))
      line.line(to: NSPoint(x: 17.6, y: 11.1))
      line.line(to: NSPoint(x: 16.5, y: 9.2))
      line.line(to: NSPoint(x: 14.1, y: 9.1))
      line.line(to: NSPoint(x: 12.8, y: 3))
      line.move(to: NSPoint(x: 4.8, y: 7.5))
      line.line(to: NSPoint(x: 3.9, y: 3))
      line.move(to: NSPoint(x: 8.1, y: 4.6))
      line.line(to: NSPoint(x: 12.9, y: 4.6))
      line.lineWidth = 1.8
      line.lineJoinStyle = .round
      line.lineCapStyle = .round
      NSColor.black.setStroke()
      line.stroke()
      return true
    }
    icon.isTemplate = true
    return icon
  }()
}

struct StatusPanel: View {
  @ObservedObject var store: DesktopStore
  @ObservedObject var quotas = QuotaCenter.shared
  @ObservedObject var updates = UpdateCenter.shared
  @AppStorage("menuPanelPeriod", store: DemoMode.defaults) private var period: MenuPeriod = .today
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings
  @Environment(\.dismiss) private var dismiss
  @State private var anchor = Date.now
  @State private var retry = 0

  var body: some View {
    if updates.isRequired { requiredUpdate } else { panel }
  }

  private var requiredUpdate: some View {
    VStack(alignment: .leading, spacing: 13) {
      BrandLockup(compact: true)
      Text("需要更新 TokenDog").font(Theme.label.weight(.semibold))
      HStack(spacing: 8) {
        Button("查看更新") {
          dismiss()
          openWindow(id: "dashboard")
          NSApp.activate(ignoringOtherApps: true)
        }.buttonStyle(DashboardButton(prominent: true))
        Spacer(minLength: 2)
        Button("退出") { NSApp.terminate(nil) }.buttonStyle(DashboardButton())
      }
    }
    .font(Theme.label).foregroundStyle(Theme.ink)
    .padding(15).frame(width: 332).background(Theme.background)
  }

  private var panel: some View {
    VStack(alignment: .leading, spacing: 13) {
      HStack {
        BrandLockup(compact: true)
        Spacer(minLength: 6)
        SegmentStrip(options: MenuPeriod.allCases, value: $period) { $0.title }
          .accessibilityIdentifier("menu.period")
      }

      if let window = MenuUsageWindow(period, now: anchor, calendar: TrendRange.calendar) {
        MenuUsageSection(window: window, service: store.queryService, revision: store.revision,
                         retry: retry, phase: store.query.phase)
          .id(window)
      }
      if quotas.trackedMenuQuotas?.isEmpty != true {
        Divider()
        MenuFavoriteQuotas(center: quotas)
      }
      if let bank = quotas.visibleBankedResets {
        Divider()
        BankedResetView(inventory: bank, now: .now, retained: quotas.menuRetainsFailedReading(for: "codex"))
      }
      Divider()
      UpdateEntry(center: updates) {
        dismiss()
        updates.showsDetails = true
        openWindow(id: "dashboard")
        NSApp.activate(ignoringOtherApps: true)
      }

      HStack(spacing: 8) {
        Button {
          dismiss()
          store.page = .dashboard
          openWindow(id: "dashboard")
          NSApp.activate(ignoringOtherApps: true)
        } label: {
          Image(systemName: "house.fill").frame(width: 52, height: 20)
        }
        .buttonStyle(DashboardButton(prominent: true))
        .help("主页面").accessibilityLabel("主页面").accessibilityIdentifier("menu.home")

        Spacer(minLength: 2)
        if let updated = store.query.compact.updated {
          Text("更新于 \(updated.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: AppLanguage.locale)))")
            .font(Theme.small).foregroundStyle(Theme.muted).lineLimit(1)
        }
        Button {
          retry += 1
          if store.queryService == nil { Task { await store.bootstrap() } }
          else { store.refresh() }
          quotas.refreshAll()
        } label: {
          Image(systemName: "arrow.clockwise").frame(width: 17, height: 20)
        }
        .buttonStyle(DashboardButton())
        .help("刷新数据和已启用的额度").accessibilityLabel("刷新").accessibilityIdentifier("menu.refresh")
        .disabled(store.isScanning)

        Button {
          dismiss()
          openSettings()
          NSApp.activate(ignoringOtherApps: true)
        } label: {
          Image(systemName: "gearshape").frame(width: 17, height: 20)
        }
        .buttonStyle(DashboardButton())
        .help("设置").accessibilityLabel("设置").accessibilityIdentifier("menu.settings")
      }
    }
    .font(Theme.label).foregroundStyle(Theme.ink)
    .padding(15).frame(width: 332).background(Theme.background)
    .onReceive(NotificationCenter.calendarChangesOnMain) { _ in anchor = .now }
    .onChange(of: store.revision) {
      if !Calendar.current.isDateInToday(anchor) { anchor = .now }
    }
    .task {
      anchor = .now
      await store.bootstrap()
      if let observed = store.query.compact.updated, !Calendar.current.isDateInToday(observed) {
        await store.clockChanged()
      }
    }
  }
}
