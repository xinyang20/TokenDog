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
  @Environment(\.colorScheme) private var appScheme
  private var foreground: Color { controller.layout?.pill == true ? Theme.ink : Theme.onHero }
  private var highlight: Color { controller.layout?.pill == true ? Theme.accent : Theme.notchAccent }
  @State private var selected = Page.overview
  @State private var quotaAnchor: String?

  var body: some View {
    if let layout = controller.layout {
      let left = reading(leftMetric), right = reading(rightMetric)
      VStack(spacing: 0) {
        HStack(spacing: 0) {
          metric(left, width: layout.leftWing, label: leftMetric.title)
          Color.clear.frame(width: layout.gap)
          metric(right, width: layout.rightWing, label: rightMetric.title)
        }
        .frame(height: layout.barHeight).contentShape(Rectangle())
        .onTapGesture { controller.openMain() }
        if controller.expanded {
          ScrollView(.vertical) {
            expandedContent
          }.scrollBounceBehavior(.basedOnSize)
        }
      }
      .frame(width: layout.visibleRect.width, height: layout.visibleRect.height, alignment: .top)
      .foregroundStyle(foreground)
      .background(layout.pill ? Theme.surface : Theme.notchSurface, in: IslandContour(pill: layout.pill))
      .overlay { IslandContour(pill: layout.pill).stroke(foreground.opacity(controller.expanded ? 0.16 : 0.04), lineWidth: 1) }
      .clipShape(IslandContour(pill: layout.pill)).contentShape(IslandContour(pill: layout.pill))
      .environment(\.colorScheme, layout.pill ? appScheme : .dark)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: controller.expanded)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .offset(x: layout.visibleRect.minX)
      .onChange(of: IslandWings(left: left.idealWidth, right: right.idealWidth), initial: true) { _, widths in controller.fitWings(widths) }
    }
  }

  enum Page: String, CaseIterable {
    case overview = "总览", quota = "额度", breakdown = "分布"

    var symbol: String {
      switch self {
      case .overview: "chart.xyaxis.line"
      case .quota: "gauge.with.dots.needle.50percent"
      case .breakdown: "chart.bar.xaxis"
      }
    }
  }

  private var expandedContent: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 3) {
        ForEach(Page.allCases, id: \.self) { page in
          Button { selected = page } label: {
            HStack(spacing: 4) {
              Image(systemName: page.symbol)
              Text(LocalizedStringKey(page.rawValue))
            }.font(.caption.weight(.semibold)).frame(width: 56, height: 24)
              .background(selected == page ? foreground.opacity(0.15) : .clear, in: Capsule())
          }.help(LocalizedStringKey(page.rawValue)).accessibilityLabel(LocalizedStringKey(page.rawValue)).accessibilityIdentifier("island.tab." + page.rawValue)
            .accessibilityAddTraits(selected == page ? .isSelected : [])
        }
        Spacer()
        Button { controller.openMain() } label: { Image(systemName: "arrow.up.right.square") }
          .help("打开主窗口").accessibilityLabel("打开主窗口")
      }.buttonStyle(.plain)
      switch selected {
      case .overview: overview
      case .quota: quotaPage
      case .breakdown:
        IslandLedgerDetail(service: store.queryService, revision: store.revision)
      }
      Divider().overlay(foreground.opacity(0.16))
      HStack(spacing: 7) {
        Image(systemName: "waveform.path.ecg").foregroundStyle(highlight)
        Text(store.scans.live.headline).lineLimit(1)
        Spacer(minLength: 4)
        Text(store.scans.live.compactValue).foregroundStyle(highlight)
      }.font(.caption.weight(.medium)).help(store.scans.live.detail)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, 24).padding(.top, 3).padding(.bottom, 14)
  }

  private var overview: some View {
    let snap = store.query.compact
    return VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .bottom, spacing: 18) {
        VStack(alignment: .leading, spacing: 2) {
          Text("今日 Token").font(.caption).foregroundStyle(.secondary)
          Text(snap.today.tokenText).font(.system(size: 32, weight: .semibold, design: .rounded)).monospacedDigit()
          Text(snap.today.totalMoney.formatted).font(.caption.monospacedDigit()).foregroundStyle(highlight)
        }
        Spacer(minLength: 0)
        VStack(alignment: .trailing, spacing: 5) {
          Text("近 24 小时").font(.caption2).foregroundStyle(.secondary)
          if let updated = snap.updated, !snap.trend.isEmpty,
             let hour = Calendar.current.dateInterval(of: .hour, for: updated) {
            Chart(snap.trend) { point in
              BarMark(x: .value(String(localized: "小时"), point.date, unit: .hour), y: .value("Token", point.tokens), width: .ratio(0.7))
                .foregroundStyle(highlight).cornerRadius(2)
            }.chartXScale(domain: hour.end.addingTimeInterval(-86400)...hour.end)
              .chartXAxis(.hidden).chartYAxis(.hidden).frame(width: 136, height: 36)
          } else { Text("暂无记录").font(.caption) }
        }
      }
      HStack(spacing: 9) { period(String(localized: "近 7 天"), snap.week); period(String(localized: "近 30 天"), snap.month); period(String(localized: "累计"), snap.all) }
      let groups = visibleQuotaProviders(at: .now)
      if !groups.isEmpty {
        ScrollView(.horizontal) {
          HStack(spacing: 10) {
            ForEach(groups, id: \.self) { key in
              if let line = quotas.visibleLines(for: key).first {
                Button {
                  quotaAnchor = key
                  selected = .quota
                } label: {
                  HStack(spacing: 4) {
                    Text(QuotaProvider(rawValue: key)?.label ?? (key == "codex" ? "Codex" : "Cursor")).foregroundStyle(.secondary)
                    Text((quotas.displayedIssue(key) == nil ? "" : String(localized: "旧 ")) + line.value).monospacedDigit()
                  }.font(.caption2.weight(.medium))
                }.buttonStyle(.plain).help(QuotaLabel.display(line.label))
              }
            }
          }
        }.scrollIndicators(.hidden)
      }
    }
  }

  private func visibleQuotaProviders(at now: Date) -> [String] {
    (quotas.pinned.isEmpty ? QuotaCenter.providerKeys : [quotas.pinned]).filter {
      !quotas.visibleLines(for: $0, now: now).isEmpty
    }
  }

  private var quotaPage: some View {
    TimelineView(.periodic(from: .now, by: 60)) { timeline in
      let now = max(timeline.date, .now)
      let keys = visibleQuotaProviders(at: now)
      if keys.isEmpty { Text("暂无可显示的额度窗口").font(.caption).foregroundStyle(.secondary) }
      else {
        ScrollViewReader { proxy in
          ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 10) {
              ForEach(keys, id: \.self) { key in
                VStack(alignment: .leading, spacing: 8) {
                  HStack(spacing: 6) {
                    ProviderTile(key: key)
                    VStack(alignment: .leading, spacing: 2) {
                      Text(QuotaProvider(rawValue: key)?.label ?? (key == "codex" ? "Codex" : "Cursor")).font(.headline)
                      Text(quotas.displayedIssue(key) == nil ? NumberDisplay.shared.quotaLabel : String(localized: "保留的旧值"))
                        .font(.caption2).foregroundStyle(.secondary)
                    }
                  }
                  ForEach(quotas.visibleLines(for: key, now: now)) { line in
                    VStack(alignment: .leading, spacing: 2) {
                      Text(QuotaLabel.display(line.label)).font(.caption2).foregroundStyle(.secondary)
                      Text(line.value).font(.system(size: 18, weight: .semibold, design: .rounded)).monospacedDigit()
                      if let end = line.reset {
                        Text(QuotaClock.resetDescription(end, now: now)).font(.system(size: 9)).foregroundStyle(.secondary)
                      }
                    }.help(String(localized: "最近观测 \(QuotaClock.time(line.observedAt))"))
                  }
                }.padding(10)
                  .frame(width: 180, alignment: .topLeading)
                  .frame(maxHeight: .infinity, alignment: .topLeading)
                  .background(foreground.opacity(0.065), in: RoundedRectangle(cornerRadius: 10))
                  .id(key)
              }
            }.fixedSize(horizontal: false, vertical: true)
          }.scrollBounceBehavior(.basedOnSize)
            .onAppear {
              if let quotaAnchor { proxy.scrollTo(quotaAnchor, anchor: .leading) }
              quotaAnchor = nil
            }
        }
      }
    }
  }

  private func period(_ title: String, _ totals: LedgerTotals) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(title).font(.caption2).foregroundStyle(foreground.opacity(0.74))
      Text(totals.tokenText).font(.system(size: 19, weight: .bold, design: .rounded))
      Text(totals.totalMoney.formatted).font(.caption.monospacedDigit()).foregroundStyle(highlight)
        .fixedSize(horizontal: false, vertical: true)
    }
    .frame(maxWidth: .infinity, alignment: .leading).padding(9)
    .background(foreground.opacity(0.085), in: RoundedRectangle(cornerRadius: 8))
  }

  private struct Reading {
    let symbol: String
    let value: String
    let compact: String
    var detail: String? = nil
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
      symbol = "dollarsign.circle"; value = totals.totalMoney.formatted
      func money(_ n: Double, _ symbol: String) -> String {
        n >= 1000 ? symbol + n.formatted(.number.locale(AppLanguage.locale).notation(.compactName)
          .precision(.significantDigits(1...3))) : ShortFormat.money(n, currency: symbol == "$" ? "USD" : "CNY")
      }
      let amounts = [totals.totalMoney.usd.map { money($0, "$") }, totals.totalMoney.cny.map { money($0, "¥") }].compactMap { $0 }
      compact = amounts.isEmpty ? value : amounts.joined(separator: " / ")
    case .speed:
      symbol = "gauge.with.dots.needle.50percent"
      if let rate = store.scans.live.measuredRate {
        value = ShortFormat.speed(rate)
        return Reading(symbol: symbol, value: value, compact: value, detail: store.scans.live.detail)
      }
      if let (date, rate, source) = store.query.compact.latestTimed {
        value = String(localized: "上次 ") + ShortFormat.speed(rate)
        return Reading(symbol: symbol, value: value, compact: value, detail: source.label + " · " + date.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale)))
      }
      value = String(localized: "暂无测速"); compact = value
    case .quota:
      symbol = "chart.bar.xaxis"
      if let item = quotas.favorites.first {
        let prefix = item.retained ? String(localized: "旧 ") : ""
        value = prefix + item.value
        compact = prefix + (item.usedPercent.map { NumberDisplay.shared.quotaPercent($0).formatted(.number.locale(AppLanguage.locale)) + "%" } ?? item.value)
      } else { value = "—"; compact = value }
    }
    return Reading(symbol: symbol, value: value, compact: compact)
  }

  private func metric(_ reading: Reading, width: CGFloat, label: String) -> some View {
    HStack(spacing: 4) {
      Image(systemName: reading.symbol).foregroundStyle(highlight).frame(width: 14)
      ViewThatFits(in: .horizontal) {
        Text(reading.value).fixedSize()
        Text(reading.compact).lineLimit(1).minimumScaleFactor(0.7)
      }
    }
    .font(.system(size: 11, weight: .semibold)).monospacedDigit()
    .padding(.horizontal, IslandLayout.shoulder)
    .frame(width: width)
    .accessibilityElement(children: .ignore).accessibilityLabel(label).accessibilityValue(reading.value)
    .help([label, reading.value, reading.detail].compactMap { $0 }.joined(separator: " · "))
  }
}
