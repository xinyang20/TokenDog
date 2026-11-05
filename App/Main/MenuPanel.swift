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

struct MenuLabel: View {
  @ObservedObject var store: DesktopStore
  @AppStorage("menuShowsTokens", store: DemoMode.defaults) private var showsTokens = true

  var body: some View {
    HStack(spacing: 4) {
      Image(nsImage: TokenDogMark.image)
      if showsTokens { Text(store.query.compact.today.tokenText).monospacedDigit() }
    }.accessibilityLabel("TokenDog，今日 \(store.query.compact.today.tokenText) token")
  }
}

struct StatusPanel: View {
  @ObservedObject var store: DesktopStore
  @ObservedObject var quotas = QuotaCenter.shared
  @Environment(\.openWindow) private var openWindow
  @Environment(\.openSettings) private var openSettings
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    let snap = store.query.compact
    VStack(alignment: .leading, spacing: 13) {
      HStack {
        BrandLockup(compact: true)
        Spacer()
        Text("今天").font(Theme.small).foregroundStyle(Theme.muted)
      }
      VStack(alignment: .leading, spacing: 11) {
      HStack(alignment: .top, spacing: 16) {
        metric("Token 用量", value: snap.today.tokenText)
        metric(
          "API 等价美元", value: snap.today.usdEvents > 0 ? ShortFormat.money(snap.today.usd) : "—")
      }
      VStack(alignment: .leading, spacing: 6) {
        Text("近 24 小时").font(Theme.small).foregroundStyle(Theme.onHero.opacity(0.74))
        if snap.trend.isEmpty {
          Text("暂无小时记录").font(Theme.small).foregroundStyle(Theme.onHero.opacity(0.74)).frame(height: 36)
        } else {
          Chart(snap.trend) { point in
            AreaMark(x: .value("小时", point.date), y: .value("Token", point.tokens))
              .foregroundStyle(
                LinearGradient(
                  colors: [Theme.heroAccent.opacity(0.30), .clear], startPoint: .top, endPoint: .bottom)
              )
            LineMark(x: .value("小时", point.date), y: .value("Token", point.tokens))
              .foregroundStyle(Theme.heroAccent).lineStyle(StrokeStyle(lineWidth: 1.7))
            if snap.trend.count == 1 {
              PointMark(x: .value("小时", point.date), y: .value("Token", point.tokens))
                .foregroundStyle(Theme.heroAccent)
            }
          }.chartXAxis(.hidden).chartYAxis(.hidden).frame(height: 36)
        }
      }
      }.padding(14).foregroundStyle(Theme.onHero).background(LinearGradient(colors:[Theme.heroStart,Theme.heroEnd], startPoint:.topLeading, endPoint:.bottomTrailing), in: RoundedRectangle(cornerRadius:12))
      if quotas.favorites.isEmpty {
        Text("尚无关注的额度").font(Theme.small).foregroundStyle(Theme.muted)
      } else {
        VStack(alignment: .leading, spacing: 9) {
          Text("关注的额度").font(Theme.label.weight(.semibold)).foregroundStyle(Theme.ink)
          ForEach(quotas.favorites.prefix(3)) { item in MeterLine(item: item, showsObservation: item.retained) }
        }.padding(.horizontal, 3)
      }
      HStack(spacing: 4) {
        Image(systemName: "clock")
        if let updated = snap.updated {
          Text("更新于 \(updated.formatted(date:.omitted,time:.shortened))")
        } else {
          Text("尚未刷新")
        }
      }.font(Theme.small).foregroundStyle(Theme.muted)
      HStack {
        Button("打开主窗口") {
          dismiss()
          store.page = .dashboard
          openWindow(id: "dashboard")
          NSApp.activate(ignoringOtherApps: true)
        }.buttonStyle(DashboardButton(prominent: true))
        Spacer()
        Button {
          store.refresh()
          quotas.refreshAll()
        } label: {
          Image(systemName: "arrow.clockwise")
        }
        .help("刷新数据和已启用的额度").disabled(store.isScanning)
        Button {
          dismiss()
          openSettings()
          NSApp.activate(ignoringOtherApps: true)
        } label: {
          Image(systemName: "gearshape")
        }.help("设置")
      }.controlSize(.small)
    }
    .font(.system(size: 12)).foregroundStyle(Theme.ink)
    .padding(16).frame(width: 332).background(Theme.background)
    .task {
      await store.bootstrap()
      store.refreshOpenedSurface(quotas: quotas)
      if let observed = store.query.compact.updated, !Calendar.current.isDateInToday(observed) {
        await store.clockChanged()
      }
    }
  }

  private func metric(_ title: String, value: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title).font(Theme.small).foregroundStyle(Theme.onHero.opacity(0.78))
      Text(value).font(.system(size: 26, weight: .bold, design: .rounded).monospacedDigit()).lineLimit(1)
        .minimumScaleFactor(0.65)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}
