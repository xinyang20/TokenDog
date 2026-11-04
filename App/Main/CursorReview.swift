import SwiftUI
import UniformTypeIdentifiers
import TokenDogCore

struct CursorReview: View {
    @ObservedObject var store: DesktopStore
    @Environment(\.dismiss) private var dismiss
    @State private var observations: [UsageEvent] = []
    @State private var csv: URL?
    @State private var start = Calendar.current.startOfDay(for: .now)
    @State private var end = Date()
    @State private var busy = false
    @State private var message: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cursor 待核对明细").font(.title2.bold())
            Text("这些观测与其他来源重叠，尚未计入总量。可指定同一账户的官方 CSV 及其完整覆盖区间，在这段时间内以该导出为准。")
                .foregroundStyle(.secondary)
            Table(observations) {
                TableColumn("日期") { row in Text(row.timestamp?.formatted() ?? "未知") }
                TableColumn("Token") { row in Text(row.total?.formatted() ?? "—").monospacedDigit() }
                TableColumn("模型") { row in Text(row.model ?? "未知") }
                TableColumn("会话") { row in
                    Text(row.sessionID.hasPrefix("未关联会话/") ? "未关联" : row.sessionID)
                        .lineLimit(1).textSelection(.enabled)
                }
            }.frame(minHeight: 180)
            HStack {
                Button("选择官方 CSV…") { chooseCSV() }
                Text(csv?.lastPathComponent ?? "尚未选择").foregroundStyle(.secondary)
            }
            HStack {
                DatePicker("开始", selection: $start)
                DatePicker("结束（不含）", selection: $end)
            }
            if let message { Text(message).foregroundStyle(.secondary) }
            HStack {
                Text("待核对 \(observations.count) 条").font(.caption)
                Spacer()
                Button("完成") { dismiss() }.disabled(busy)
                Button("导入并采用此覆盖区间") { Task { await apply() } }
                    .disabled(csv == nil || end <= start || busy || store.isScanning)
            }
        }
        .padding(24).frame(minWidth: 720, minHeight: 420)
        .task {
            observations = await store.pendingCursorRows()
            if let rule = store.cursorPreference { csv = rule.file; start = rule.interval.start; end = rule.interval.end }
        }
    }

    private func chooseCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.begin { result in if result == .OK { csv = panel.url } }
    }

    private func apply() async {
        guard let csv, end > start else { return }
        busy = true
        defer { busy = false }
        do {
            try await store.saveCursorPreference(CursorPreference(file: csv, interval: DateInterval(start: start, end: end)))
            observations = await store.pendingCursorRows()
            message = "已按所选 CSV 和覆盖时间重新核对。"
        } catch { message = error.localizedDescription }
    }
}
