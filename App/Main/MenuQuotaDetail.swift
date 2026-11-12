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
        quantities = "\(used.formatted()) / \(cap.formatted()) \(unit)"
    }

    static func timestamp(_ date: Date) -> String {
        date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits)
            .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)
            .locale(Locale(identifier: "zh_CN")))
    }
}

extension QuotaDisplayLine {
    func menuResetText(at now: Date, calendar: Calendar = .current) -> String? {
        guard let reset else {
            switch reading {
            case .window, .codex: return "重置时间未知"
            case .metric(let metric) where metric.unit == "%": return "重置时间未知"
            default: return nil
            }
        }
        let day: String
        if calendar.isDate(reset, inSameDayAs: now) {
            day = "今天"
        } else if let tomorrow = calendar.dateInterval(of: .day, for: now)?.end,
                  calendar.isDate(reset, inSameDayAs: tomorrow) {
            day = "明天"
        } else {
            let year = calendar.component(.year, from: reset)
            let month = calendar.component(.month, from: reset)
            let date = calendar.component(.day, from: reset)
            day = (year == calendar.component(.year, from: now) ? "" : "\(year)年") + "\(month)月\(date)日"
        }
        let seconds = calendar.component(.second, from: reset)
        let time = String(format: "%02d:%02d", calendar.component(.hour, from: reset),
                          calendar.component(.minute, from: reset)) + (seconds == 0 ? "" : String(format: ":%02d", seconds))
        let localTime = "\(day) \(time)"
        guard reset > now else { return "重置时间 \(localTime)" }
        let hours = Int(reset.timeIntervalSince(now) / 3600)
        let remaining = (3..<24).contains(hours) ? "\(hours)小时" : QuotaClock.remaining(until: reset, now: now)
        return "\(remaining)后重置 · \(localTime)"
    }
}

extension QuotaCenter {
    func menuPanelLines(at now: Date) -> [QuotaDisplayLine] {
        guard let trackedMenuQuotas else { return Array(favoriteLines(at: now, forMenu: true).prefix(3)) }
        guard !trackedMenuQuotas.isEmpty else { return [] }
        let options = menuQuotaOptions(at: now)
        return trackedMenuQuotas.compactMap { id in
            guard let option = options.first(where: { $0.id == id }), var line = option.detailLine else { return nil }
            line.label = option.title + (line.retained ? " · 保留旧值" : "")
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
                    ForEach(rows, id: \.menuRowKey) { row in MenuFavoriteQuotaRow(line: row, now: now) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct MenuFavoriteQuotaRow: View {
    let line: QuotaDisplayLine
    let now: Date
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
        let resetText = line.menuResetText(at: now)
        Button { showingDetail.toggle() } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(line.label).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text(compactValue).lineLimit(1).monospacedDigit().fontWeight(.semibold)
                    Image(systemName: "info.circle").font(Theme.small).foregroundStyle(Theme.muted)
                        .accessibilityHidden(true)
                }
                if let percent = line.usedPercent {
                    SignalBar(ratio: NumberDisplay.shared.quotaPercent(percent) / 100, color: color)
                }
                if let resetText {
                    Text(resetText).font(Theme.small).monospacedDigit().foregroundStyle(Theme.muted)
                }
            }
            .font(Theme.label).foregroundStyle(Theme.ink)
            .padding(.horizontal, 5).padding(.vertical, 3)
            .background(hovering || showingDetail ? Theme.layer : .clear, in: RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityIdentifier("menu.quota." + line.id)
        .accessibilityLabel([line.label, compactValue, resetText].compactMap { $0 }.joined(separator: "，"))
        .accessibilityHint("查看额度观测详情")
        .popover(isPresented: $showingDetail, attachmentAnchor: .rect(.bounds), arrowEdge: .trailing) {
            let detail = MenuQuotaDetail(line: line, now: now)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                if let quantity = detail.quantities { detailRow("已用／上限", quantity) }
                detailRow("上次成功读取", detail.observation)
                if let source = line.menuReadingSource { detailRow("读数来源", source) }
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
