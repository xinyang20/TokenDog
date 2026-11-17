import SwiftUI
import TokenDogCore

struct IslandQuotaPage: View {
  @ObservedObject var quotas: QuotaCenter
  let open: (IslandDestination) -> Void
  let swipes: (((Int) -> Void)?) -> Void
  @State private var page = 0
  private static let rowLimit = 4

  private func pages(at now: Date) -> [[String]] {
    let keys = quotas.cardOrder.filter { !quotas.visibleLines(for: $0, now: now).isEmpty }
    return stride(from: 0, to: keys.count, by: 2).map { Array(keys[$0..<min($0 + 2, keys.count)]) }
  }

  private func turn(_ step: Int) {
    let next = min(max(0, page + step), max(0, pages(at: .now).count - 1))
    if next != page { withAnimation(Theme.animation) { page = next } }
  }

  var body: some View {
    TimelineView(.periodic(from: .now, by: 60)) { timeline in
      let now = max(timeline.date, .now)
      let pages = pages(at: now)
      let current = min(page, max(0, pages.count - 1))
      if pages.isEmpty {
        Text("暂无可显示的额度窗口").font(Theme.small).foregroundStyle(Theme.muted)
      } else {
        VStack(spacing: 8) {
          HStack(alignment: .top, spacing: 10) {
            ForEach(pages[current], id: \.self) { key in card(key, now: now) }
            if pages[current].count == 1 && pages.count > 1 { Color.clear.frame(maxWidth: .infinity).frame(height: 0) }
          }
          .fixedSize(horizontal: false, vertical: true)
          .id(current).transition(.opacity)
          if pages.count > 1 { pager(pages.count, current: current) }
        }
      }
    }
    .onAppear { swipes(turn) }
    .onDisappear { swipes(nil) }
  }

  private func card(_ key: String, now: Date) -> some View {
    let lines = quotas.visibleLines(for: key, now: now)
    let retained = quotas.displayedIssue(key) != nil
    let corner = min(Theme.radius, 10)
    return VStack(alignment: .leading, spacing: 8) {
      Button { open(.quota) } label: {
        HStack(spacing: 7) {
          ProviderTile(key: key, size: 22)
          Text(QuotaCenter.title(for: key)).font(Theme.label.weight(.semibold)).lineLimit(1)
          Spacer(minLength: 4)
          if retained { Text("保留的旧值").font(Theme.small).foregroundStyle(Theme.warning).lineLimit(1) }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      ForEach(lines.prefix(Self.rowLimit)) { line in
        IslandQuotaRow(line: line, title: QuotaLabel.display(line.label), now: now, center: quotas, retained: retained) { open(.quota) }
      }
      if lines.count > Self.rowLimit {
        Text("另有 \(lines.count - Self.rowLimit) 项").font(Theme.small).foregroundStyle(Theme.muted)
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Theme.surface, in: RoundedRectangle(cornerRadius: corner))
    .overlay { RoundedRectangle(cornerRadius: corner).strokeBorder(Theme.border, lineWidth: 1) }
    .accessibilityIdentifier("island.quota.card." + key)
  }

  private func pager(_ count: Int, current: Int) -> some View {
    HStack(spacing: 7) {
      arrow("chevron.left", label: String(localized: "上一页"), step: -1, enabled: current > 0)
      ForEach(0..<count, id: \.self) { item in
        Circle().fill(item == current ? Theme.accent : Theme.border).frame(width: 5, height: 5)
      }
      arrow("chevron.right", label: String(localized: "下一页"), step: 1, enabled: current < count - 1)
    }
  }

  private func arrow(_ symbol: String, label: String, step: Int, enabled: Bool) -> some View {
    Button { turn(step) } label: {
      Image(systemName: symbol).font(.system(size: 10, weight: .semibold)).frame(width: 22, height: 16).contentShape(Rectangle())
    }
    .buttonStyle(.plain).foregroundStyle(enabled ? Theme.ink : Theme.muted.opacity(0.5)).disabled(!enabled)
    .help(label).accessibilityLabel(label)
  }
}
