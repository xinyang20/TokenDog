import SwiftUI
import ServiceManagement
import TokenDogCore

struct SourcesView: View {
    @ObservedObject var store: DesktopStore
    @State private var clearCandidate: SourceKind?
    @State private var reviewingCursor = false
    @State private var codexAuditSelection: AuditSelection?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            HStack {
                PageHeading(title: "数据来源", subtitle: "扫描本机已有记录。停用后保留历史。")
                Spacer()
                if store.isScanning {
                    ProgressView().controlSize(.small)
                    Button("取消扫描") { store.cancel() }
                } else {
                    Button("扫描全部来源") { store.scans.discover() }
                        .disabled(DemoMode.isEnabled || store.queryService == nil)
                }
            }
            if store.isScanning { ProgressView(value: Double(store.scans.finished), total: Double(max(1, store.scans.planned))) }
            ForEach(SourceKind.allCases, id: \.self) { kind in
                Card {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 5) {
                            Label { Text(kind.label) } icon: { Image(systemName: Theme.symbol(kind)).foregroundStyle(Theme.toolColor(kind)) }.font(Theme.heading)
                            Text(store.statuses[kind] ?? (store.enabled.contains(kind) ? "已启用" : "未启用"))
                                .font(Theme.label).foregroundStyle(Theme.muted)
                            Text(store.paths[kind]?.path ?? "演示来源").font(Theme.mono).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                            if let s = store.sourceStats[kind] {
                                Text("已入账 " + ShortFormat.tokens(s.events) + " 条" + (store.scans.lastSuccessful[kind].map { " · 上次读取 " + $0.formatted() } ?? "")).font(Theme.small)
                            }
                        }
                        Spacer()
                        Button("路径…") { choose(kind) }.disabled(store.isScanning || DemoMode.isEnabled)
                        Menu { Button("清除本地历史…", role: .destructive) { clearCandidate = kind } } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).fixedSize().disabled(store.isScanning || DemoMode.isEnabled)
                        Toggle("启用", isOn: Binding(get: { store.enabled.contains(kind) }, set: { store.enable(kind, $0) }))
                            .labelsHidden().toggleStyle(.switch).disabled(store.isScanning || DemoMode.isEnabled)
                            .help(store.isScanning ? "正在扫描，结束后可更改" : "启用或停用此来源")
                    }
                }
            }
            DisclosureGroup("高级核对与导入") {
                VStack(alignment: .leading, spacing: 8) {
                    Button("选择 Codex 状态库并核对…") { chooseCodexState() }
                    Button("选择 Cursor 工作区索引目录…") { chooseCursorUserDirectory() }
                    if store.cursorUserDirectory != nil { Button("撤销工作区读取") { Task { await store.setCursorUserDirectory(nil) } } }
                    Button("Cursor CSV 与待核对记录（\(store.cursorReviewCount)）…") { reviewingCursor = true }
                    if store.cursorPreference != nil { Button("撤销 CSV 优先范围") { Task { try? await store.saveCursorPreference(nil) } } }
                }.padding(.vertical, 10).disabled(store.isScanning || DemoMode.isEnabled)
            }
        }
        .sheet(isPresented: $reviewingCursor) { CursorReview(store: store) }
        .sheet(item: $codexAuditSelection) { selection in
            if let service = store.queryService { CodexAuditSheet(database: selection.file, service: service) }
        }
        .alert("清除所选来源的历史？", isPresented: Binding(get: { clearCandidate != nil }, set: { if !$0 { clearCandidate = nil } }), presenting: clearCandidate) { kind in
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { Task { await store.clear(kind) } }
        } message: { kind in Text("将清除 TokenDog 保存的 " + kind.label + " 索引。") }
    }

    private func choose(_ kind: SourceKind) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.title = "选择 \(kind.label) 的数据来源"
        panel.begin { result in
            if result == .OK, let url = panel.url { store.setLocation(kind, url: url) }
        }
    }

    private func chooseCursorUserDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        panel.title = "选择 Cursor 的 User 目录以关联本地项目"
        panel.begin { result in
            if result == .OK, let url = panel.url {
                Task { await store.setCursorUserDirectory(url) }
            }
        }
    }

    private func chooseCodexState() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.title = "选择 Codex 的 state_*.sqlite（仅本次对账）"
        panel.begin { result in
            if result == .OK, let file = panel.url { codexAuditSelection = AuditSelection(file: file) }
        }
    }
}

private struct AuditSelection: Identifiable {
    let file: URL
    var id: URL { file }
}

private struct CodexAuditSheet: View {
    @Environment(\.dismiss) private var dismiss
    let database: URL
    let service: TokenDogService
    @State private var rows: [CodexThreadAudit]?
    @State private var error: String?
    @State private var filter: CodexThreadAudit.Status?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Codex 线程用量对账").font(.title2.bold())
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("本次只读 \(database.lastPathComponent)，按线程与账本中已导入的全部 Codex 明细核对。差额为明细减去状态库计数，不计入总览。")
                .font(.callout).foregroundStyle(.secondary)
            if let rows {
                Picker("筛选", selection: $filter) {
                    Text("全部（\(rows.count)）").tag(nil as CodexThreadAudit.Status?)
                    ForEach(CodexThreadAudit.Status.allCases, id: \.self) { status in
                        Text("\(status.rawValue)（\(rows.lazy.filter { $0.status == status }.count)）").tag(Optional(status))
                    }
                }
                List(rows.filter { filter == nil || $0.status == filter }) { row in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(row.id).font(.caption.monospaced()).textSelection(.enabled)
                            Spacer()
                            Text(row.status.rawValue).font(.caption.weight(.medium))
                        }
                        Text("状态库 \(row.stateTokens?.formatted() ?? "—") · 明细已知合计 \(row.detailTokens?.formatted() ?? "—") · 差额 \(row.difference?.formatted() ?? "—")")
                            .font(.callout).monospacedDigit()
                        Text("\(row.detailEvents) 条明细，\(row.unknownEvents) 条计数未知\(row.directory.map { " · " + $0 } ?? "")")
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 3)
                }
            } else if let error {
                Text(error).foregroundStyle(Theme.danger)
                Spacer()
            } else {
                ProgressView("正在读取状态库…")
                Spacer()
            }
        }
        .padding(20).frame(minWidth: 680, minHeight: 460)
        .task(id: database) {
            do { rows = try await service.auditCodexState(database) } catch is CancellationError {} catch { self.error = "状态库不可读。请选择正确的文件，或稍后重试。" }
        }
    }
}
