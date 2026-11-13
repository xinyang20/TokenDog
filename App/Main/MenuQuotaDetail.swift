import SwiftUI
import TokenDogCore

struct MenuQuotaDetail {
    let observation: String
    let quantities: String?

    init(line: QuotaDisplayLine, now: Date) {
        observation = Self.timestamp(line.observedAt)
        guard case .window(let sample) = line.reading,
              sample.origin == .provider, line.reset.map({ now < $0 }) ?? true,
              let used = sample.used, let cap = sample.cap,
              used.isFinite, cap.isFinite, used >= 0, cap >= 0,
              let unit = sample.unit, !unit.isEmpty, unit != "%", unit != "％" else {
            quantities = nil
            return
        }
        quantities = "\(used.formatted(.number.locale(AppLanguage.locale))) / \(cap.formatted(.number.locale(AppLanguage.locale))) \(unit)"
    }

    static func timestamp(_ date: Date) -> String {
        date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits)
            .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)
            .locale(AppLanguage.locale))
    }
}

extension QuotaDisplayLine {
    func menuResetText(at now: Date, calendar: Calendar = .current) -> String? {
        guard let reset else {
            switch reading {
            case .window, .codex: return String(localized: "重置时间未知")
            case .metric(let metric) where metric.unit == "%": return String(localized: "重置时间未知")
            default: return nil
            }
        }
        return QuotaClock.resetDescription(reset, now: now, calendar: calendar)
    }
}

extension QuotaCenter {
    func menuPanelLines(at now: Date) -> [QuotaDisplayLine] {
        guard let trackedMenuQuotas else { return Array(favoriteLines(at: now, forMenu: true).prefix(3)) }
        guard !trackedMenuQuotas.isEmpty else { return [] }
        let options = menuQuotaOptions(at: now)
        return trackedMenuQuotas.compactMap { id in
            guard let option = options.first(where: { $0.id == id }), var line = option.detailLine else { return nil }
            line.label = option.title + (line.retained ? String(localized: " · 保留旧值") : "")
            line.menuRowKey = [id.provider, id.scope, id.kind.rawValue] + id.key
            return line
        }
    }
}

struct MenuFavoriteQuotas: View {
    @ObservedObject var center: QuotaCenter

    var body: some View {
        let resets = center.menuPanelLines(at: .now).compactMap(\.reset)
        TimelineView(MenuQuotaTimeline(countdownDates: resets)) { clock in
            let now = max(clock.date, .now)
            let rows = center.menuPanelLines(at: now)
            VStack(alignment: .leading, spacing: 7) {
                Text("关注的额度").font(Theme.label.weight(.semibold)).foregroundStyle(Theme.ink)
                if rows.isEmpty {
                    Text("尚无关注的额度").font(Theme.small).foregroundStyle(Theme.muted)
                } else {
                    ForEach(rows, id: \.menuRowKey) { row in MenuFavoriteQuotaRow(line: row, now: now, center: center) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct MenuFavoriteQuotaRow: View {
    let line: QuotaDisplayLine
    let now: Date
    let center: QuotaCenter
    @State private var showingDetail = false
    @State private var hovering = false
    @FocusState private var detailFocused: Bool

    private var color: Color {
        guard let percent = line.usedPercent else { return Theme.muted }
        return percent < 70 ? Theme.good : percent < 90 ? Theme.warning : Theme.danger
    }

    private var compactValue: String {
        line.usedPercent.map(QuotaCenter.percentText) ?? line.value
    }

    var body: some View {
        let forecast = center.forecast(line, now: now, retained: line.retained)
        let resetText = line.menuResetText(at: now)
        Button { showingDetail.toggle() } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(line.label).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Text(compactValue).fixedSize().monospacedDigit().fontWeight(.semibold)
                    Image(systemName: "info.circle").font(Theme.small).foregroundStyle(Theme.muted)
                        .accessibilityHidden(true)
                }
                if let percent = line.usedPercent {
                    ForecastBar(percent: percent, color: color, forecast: forecast)
                }
                if let resetText {
                    Text(resetText).font(Theme.small).monospacedDigit().foregroundStyle(Theme.muted)
                }
                Text(forecast.summary(now: now)).font(Theme.small).foregroundStyle(forecast.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(Theme.label).foregroundStyle(Theme.ink)
            .padding(.horizontal, 5).padding(.vertical, 3)
            .background(hovering || showingDetail ? Theme.layer : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityIdentifier("menu.quota." + line.id)
        .accessibilityLabel([line.label, compactValue, resetText, forecast.summary(now: now)].compactMap { $0 }.joined(separator: "，"))
        .accessibilityHint("查看额度观测详情")
        .popover(isPresented: $showingDetail, attachmentAnchor: .rect(.bounds), arrowEdge: .trailing) {
            let detail = MenuQuotaDetail(line: line, now: now)
            VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                if let quantity = detail.quantities { detailRow(String(localized: "已用／上限"), quantity) }
                detailRow(String(localized: "上次成功读取"), detail.observation)
                if let source = line.menuReadingSource { detailRow(String(localized: "读数来源"), source) }
            }
            ForecastDetails(line: line, center: center, now: now, retained: line.retained)
            }
            .font(Theme.small).foregroundStyle(Theme.ink)
            .padding(12).background(Theme.surface, in: RoundedRectangle(cornerRadius: 9))
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("menu.quota.detail")
            .focusable()
            .focusEffectDisabled()
            .focused($detailFocused)
            .onAppear { detailFocused = true }
            .onExitCommand { showingDetail = false }
        }
    }

    private func detailRow(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).monospacedDigit()
        }.accessibilityElement(children: .combine)
    }
}
