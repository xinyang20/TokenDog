import Charts
import SwiftUI
import TokenDogCore

struct ProjectRow: Identifiable {
    let group: LedgerGroup
    var id: String { group.key }
    var name: String { ShortFormat.project(group.displayName) }
    var token: Int { group.totals.tokens }
    var usd: Double { group.totals.usd }
    var count: Int { group.sessionCount }
    var latest: Date { group.lastActive ?? .distantPast }
    var model: String { ShortFormat.model(group.mainModel) }
}

struct ProjectView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: DesktopStore
    @ObservedObject private var query: ViewQueries
    @State private var search = ""
    @State private var sorts = [KeyPathComparator(\ProjectRow.token, order: .reverse)]
    @State private var editing: ProjectRow?
    init(store: DesktopStore) {
        self.store = store
        query = store.query
    }
    private var rows: [ProjectRow] {
        (query.dashboard?.projects ?? []).map(ProjectRow.init).filter {
            search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
                || $0.id.localizedCaseInsensitiveContains(search)
        }.sorted(using: sorts)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            HStack {
                PageHeading(title: "项目汇总", subtitle: "按项目汇总所选时段的用量，选择项目查看趋势与会话。")
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            FilterChips(store: store)
            if query.phase != .ready {
                QueryNotice(phase: query.phase, noun: "项目", retry: refresh)
                Spacer()
            } else {
                if let data = query.dashboard {
                    MetricRibbon(items: [
                        .init(label: "活跃项目", value: data.projectCount.formatted(), icon: "folder.fill"),
                        .init(label: "所选时段 Token", value: data.totals.tokenText, icon: "waveform", help: data.totals.tokens.formatted()),
                        .init(label: "API 等价值", value: data.totals.costText, icon: "banknote")])
                }
                HSplitView {
                    VStack(spacing: 8) {
                        SearchBox(query: $search, prompt: "搜索项目")
                        Table(rows, selection: $store.selectedProject, sortOrder: $sorts) {
                            TableColumn("项目", value: \.name) { r in
                                Label(r.name, systemImage: "folder").lineLimit(1).help(r.group.displayName)
                            }
                            .width(min: 90, ideal: 190)
                            TableColumn("Token", value: \.token) { r in
                                Text(r.group.totals.tokenText).monospacedDigit().help(r.token.formatted())
                            }.width(min: 52, ideal: 80)
                            TableColumn("美元", value: \.usd) { r in
                                Text(ShortFormat.money(r.group.totals.usdEvents > 0 ? r.usd : nil))
                                    .monospacedDigit()
                            }.width(min: 54, ideal: 84)
                            TableColumn("会话", value: \.count) { r in Text(r.count.formatted()) }.width(
                                min: 36, ideal: 56)
                            TableColumn("最近活动", value: \.latest) { r in
                                Text(r.group.lastActive?.formatted(date: .abbreviated, time: .omitted) ?? "—")
                            }.width(min: 66, ideal: 100)
                            TableColumn("主要模型", value: \.model).width(min: 75, ideal: 135)
                        }.ledgerTableStyle().contextMenu(forSelectionType: String.self) { ids in
                            if let row = rows.first(where: { ids.contains($0.id) }), !row.id.isEmpty, row.id != "未归属" {
                                Button("更改归属…") { editing = row }
                            }
                        }
                        .overlay { if rows.isEmpty { Text("没有匹配的项目").foregroundStyle(Theme.muted) } }
                    }.frame(minWidth: 260)
                    if let row = rows.first(where: { $0.id == store.selectedProject }) {
                        ProjectDetail(store: store, row: row, close: { store.selectedProject = nil }, openSessions: { dismiss() })
                            .frame(minWidth: 250, idealWidth: 330, maxWidth: 480)
                    }
                }
            }
        }.padding(Theme.pagePadding).background(Theme.background)
            .sheet(item: $editing) { row in
                ProjectAssignmentSheet(store: store, row: row)
            }
    }
    private func refresh() {
        Task { await store.retryReport() }
    }
}

struct ProjectAssignmentSheet: View {
    @ObservedObject var store: DesktopStore
    let row: ProjectRow
    @Environment(\.dismiss) private var dismiss
    @State private var alias: String
    @State private var saving = false

