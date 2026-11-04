import SwiftUI
import ServiceManagement
import TokenDogCore

struct SourcesView: View {
    @ObservedObject var store: DesktopStore
    @State private var clearCandidate: SourceKind?
    @State private var loginEnabled = SMAppService.mainApp.status == .enabled
    @State private var editingPrices = false
    @State private var reviewingCursor = false
    @State private var codexAuditSelection: AuditSelection?
    @AppStorage("islandLeftMetric") private var leftMetric = IslandMetric.today
    @AppStorage("islandRightMetric") private var rightMetric = IslandMetric.cost

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("数据来源").font(.largeTitle.bold())
                    Spacer()
                    if store.isScanning {
                        ProgressView().controlSize(.small)
                        Button("取消刷新") { store.cancel() }
                    } else {
                        Button("刷新已启用来源") { store.refresh() }.disabled(store.enabled.isEmpty)
                    }
                }
                Text("选择需要读取的本地来源。停用后保留历史，清除会删除该来源的本地索引。").foregroundStyle(.secondary)
                ForEach(SourceKind.allCases, id: \.self) { kind in
                    GroupBox {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 5) {
                                Toggle(kind.label, isOn: Binding(
                                    get: { store.enabled.contains(kind) }, set: { store.enable(kind, $0) }
                                )).toggleStyle(.switch).disabled(store.isScanning)
                                Text(store.paths[kind]?.path ?? "尚未指定路径").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                                if let coverage = store.overview.bySource[kind] {
                                    Text("账本 \(coverage.records) 条 · \(coverage.first?.formatted(date: .abbreviated, time: .omitted) ?? "日期未知") 至 \(coverage.last?.formatted(date: .abbreviated, time: .omitted) ?? "日期未知")")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                if kind == .codex {
                                    Button("选择状态库并核对线程用量…") { chooseCodexState() }.disabled(store.isScanning)
                                }
                                if kind == .cursor {
                                    Text("工作区目录：\(store.cursorUserDirectory?.path ?? "未授权") · 待核对 \(store.cursorReviewCount) 条")
                                        .font(.caption).foregroundStyle(.secondary)
                                    HStack {
                                        Button("选择 Cursor User 目录…") { chooseCursorUserDirectory() }
                                        if store.cursorUserDirectory != nil {
                                            Button("撤销") { Task { await store.setCursorUserDirectory(nil) } }
                                        }
                                    }.disabled(store.isScanning)
                                    if store.cursorReviewCount > 0 {
                                        Button("查看待核对明细…") { reviewingCursor = true }
                                    }
                                    if let rule = store.cursorPreference {
                                        Text("优先采用 \(rule.file.lastPathComponent) · \(rule.interval.start.formatted()) 至 \(rule.interval.end.formatted())")
                                            .font(.caption).foregroundStyle(.secondary)
                                        Button("撤销 CSV 优先规则") {
                                            Task {
                                                do { try await store.saveCursorPreference(nil) }
                                                catch { store.error = error.localizedDescription }
                                            }
                                        }.disabled(store.isScanning)
                                    }
                                }
                                if store.activeSource == kind {
                                    Label("正在读取", systemImage: "arrow.triangle.2.circlepath").font(.caption)
                                } else if let status = store.statuses[kind] {
                                    Text(status).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Button("选择路径…") { choose(kind) }.disabled(store.isScanning)
                            Button("清除…") { clearCandidate = kind }.disabled(store.isScanning)
                        }.padding(4)
                    }
                }
                GroupBox("桌面显示") {
                    VStack(alignment: .leading, spacing: 12) {
                        Toggle("显示灵动岛", isOn: $store.islandEnabled)
                        if store.islandEnabled {
                            HStack {
                                Picker("左侧", selection: $leftMetric) {
                                    ForEach(IslandMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                                }
                                Picker("右侧", selection: $rightMetric) {
                                    ForEach(IslandMetric.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                                }
                            }
                        }
                        Toggle("登录时启动", isOn: Binding(get: { loginEnabled }, set: { value in
                            do {
                                if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                                loginEnabled = SMAppService.mainApp.status == .enabled
                                if SMAppService.mainApp.status == .requiresApproval {
                                    store.error = "请在系统设置的登录项中允许 TokenDog 启动。"
                                }
                            } catch { store.error = error.localizedDescription }
                        }))
                    }.padding(4).frame(maxWidth: .infinity, alignment: .leading)
                }
                Button("查看与更新 API 价目…") { editingPrices = true }
            }.padding(24)
        }
        .navigationTitle("数据来源")
        .sheet(isPresented: $reviewingCursor) { CursorReview(store: store) }
        .sheet(item: $codexAuditSelection) { selected in
            CodexAuditSheet(database: selected.file, entries: store.overview.entries)
        }
        .sheet(isPresented: $editingPrices) {
            PriceUpdateView {
                do { try await store.reload() } catch { store.error = error.localizedDescription }
            }
        }
        .alert("清除所选来源的历史？", isPresented: Binding(
            get: { clearCandidate != nil }, set: { if !$0 { clearCandidate = nil } }
        ), presenting: clearCandidate) { kind in
            Button("取消", role: .cancel) {}
            Button("清除", role: .destructive) { Task { await store.clear(kind) } }
        } message: { kind in Text("将停用 \(kind.label) 并清除 TokenDog 保存的该来源历史。来源文件保持完整。") }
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
    let entries: [Entry]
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
                Text(error).foregroundStyle(.red)
                Spacer()
            } else {
                ProgressView("正在读取状态库…")
                Spacer()
            }
        }
        .padding(20).frame(minWidth: 680, minHeight: 460)
        .task(id: database) {
            let work = Task.detached(priority: .utility) { [database, entries] in
                try CodexStateAudit.compare(stateDatabase: database, events: entries.map(\.event))
            }
            do { rows = try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() } }
            catch is CancellationError {} catch { self.error = error.localizedDescription }
        }
    }
}
