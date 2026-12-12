import SwiftUI
import TokenDogCore

struct PriceUpdateView: View {
    let targets: () async throws -> Set<String>
    let onApply: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var source = PriceFeed.openRouter
    @State private var since = Date()
    @State private var preview: PricePreview?
    @State private var busy = false
    @State private var error: String?
    @State private var noTargets = false

    var body: some View {
        SheetScaffold(title: String(localized: "更新模型价目"),
                      subtitle: String(localized: "只匹配账本中有记录、缺少价目或已按公开价目估值的模型。确认后保存后备价格，并重算所选生效日期以来的估值。")) {
            HStack(spacing: 20) {
                ThemedPicker("公开价目源", selection: $source, values: [.openRouter, .modelsDev, .liteLLM]) { $0.rawValue }
                CalendarField(String(localized: "适用起始时间"), selection: $since, latest: .now)
            }.disabled(busy)
            if let preview {
                Text("可更新 \(preview.changes.count) 项 · 来源未收录 \(preview.unmatched.count) 项").font(Theme.label.weight(.semibold))
                if !preview.unmatched.isEmpty {
                    Text("来源未收录：\(preview.unmatched.joined(separator: ", "))").font(Theme.small).foregroundStyle(Theme.muted)
                        .lineLimit(3).help(preview.unmatched.joined(separator: "\n"))
                }
                if preview.changes.isEmpty {
                    Text("当前生效日期没有可应用的差异。可选择另一个来源，或关闭窗口。")
                        .font(Theme.label).foregroundStyle(Theme.muted)
                }
                SheetList {
                    ForEach(preview.changes) { item in
                        SheetListRow {
                            Text(item.id).font(Theme.label.weight(.medium)).lineLimit(1)
                            Text(item.summary).font(Theme.small).foregroundStyle(Theme.muted)
                        }
                    }
                }
                .frame(minHeight: 160)
            } else if noTargets {
                Text("账本中没有缺少价目或已按公开价目估值的模型，无需更新。")
                    .font(Theme.label).foregroundStyle(Theme.muted).frame(maxHeight: .infinity)
            } else if busy {
                ProgressView("正在读取 \(source.rawValue) 的公开价目…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("点击「预览差异」查看可更新的模型、价格和生效区间。")
                    .font(Theme.label).foregroundStyle(Theme.muted).frame(maxHeight: .infinity)
            }
            if let error { Text(error).font(Theme.label).foregroundStyle(Theme.danger) }
        } actions: {
            Spacer()
            Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("预览差异") { Task { await fetch() } }.disabled(busy)
            Button(busy && preview != nil ? String(localized: "正在重算…") : String(localized: "确认并重算")) { Task { await apply() } }
                .buttonStyle(DashboardButton(prominent: true))
                .disabled(busy || preview?.changes.isEmpty != false)
        }
        .frame(minWidth: 540, minHeight: 380)
        .onChange(of: source) { _, _ in preview = nil }
        .onChange(of: since) { _, _ in preview = nil }
    }

    private func fetch() async {
        busy = true
        preview = nil
        error = nil
        noTargets = false
        defer { busy = false }
        do {
            let models = try await targets()
            guard !models.isEmpty else { noTargets = true; return }
            preview = try await PriceBook.preview(source: source, effectiveFrom: since, models: models)
        }
        catch is CancellationError { return }
        catch { self.error = Self.previewError(error) }
    }

    private func apply() async {
        guard !busy, let preview else { return }
        busy = true
        error = nil
        defer { busy = false }
        do {
            try PriceBook.apply(preview)
            await onApply()
            dismiss()
        } catch {
            self.preview = nil
            self.error = String(localized: "补充价目未保存。请检查本机存储空间和数据目录的写入权限，重新预览后再确认。")
        }
    }

    static func previewError(_ error: Error) -> String {
        if let network = error as? URLError {
            if network.code == .notConnectedToInternet { return String(localized: "当前没有网络。连接网络后点击「预览差异」重试。") }
            if network.code == .timedOut { return String(localized: "公开价目源响应超时。请稍后重试或选择另一个来源。") }
            return String(localized: "无法连接所选价目源。请检查网络或选择另一个公开来源。")
        }
        return String(localized: "未取得可识别的价目差异。请更换公开来源或稍后重新预览；现有估值仍可使用。")
    }
}
