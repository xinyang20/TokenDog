import SwiftUI
import TokenDogCore

struct IslandOverview: View {
  @ObservedObject var store: DesktopStore
  @ObservedObject var quotas: QuotaCenter
  @ObservedObject var moneyDisplay = MoneyDisplay.shared
  @Binding var today: MenuUsageSummary?
  let open: (IslandDestination) -> Void

  private struct Request: Equatable {
    let service: ObjectIdentifier?
    let revision: Int
    let window: MenuUsageWindow?
  }

  var body: some View {
    let window = MenuUsageWindow(.today, now: .now, calendar: TrendRange.calendar)
    VStack(alignment: .leading, spacing: 11) {
      hero
      HStack(alignment: .top, spacing: 16) {
        tools.frame(maxWidth: .infinity, alignment: .leading)
        if !quotas.menuPanelLines(at: .now).isEmpty {
          IslandTrackedQuotas(center: quotas) { open(.quota) }
        }
      }
    }
    .task(id: Request(service: store.queryService.map(ObjectIdentifier.init), revision: store.revision, window: window)) {
      guard let service = store.queryService, let window else { return }
      if let loaded = try? await MenuUsageSummary.load(window, from: service), !Task.isCancelled { today = loaded }
    }
  }

  private var hero: some View {
    let compact = store.query.compact
    let tokens = today.map { ShortFormat.tokens($0.tokens) } ?? compact.today.tokenText
    let money = today.map { MoneyDisplay.shared.value($0.money, total: true).formatted } ?? compact.today.totalMoney.formatted
    return Button { open(.dashboard) } label: {
      VStack(alignment: .leading, spacing: 8) {
        HStack(alignment: .center, spacing: 14) {
          VStack(alignment: .leading, spacing: 1) {
            Label("今日 Token", systemImage: "waveform.path.ecg")
              .font(Theme.small.weight(.semibold)).foregroundStyle(Theme.heroAccent)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
              Text(tokens).font(.system(size: 26, weight: .bold, design: Theme.numberDesign))
              Text(money).font(.system(size: 13, weight: .semibold, design: Theme.numberDesign)).opacity(0.86)
            }
            .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
          }
          Spacer(minLength: 8)
          if let today, !today.observedSegments.isEmpty {
            MenuTrendChart(summary: today, period: .today, height: 26).frame(width: 150)
          }
        }
        Rectangle().fill(Theme.onHero.opacity(0.17)).frame(height: 1)
        HStack(spacing: 12) {
          fact(String(localized: "近 7 天"), compact.week)
          fact(String(localized: "近 30 天"), compact.month)
          fact(String(localized: "累计"), compact.all)
        }
      }
      .foregroundStyle(Theme.onHero)
      .padding(.horizontal, 14).padding(.vertical, 11)
      .background(LinearGradient(colors: [Theme.heroStart, Theme.heroEnd], startPoint: .topLeading, endPoint: .bottomTrailing),
                  in: RoundedRectangle(cornerRadius: min(Theme.radius, 12)))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain).help("主页面").accessibilityIdentifier("island.hero")
  }

  private func fact(_ title: String, _ totals: LedgerTotals) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title).font(Theme.small).opacity(0.83)
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Text(totals.tokenText).font(.system(size: 15, weight: .semibold, design: Theme.numberDesign))
        Text(totals.totalMoney.formatted).font(Theme.small).foregroundStyle(Theme.heroAccent)
      }
      .monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .combine)
  }

  private var tools: some View {
    VStack(alignment: .leading, spacing: 7) {
      Text("工具用量前三").font(Theme.label.weight(.semibold))
      if let rows = today?.tools, !rows.isEmpty {
        ForEach(rows) { tool in
          let name = tool.source?.label ?? tool.id
          Button { open(tool.source.map { .tool($0, .today) } ?? .dashboard) } label: {
            UsageShareRow(mark: .tool(tool.source, String(tool.id.prefix(2))), name: name,
                          tokens: tool.tokens, share: tool.share, shareDigits: 0...0, shareWidth: 30)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain).help(name)
        }
      } else {
        Text(today == nil ? String(localized: "正在读取用量…") : String(localized: "暂无用量记录"))
          .font(Theme.small).foregroundStyle(Theme.muted)
      }
    }
  }
}

struct IslandTrackedQuotas: View {
  @ObservedObject var center: QuotaCenter
  let open: () -> Void

  var body: some View {
    let resets = center.menuPanelLines(at: .now).compactMap(\.reset)
    TimelineView(MenuQuotaTimeline(countdownDates: resets)) { clock in
      let now = max(clock.date, .now)
      VStack(alignment: .leading, spacing: 7) {
        Text("关注的额度").font(Theme.label.weight(.semibold))
        ForEach(center.menuPanelLines(at: now), id: \.menuRowKey) { row in
          IslandQuotaRow(line: row, title: row.label, now: now, center: center, retained: row.retained, open: open)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

struct IslandQuotaRow: View {
  let line: QuotaDisplayLine
  let title: String
  let now: Date
  @ObservedObject var center: QuotaCenter
  let retained: Bool
  let open: () -> Void

  var body: some View {
    let forecast = center.forecast(line, now: now, retained: retained)
    let value = line.usedPercent.map(QuotaCenter.percentText) ?? line.value
    let note = forecast.exhaustsEarly ? forecast.summary(now: now) : line.menuResetText(at: now) ?? forecast.summary(now: now)
    let brief = forecast.exhaustsEarly ? forecast.brief(now: now) : line.reset.map { QuotaClock.resetCountdown($0, now: now) } ?? note
    Button(action: open) {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 6) {
          Text(title).lineLimit(1).truncationMode(.tail)
          Spacer(minLength: 4)
          Text(value).monospacedDigit().fontWeight(.semibold).lineLimit(1).layoutPriority(1)
        }
        if let percent = line.usedPercent ?? line.forecastSample?.forecastPercent {
          ForecastBar(percent: percent, color: line.levelColor, forecast: forecast)
        }
        ViewThatFits(in: .horizontal) {
          Text(note).lineLimit(1).fixedSize()
          Text(brief).lineLimit(1)
        }
        .font(Theme.small).monospacedDigit()
        .foregroundStyle(forecast.exhaustsEarly ? Theme.warning : Theme.muted)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .loadsForecastHistory(line, center: center)
    .help([title, value, line.menuResetText(at: now), forecast.summary(now: now)].compactMap { $0 }.joined(separator: " · "))
    .accessibilityIdentifier("island.quota." + line.id)
  }
}