    init(store: DesktopStore, row: ProjectRow) {
        self.store = store
        self.row = row
        _alias = State(initialValue: row.name)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            SectionHeading(title: "更改项目归属", detail: "同一项目在各会话中的记录一起更新。输入已有项目名可合并统计。")
            TextField("项目名", text: $alias)
            HStack {
                Button("取消") { dismiss() }.buttonStyle(DashboardButton())
                Button("恢复原始归属") { apply(nil) }.buttonStyle(DashboardButton())
                Spacer()
                Button("保存") { apply(alias) }.buttonStyle(DashboardButton(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(alias.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(20).frame(width: 390).background(Theme.background)
        .disabled(saving).interactiveDismissDisabled(saving)
    }
    private func apply(_ target: String?) {
        guard !saving else { return }
        saving = true
        Task {
            await store.renameProject(row.id, to: target)
            saving = false
            if store.error == nil { dismiss() }
        }
    }
}

struct SearchBox: View {
    @Binding var query: String
    let prompt: String
    @FocusState private var focused: Bool
    var body: some View {
        HStack {
            Image(systemName: "magnifyingglass")
            TextField(prompt, text: $query).textFieldStyle(.plain).focused($focused)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }.buttonStyle(.plain)
            }
        }.font(Theme.label).foregroundStyle(Theme.muted).padding(8).background(
            Theme.surface, in: RoundedRectangle(cornerRadius: 7)
        )
        .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(focused ? Theme.accent : Theme.border, lineWidth: focused ? 1.3 : 0.7) }
    }
}

private struct ProjectDetail: View {
    @ObservedObject var store: DesktopStore
    let row: ProjectRow
    let close: () -> Void
    let openSessions: () -> Void
    @State private var sessions: [LedgerSession] = []
    @State private var trend: [LedgerSeriesPoint] = []
    @State private var failure = false
    private struct Key: Equatable {
        let project: String
        let filter: UsageFilter
        let revision: Int
    }
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    SectionHeading(title: row.name, detail: "项目明细")
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.plain)
                }
                Card {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(row.group.totals.tokenText).font(Theme.bigNumber).help(row.token.formatted())
                        Text("\(row.group.totals.costText)　·　\(row.count) 个会话").font(Theme.label)
                        Chart(trend, id: \.date) { point in
                            AreaMark(x: .value("日期", point.date), y: .value("Token", point.totals.tokens))
                                .foregroundStyle(Theme.accent.opacity(0.2))
                            LineMark(x: .value("日期", point.date), y: .value("Token", point.totals.tokens))
                                .foregroundStyle(Theme.accent)
                        }.chartXAxis(.hidden).chartYAxis(.hidden).frame(height: 48)
                    }
                }
                SectionHeading(title: "最近会话")
                if failure {
                    Text("项目明细读取失败").font(Theme.label)
                    Button("重试") { Task { await load() } }
                }
                ForEach(sessions, id: \.stableID) { s in
                    Button {
                        store.selectedSession = SessionSelection(source: s.metadata.source, id: s.metadata.id)
                        store.page = .sessions
                        openSessions()
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(s.displayTitle).lineLimit(1).font(Theme.label)
                            Text("\(s.metadata.source.label) · \(s.totals.tokenText) token").font(Theme.small)
                                .foregroundStyle(Theme.muted)
                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Divider()
                }
                if let meta = sessions.first?.metadata {
                    if let dir = meta.directory {
                        Text(dir).font(Theme.mono).foregroundStyle(Theme.muted).textSelection(.enabled)
                    }
                    if let branch = meta.gitBranch {
                        Label(branch, systemImage: "arrow.triangle.branch").font(Theme.small)
                    }
                }
                Button("查看项目全部会话") {
                    store.filter.project = row.id
                    store.selectedSession = nil
                    store.page = .sessions
                    openSessions()
                }
            }.padding(.horizontal, 12)
        }.task(id: Key(project: row.id, filter: store.filter, revision: store.revision)) {
            await load()
        }
    }
    private func load() async {
        guard let service = store.queryService else { return }
        var filter = store.filter.ledger()
        filter.project = row.id
        do {
            let rows = try await service.sessions(filter, limit: 10)
            let bins = try await service.series(filter, bucket: .day)
            guard !Task.isCancelled else { return }
            sessions = rows
            trend = bins
            failure = false
        } catch { if !Task.isCancelled { failure = true } }
    }
}
