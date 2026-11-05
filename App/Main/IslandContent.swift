import AppKit
import Charts
import SwiftUI
import TokenDogCore

struct IslandContent: View {
  @ObservedObject var store: DesktopStore
  @ObservedObject var controller: IslandController
  @ObservedObject var quotas: QuotaCenter
  @AppStorage("islandLeftMetric", store: DemoMode.defaults) private var leftMetric = IslandMetric.today
  @AppStorage("islandRightMetric", store: DemoMode.defaults) private var rightMetric = IslandMetric.cost
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    if let layout = controller.layout {
      let left = reading(leftMetric), right = reading(rightMetric)
      VStack(spacing: 0) {
        HStack(spacing: 0) {
          metric(left, width: layout.leftWing, label: leftMetric.rawValue)
          Color.clear.frame(width: layout.gap)
          metric(right, width: layout.rightWing, label: rightMetric.rawValue)
        }
        .frame(height: layout.barHeight)
        if controller.expanded {
          ScrollView(.vertical) {
            expandedContent
              .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controller.fitBody($0) }
          }.scrollBounceBehavior(.basedOnSize)
        }
      }
      .frame(width: layout.visibleRect.width, height: layout.visibleRect.height, alignment: .top)
      .foregroundStyle(.white)
      .background(Color(red: 0.025, green: 0.049, blue: 0.040), in: IslandContour())
      .overlay { IslandContour().stroke(Color.white.opacity(controller.expanded ? 0.16 : 0.04), lineWidth: 1) }
      .clipShape(IslandContour()).contentShape(IslandContour())
      .onTapGesture { controller.openMain() }
      .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: controller.expanded)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .offset(x: layout.visibleRect.minX)
      .onChange(of: max(left.idealWidth, right.idealWidth), initial: true) { _, width in controller.fitWings(width) }
    }
  }

  private var expandedContent: some View {
    let snap = store.query.compact
    return VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .top, spacing: 8) {
        period("今日", snap.today)
        period("近 7 天", snap.week)
        period("近 30 天", snap.month)
      }
      HStack(spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text("近 24 小时").font(.caption.weight(.semibold))
          Text("逐小时 token").font(.caption2).foregroundStyle(.white.opacity(0.68))
        }
        if let updated = snap.updated, !snap.trend.isEmpty,
           let hour = Calendar.current.dateInterval(of: .hour, for: updated) {
          Chart(snap.trend) { point in
            BarMark(x: .value("小时", point.date, unit: .hour), y: .value("Token", point.tokens), width: .ratio(0.75))
              .foregroundStyle(Theme.mint)
          }
          .chartXScale(domain: hour.start.addingTimeInterval(-86400)...hour.end)
          .chartXAxis(.hidden).chartYAxis(.hidden).frame(height: 34)
          .accessibilityLabel("近 24 小时逐小时用量")
        } else {
          Text("暂无小时记录").font(.caption).foregroundStyle(.white.opacity(0.65))
          Spacer()
        }
      }
      HStack(spacing: 8) {
        Image(systemName: "waveform.path.ecg").foregroundStyle(Theme.mint)
        VStack(alignment: .leading, spacing: 2) {
          Text(store.scans.live.headline).font(.caption.weight(.semibold))
          Text(store.scans.live.detail).font(.caption2).foregroundStyle(.white.opacity(0.7))
        }
        Spacer(minLength: 4)
        if let updated = snap.updated {
          Text("账本更新 " + updated.formatted(date: .omitted, time: .shortened))
            .font(.caption2).foregroundStyle(.white.opacity(0.65))
            .help(updated.formatted())
        }
      }
      if !quotas.favorites.isEmpty {
        TimelineView(.periodic(from: .now, by: 60)) { clock in
          VStack(alignment: .leading, spacing: 7) {
            ForEach(quotas.favorites) { quota($0, now: max(clock.date, .now)) }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 22).padding(.top, 6).padding(.bottom, 14)
  }

  private func quota(_ item: QuotaDisplayLine, now: Date) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        Text(item.label).fontWeight(.semibold)
        Spacer(minLength: 4)
        Text(item.value).monospacedDigit().multilineTextAlignment(.trailing)
      }.font(.caption)
      if let percent = item.usedPercent {
        SignalBar(ratio: percent / 100, color: percent < 70 ? Theme.mint : (percent < 90 ? .orange : .red), height: 3)
      }
      Text(item.reset.map { QuotaClock.resetDescription($0, now: now) }
           ?? ("观测于 " + item.observedAt.formatted(date: .abbreviated, time: .shortened)))
        .font(.caption2).foregroundStyle(.white.opacity(0.68))
    }.help("观测于 " + item.observedAt.formatted())
  }

  private func period(_ title: String, _ totals: LedgerTotals) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title).font(.caption2).foregroundStyle(.white.opacity(0.74))
      Text(totals.tokenText).font(.system(size: 19, weight: .bold, design: .rounded))
      Text(totals.costText).font(.caption.monospacedDigit()).foregroundStyle(Theme.mint)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading).padding(9)
    .background(.white.opacity(0.085), in: RoundedRectangle(cornerRadius: 8))
  }

  private struct Reading {
    let symbol: String
    let value: String
    let compact: String
    var idealWidth: CGFloat {
      let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
      return ceil((value as NSString).size(withAttributes: [.font: font]).width) + 18 + 2 * IslandLayout.shoulder
    }
  }

  private func reading(_ metric: IslandMetric) -> Reading {
    let value: String, compact: String, symbol: String
    switch metric {
    case .today:
      symbol = "circle.grid.cross"; value = store.query.compact.today.tokenText; compact = value
    case .cost:
      let totals = store.query.compact.today
      symbol = "dollarsign.circle"; value = totals.costText
      func money(_ n: Double, _ symbol: String) -> String {
        n >= 1000 ? symbol + n.formatted(.number.locale(Locale(identifier: "en_US")).notation(.compactName)
          .precision(.significantDigits(1...3))) : ShortFormat.money(n, currency: symbol == "$" ? "USD" : "CNY")
      }
      let amounts = [totals.usdEvents > 0 ? money(totals.usd, "$") : nil,
                     totals.cnyEvents > 0 ? money(totals.cny, "¥") : nil].compactMap { $0 }
      compact = amounts.isEmpty ? value : amounts.joined(separator: " / ")
    case .speed:
      symbol = "gauge.with.dots.needle.50percent"; value = store.scans.live.compactValue; compact = value
    case .quota:
      symbol = "chart.bar.xaxis"
      if let item = quotas.favorites.first {
        let prefix = item.retained ? "旧 " : ""
        value = prefix + item.value
        compact = prefix + (item.usedPercent.map { $0.formatted() + "%" } ?? item.value)
      } else { value = "—"; compact = value }
    }
    return Reading(symbol: symbol, value: value, compact: compact)
  }

  private func metric(_ reading: Reading, width: CGFloat, label: String) -> some View {
    HStack(spacing: 4) {
      Image(systemName: reading.symbol).foregroundStyle(Theme.mint).frame(width: 14)
      ViewThatFits(in: .horizontal) {
        Text(reading.value).fixedSize()
        Text(reading.compact).lineLimit(1).minimumScaleFactor(0.7)
      }
    }
    .font(.system(size: 11, weight: .semibold)).monospacedDigit()
    .padding(.horizontal, IslandLayout.shoulder)
    .frame(width: width)
    .accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityValue(reading.value)
    .help(label + " · " + reading.value)
  }
}
