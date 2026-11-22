import SwiftUI
import TokenDogCore
import UniformTypeIdentifiers

struct CursorReviewPage {
  let rows: [UsageEvent]
  let total: Int
  let page: Int
  let size: Int

  var last: Int { max(0, total - 1) / size }

  static func read(_ service: TokenDogService, page: Int, limit: Int) async throws -> Self {
    let size = min(100, max(1, limit))
    let total = try await service.cursorReviewCount()
    let current = min(max(0, page), max(0, total - 1) / size)
    let rows = try await service.cursorPending(limit: size, offset: current * size)
    return Self(rows: rows, total: total, page: current, size: size)
  }
}

struct CursorReview: View {
  @ObservedObject var store: DesktopStore
  @Environment(\.dismiss) private var dismiss
  @State private var result: CursorReviewPage?
  @State private var page = 0
  @State private var refreshCount = 0
  @State private var loadError = false
  @State private var loading = true
  @State private var csv: URL?
  @State private var start = Calendar.current.startOfDay(for: .now)
  @State private var end = Date()
  @State private var busy = false
  @State private var message: String?

  var body: some View {
    SheetScaffold(title: String(localized: "Cursor 待核对明细"),
                  subtitle: String(localized: "这些记录与其他来源重叠，尚未计入总量。可指定同一账户的官方 CSV 和完整覆盖区间，在这段时间内以导出为准。")) {
      Group {
        if loading {
          ProgressView("正在读取待核对记录…")
        } else if loadError {
          ContentUnavailableView {
            Label("待核对记录暂时不可读", systemImage: "externaldrive.badge.exclamationmark")
          } description: {
            Text("请等待当前扫描结束，然后重新读取本地账本。")
          } actions: {
            Button(String(localized: "重新读取")) { refreshCount += 1 }
          }
        } else if let result, !result.rows.isEmpty {
          Table(result.rows) {
            TableColumn("日期") { row in Text(row.timestamp?.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale)) ?? String(localized: "未知")) }
            TableColumn("Token") { row in Text(row.total?.formatted(.number.locale(AppLanguage.locale)) ?? "—").monospacedDigit() }
            TableColumn("模型") { row in Text(ShortFormat.model(row.model)) }
            TableColumn("项目") { row in Text(ShortFormat.project(row.project ?? "")).lineLimit(1) }
            TableColumn("会话关联") { row in Text(row.sessionID.hasPrefix(String(localized: "未关联会话/")) ? String(localized: "未关联") : String(localized: "已关联")) }
          }.ledgerTableStyle(minimumRowHeight: 30)
        } else {
          ContentUnavailableView(
            String(localized: "没有待核对的记录"), systemImage: "checkmark.circle", description: Text("当前导入范围没有重叠记录。"))
        }
      }.frame(maxWidth: .infinity, minHeight: 185, maxHeight: .infinity)
      HStack {
        Text(result.map { String(localized: "共 \($0.total) 条 · 每页 \($0.size) 条") } ?? String(localized: "正在查询记录数")).font(Theme.small).foregroundStyle(Theme.muted)
        Spacer()
        Button("上一页") { page = max(0, (result?.page ?? 0) - 1) }.disabled(
          loading || (result?.page ?? 0) == 0)
        Text(result.map { "\($0.page + 1) / \($0.last + 1)" } ?? "—").font(Theme.mono)
        Button(String(localized: "下一页")) { page = (result?.page ?? 0) + 1 }.disabled(
          loading || (result?.page ?? 0) >= (result?.last ?? 0))
      }
      HStack {
        Button("选择官方 CSV…") { chooseCSV() }
        Text(csv?.lastPathComponent ?? String(localized: "尚未选择")).font(Theme.label).foregroundStyle(Theme.muted)
          .lineLimit(1).truncationMode(.middle)
        Spacer()
        CalendarField(String(localized: "开始"), selection: $start)
        CalendarField(String(localized: "结束（不含）"), selection: $end)
      }
      if let message { Text(message).font(Theme.label).foregroundStyle(Theme.muted) }
    } actions: {
      Spacer()
      Button("完成") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
      Button("导入并采用此覆盖区间") { Task { await apply() } }
        .buttonStyle(DashboardButton(prominent: true))
        .disabled(csv == nil || end <= start || busy || store.isScanning)
    }
    .frame(minWidth: 720, minHeight: 450)
    .onAppear {
      if let rule = store.cursorPreference {
        csv = rule.file
        start = rule.interval.start
        end = rule.interval.end
      }
    }
    .task(id: [page, store.revision, refreshCount]) {
      loading = true
      loadError = false
      do {
        let current = try await store.pendingCursorRows(page: page, limit: 50)
        guard !Task.isCancelled else { return }
        result = current
      } catch {
        guard !Task.isCancelled else { return }
        result = nil
        loadError = true
      }
      loading = false
    }
  }

  private func chooseCSV() {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.commaSeparatedText]
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.begin { response in if response == .OK { csv = panel.url } }
  }

  private func apply() async {
    guard let csv, end > start else { return }
    busy = true
    defer { busy = false }
    do {
      try await store.saveCursorPreference(
        CursorPreference(file: csv, interval: DateInterval(start: start, end: end)))
      page = 0
      refreshCount += 1
      message = String(localized: "已按所选 CSV 和覆盖时间重新核对。")
    } catch {
      message = String(localized: "未能采用此导出。请确认选择的是 Cursor 官方用量 CSV、文件仍可读取，且结束时间晚于开始时间，再重试。")
    }
  }
}
