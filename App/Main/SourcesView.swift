import SwiftUI
import ServiceManagement
import TokenDogCore

struct SourcesView: View {
    @ObservedObject var store: DesktopStore
    @State private var clearCandidate: SourceKind?
    @State private var reviewingCursor = false
    @State private var codexAuditSelection: AuditSelection?

    var body: some View {
        HStack(alignment: .top) {
            PageHeading(title: String(localized: "数据来源"), subtitle: String(localized: "扫描本机已有记录。停用后保留历史。"))
            Spacer()
            if store.isScanning {
                ProgressView().controlSize(.small)
                Button("取消扫描") { store.cancel() }
            } else {
                Button("扫描全部来源") { store.scans.discover() }
                    .disabled(DemoMode.isEnabled || store.queryService == nil)
            }
        }
        if store.isScanning { SignalBar(ratio: Double(store.scans.finished) / Double(max(1, store.scans.planned))) }
        SettingsGroup {
            ForEach(SourceKind.allCases, id: \.self) { kind in
                SettingsLine {
                    HStack(alignment: .top, spacing: 12) {
                        SourceBrandMark(source: kind, size: 26)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(kind.sourceLabel).font(Theme.body.weight(.medium)).foregroundStyle(Theme.ink)
                            Text(summary(kind)).font(Theme.small).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                            Text(store.paths[kind]?.path ?? String(localized: "演示来源")).font(Theme.mono).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.middle)
                        }
                    }
                } control: {
                    Button("路径…") { choose(kind) }.disabled(store.isScanning || DemoMode.isEnabled)
                    ThemedMenu(title: String(localized: "更多操作"), minWidth: 160, entries: {
                        [DropdownEntry(id: "clear", title: String(localized: "清除本地历史…"), role: .destructive) { clearCandidate = kind }]
                    }) { open, hovering in
                        Image(systemName: "ellipsis.circle").font(.system(size: 15))
                            .foregroundStyle(open || hovering ? Theme.accent : Theme.muted).frame(width: 26, height: 26)
                            .background(open ? Theme.selection : hovering ? Theme.layer : .clear, in: RoundedRectangle(cornerRadius: 7))
                            .contentShape(Rectangle())
                    }.disabled(store.isScanning || DemoMode.isEnabled)
                    Toggle("启用", isOn: Binding(get: { store.enabled.contains(kind) }, set: { store.enable(kind, $0) }))
                        .toggleStyle(ThemedSwitchStyle()).disabled(store.isScanning || DemoMode.isEnabled)
                        .help(store.isScanning ? String(localized: "正在扫描，结束后可更改") : String(localized: "启用或停用此来源"))
                }
            }
        }
        SettingsGroup(String(localized: "高级核对与导入")) {
            SettingsRow(String(localized: "Codex 线程用量对账"), detail: String(localized: "选择 Codex 的 state_*.sqlite（仅本次对账）")) {
                Button("选择文件…") { chooseCodexState() }
            }
            SettingsRow(String(localized: "Cursor 工作区索引"),
                        detail: store.cursorUserDirectory?.path ?? String(localized: "选择 Cursor 的 User 目录以关联本地项目")) {
                if store.cursorUserDirectory != nil { Button("撤销工作区读取") { Task { await store.setCursorUserDirectory(nil) } } }
                Button("选择目录…") { chooseCursorUserDirectory() }
            }
            SettingsRow(String(localized: "Cursor 待核对明细"), detail: String(localized: "待核对 \(store.cursorReviewCount) 条")) {
                if store.cursorPreference != nil { Button("撤销 CSV 优先范围") { Task { try? await store.saveCursorPreference(nil) } } }
                Button("查看与导入…") { reviewingCursor = true }
            }
        }
        .disabled(store.isScanning || DemoMode.isEnabled)
        .sheet(isPresented: $reviewingCursor) { CursorReview(store: store) }
        .sheet(item: $codexAuditSelection) { selection in
            if let service = store.queryService { CodexAuditSheet(database: selection.file, service: service) }
        }
        .alert(String(localized: "清除所选来源的历史？"), isPresented: Binding(get: { clearCandidate != nil }, set: { if !$0 { clearCandidate = nil } }), presenting: clearCandidate) { kind in
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { Task { await store.clear(kind) } }
        } message: { kind in Text(String(localized: "将清除 TokenDog 保存的 \(kind.sourceLabel) 索引。")) }
    }

    private func summary(_ kind: SourceKind) -> String {
        let status = store.statuses[kind] ?? (store.enabled.contains(kind) ? String(localized: "已启用") : String(localized: "未启用"))
        guard let stat = store.sourceStats[kind] else { return status }
        return status + " · " + String(localized: "已入账 ") + ShortFormat.tokens(stat.events) + String(localized: " 条")
            + (store.scans.lastSuccessful[kind].map { String(localized: " · 上次读取 \($0.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale)))") } ?? "")
    }

    private func choose(_ kind: SourceKind) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.title = String(localized: "选择 \(kind.sourceLabel) 的数据来源")
        panel.begin { result in
            if result == .OK, let url = panel.url { store.setLocation(kind, url: url) }
        }
    }

    private func chooseCursorUserDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        panel.title = String(localized: "选择 Cursor 的 User 目录以关联本地项目")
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
        panel.title = String(localized: "选择 Codex 的 state_*.sqlite（仅本次对账）")
        panel.begin { result in
            if result == .OK, let file = panel.url { codexAuditSelection = AuditSelection(file: file) }
        }
    }
}

