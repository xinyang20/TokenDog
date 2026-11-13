import SwiftUI
import TokenDogCore

/// Query the selected detail only while the panel is expanded. The dashboard's filters belong to its window.
struct IslandLedgerDetail: View {
  let service: TokenDogService?
  let revision: Int
  private struct Request: Equatable {
    let service: ObjectIdentifier?
    let revision: Int
    let day: DateInterval?
  }
  @State private var tools: [LedgerGroup] = []
  @State private var models: [LedgerGroup] = []
  @State private var completed: Request?
  @State private var failed = false

  var body: some View {
    let request = Request(service: service.map(ObjectIdentifier.init), revision: revision,
                          day: Calendar.current.dateInterval(of: .day, for: .now))
    VStack(alignment: .leading, spacing: 8) {
      if service == nil { Text("等待本地账本") }
      else if completed != request { ProgressView().controlSize(.small) }
      else if failed { Text("暂时无法读取本地账本") }
      else {
        HStack(alignment: .top, spacing: 18) {
          ranking(String(localized: "今日工具"), rows: tools, source: true)
          Divider()
          ranking(String(localized: "今日模型"), rows: models, source: false)
        }
      }
    }.font(.caption)
    .task(id: request) {
      guard let service else { return }
      do {
        let filter = LedgerFilter(interval: request.day)
        let sources = try await service.groups(.source, filter: filter)
        let modelGroups = try await service.groups(.model, filter: filter)
        try Task.checkCancellation()
        tools = Array(sources.prefix(4))
        models = Array(modelGroups.prefix(4))
        failed = false
      } catch {
        if Task.isCancelled { return }
        failed = true
      }
      completed = request
    }
  }

  private func ranking(_ title: String, rows: [LedgerGroup], source: Bool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title).foregroundStyle(.secondary)
      if rows.isEmpty { Text("暂无记录") }
      ForEach(rows, id: \.key) { row in
        let kind = SourceKind(rawValue: row.key)
        let name = source ? kind?.label ?? row.displayName : ShortFormat.model(row.key)
        HStack(spacing: 5) {
          Circle().fill(source ? Theme.toolColor(kind) : Theme.modelColor(row.key)).frame(width: 6, height: 6)
          Text(name).lineLimit(1).help(name)
          Spacer(minLength: 2)
          Text(row.totals.tokenText).monospacedDigit().fixedSize()
        }
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}
