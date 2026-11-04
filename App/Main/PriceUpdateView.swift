import SwiftUI
import TokenDogCore

struct PriceUpdateView: View {
    let onApply: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var source = PriceFeed.liteLLM
    @State private var since = Date()
    @State private var preview: PricePreview?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("更新模型价目").font(.title2)
            Text("只在点击预览时访问所选公开来源。内置官方价优先，确认后重算所选生效日期以来的估值。")
                .font(.callout).foregroundStyle(.secondary)
            Picker("公开价目源", selection: $source) {
                ForEach(PriceFeed.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.disabled(busy)
            DatePicker("适用起始时间", selection: $since, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                .disabled(busy)
            if let preview {
                Text("可更新 \(preview.changes.count) 项 · 内置价优先 \(preview.protectedCount) 项")
                List(preview.changes) { item in
                    VStack(alignment: .leading) {
                        Text(item.id).lineLimit(1)
                        Text(item.summary).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 160)
            } else { Spacer(minLength: 10) }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("预览差异") { Task { await fetch() } }.disabled(busy)
                Button("确认并重算") {
                    guard let preview else { return }
                    do {
                        try PriceBook.apply(preview)
                        Task { await onApply(); dismiss() }
                    } catch { self.error = error.localizedDescription }
                }.disabled(busy || preview?.changes.isEmpty != false)
            }
        }
        .padding(20).frame(minWidth: 540, minHeight: 380)
        .onChange(of: source) { _, _ in preview = nil }
        .onChange(of: since) { _, _ in preview = nil }
    }

    private func fetch() async {
        busy = true
        preview = nil
        error = nil
        defer { busy = false }
        do { preview = try await PriceBook.preview(source: source, effectiveFrom: since) }
        catch { self.error = error.localizedDescription }
    }
}