private struct AuditSelection: Identifiable {
    let file: URL
    var id: URL { file }
}

struct CodexAuditSheet: View {
    @Environment(\.dismiss) private var dismiss
    let database: URL
    let service: TokenDogService
    @State private var rows: [CodexThreadAudit]?
    @State private var error: String?
    @State private var filter: CodexThreadAudit.Status?

    var body: some View {
        SheetScaffold(title: String(localized: "Codex 线程用量对账"),
                      subtitle: String(localized: "本次只读 \(database.lastPathComponent)，按线程与账本中已导入的全部 Codex 明细核对。差额为明细减去状态库计数，不计入总览。")) {
            if let rows {
                ThemedPicker("筛选", selection: $filter, values: [nil] + CodexThreadAudit.Status.allCases.map(Optional.some)) { status in
                    if let status { String(localized: "\(status.rawValue)（\(rows.lazy.filter { $0.status == status }.count)）") }
                    else { String(localized: "全部（\(rows.count)）") }
                }
                SheetList {
                    ForEach(rows.filter { filter == nil || $0.status == filter }) { row in
                        SheetListRow {
                            HStack {
                                Text(row.id).font(Theme.mono).textSelection(.enabled)
                                Spacer()
                                Text(row.status.rawValue).font(Theme.small.weight(.semibold))
                            }
                            Text("状态库 \(row.stateTokens?.formatted(.number.locale(AppLanguage.locale)) ?? "—") · 明细已知合计 \(row.detailTokens?.formatted(.number.locale(AppLanguage.locale)) ?? "—") · 差额 \(row.difference?.formatted(.number.locale(AppLanguage.locale)) ?? "—")")
                                .font(Theme.label).monospacedDigit()
                            Text(String(localized: "\(row.detailEvents) 条明细，\(row.unknownEvents) 条计数未知\(row.directory.map { " · " + $0 } ?? "")"))
                                .font(Theme.small).foregroundStyle(Theme.muted)
                        }
                    }
                }
            } else if let error {
                Text(error).foregroundStyle(Theme.danger)
                Spacer()
            } else {
                ProgressView("正在读取状态库…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } actions: {
            Spacer()
            Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .frame(minWidth: 680, minHeight: 460)
        .task(id: database) {
            do { rows = try await service.auditCodexState(database) } catch is CancellationError {} catch { self.error = String(localized: "状态库不可读。请选择正确的文件，或稍后重试。") }
        }
    }
}
