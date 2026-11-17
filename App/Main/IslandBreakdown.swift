import SwiftUI
import TokenDogCore

/// Query the selected detail only while the panel is expanded. The dashboard's filters belong to its window.
struct IslandBreakdown: View {
  struct Entry: Identifiable {
    let id: String
    let name: String
    let tokens: Int
    let share: Double?
    let mark: UsageShareRow.Mark
    var destination: IslandDestination?
  }
  struct Ranking {
    var tools: [Entry]
    var models: [Entry]
  }

  let service: TokenDogService?
  let revision: Int
  @Binding var rankings: [MenuPeriod: Ranking]
  let open: (IslandDestination) -> Void
  @AppStorage("island.breakdownPeriod", store: DemoMode.defaults) private var period = MenuPeriod.today
  @State private var failed = false

  private struct Request: Equatable {
    let service: ObjectIdentifier?
    let revision: Int
    let period: MenuPeriod
    let interval: DateInterval?
  }

  var body: some View {
    let request = Request(service: service.map(ObjectIdentifier.init), revision: revision, period: period,
                          interval: period.interval(at: .now, calendar: .current))
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 16) {
        Text("工具").font(Theme.label.weight(.semibold)).frame(maxWidth: .infinity, alignment: .leading)
        HStack {
          Text("模型").font(Theme.label.weight(.semibold))
          Spacer(minLength: 4)
          SegmentStrip(options: MenuPeriod.allCases, value: $period) { $0.title }
            .accessibilityIdentifier("island.period")
        }
        .frame(maxWidth: .infinity)
      }
      if service == nil { Text("等待本地账本").font(Theme.small).foregroundStyle(Theme.muted) }
      else if let ranking = rankings[period] {
        HStack(alignment: .top, spacing: 16) {
          column(ranking.tools)
          column(ranking.models)
        }
      }
      else if failed { Text("暂时无法读取本地账本").font(Theme.small).foregroundStyle(Theme.muted) }
      else { ProgressView().controlSize(.small) }
    }
    .task(id: request) {
      guard let service else { return }
      do {
        let filter = LedgerFilter(interval: request.interval)
        let sources = try await service.groups(.source, filter: filter)
        let models = try await service.groups(.model, filter: filter)
        try Task.checkCancellation()
        rankings[request.period] = Ranking(tools: Self.entries(sources, period: request.period, tool: true),
                                           models: Self.entries(models, period: request.period, tool: false))
        failed = false
      } catch {
        if Task.isCancelled { return }
        failed = true
      }
    }
  }

  private func column(_ entries: [Entry]) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      if entries.isEmpty { Text("暂无记录").font(Theme.small).foregroundStyle(Theme.muted) }
      ForEach(entries) { entry in
        Button { if let destination = entry.destination { open(destination) } } label: {
          UsageShareRow(mark: entry.mark, name: entry.name, tokens: entry.tokens, share: entry.share,
                        shareDigits: 0...0, shareWidth: 30)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).allowsHitTesting(entry.destination != nil).help(entry.name)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @MainActor private static func entries(_ groups: [LedgerGroup], period: MenuPeriod, tool: Bool) -> [Entry] {
    let known = groups.filter { $0.totals.known > 0 }
    let total = known.reduce(0) { $0 + $1.totals.tokens }
    func share(_ tokens: Int) -> Double? { total > 0 ? Double(tokens) / Double(total) : nil }
    var rows = known.prefix(4).map { group -> Entry in
      let tokens = group.totals.tokens
      if tool {
        let kind = SourceKind(rawValue: group.key)
        return Entry(id: group.key, name: kind?.label ?? group.displayName, tokens: tokens, share: share(tokens),
                     mark: .tool(kind, String(group.key.prefix(2))), destination: kind.map { .tool($0, period) })
      }
      return Entry(id: group.key, name: ShortFormat.model(group.key), tokens: tokens, share: share(tokens),
                   mark: .dot(Theme.modelColor(group.key)), destination: group.key.isEmpty ? nil : .model(group.key, period))
    }
    let rest = known.dropFirst(4).reduce(0) { $0 + $1.totals.tokens }
    if rest > 0 {
      rows.append(Entry(id: "\u{1}other", name: String(localized: "其他"), tokens: rest, share: share(rest), mark: .dot(Theme.muted)))
    }
    return rows
  }
}
