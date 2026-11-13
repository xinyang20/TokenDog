import Charts
import SwiftUI
import TokenDogCore

struct ProjectRow: Identifiable {
    let group: LedgerGroup
    var id: String { group.key }
    var name: String { ShortFormat.project(group.displayName) }
    var count: Int { group.sessionCount }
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
            SectionHeading(title: String(localized: "更改项目归属"), detail: String(localized: "同一项目在各会话中的记录一起更新。输入已有项目名可合并统计。"))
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

struct ProjectSummaryPopover: View {
    let store: DesktopStore
    let row: ProjectRow
    let filter: LedgerFilter
    @State private var trend: [LedgerSeriesPoint] = []
    @State private var metadata: SessionMetadata?
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(row.name).font(Theme.heading)
            Chart(trend, id: \.date) { point in
                AreaMark(x: .value(String(localized: "日期"), point.date), y: .value("Token", point.totals.tokens))
                    .foregroundStyle(Theme.accent.opacity(0.2))
                LineMark(x: .value(String(localized: "日期"), point.date), y: .value("Token", point.totals.tokens))
                    .foregroundStyle(Theme.accent)
            }.chartXAxis(.hidden).chartYAxis(.hidden).frame(height: 48)
            if let directory = metadata?.directory { Text(directory).font(Theme.mono).textSelection(.enabled) }
            if let branch = metadata?.gitBranch { Label(branch, systemImage: "arrow.triangle.branch") }
            if failed { Text("项目明细读取失败").foregroundStyle(Theme.warning) }
        }.padding(14).frame(width: 300)
        .task(id: filter) {
            guard let service = store.queryService else { return }
            do {
                let session = try await service.sessions(filter, limit: 1).first
                let bins = try await service.series(filter, bucket: .day)
                guard !Task.isCancelled else { return }
                metadata = session?.metadata
                trend = bins
                failed = false
            } catch { if !Task.isCancelled { failed = true } }
        }
    }
}
