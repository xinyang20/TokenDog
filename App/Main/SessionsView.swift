import SwiftUI
import TokenDogCore

extension LedgerSession {
    var stableID: SessionSelection { SessionSelection(source: metadata.source, id: metadata.id) }
    var displayTitle: String {
        if let title = metadata.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty, title != metadata.id {
            return title.hasPrefix("/") ? ShortFormat.project(title) : title
        }
        let date =
            (metadata.startedAt ?? metadata.updatedAt)?.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: AppLanguage.locale))
            ?? String(localized: "时间未知")
        return String(localized: "\(metadata.source.label) · \(date)")
    }
    var projectLabel: String {
        ShortFormat.project(metadata.projectName ?? metadata.project ?? String(localized: "未归属"))
    }
}

/// Last activity, tokens and value in fixed columns, so the figures of every row and project heading line up.
struct SessionFigures: View {
    let updated: Date?
    let totals: LedgerTotals
    /// A list under a day heading only repeats the time of day.
    var timeOnly = false

    private var time: String {
        guard let updated else { return "—" }
        if timeOnly { return updated.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: AppLanguage.locale)) }
        let style = Date.FormatStyle.dateTime.locale(AppLanguage.locale).month(.twoDigits).day(.twoDigits).hour().minute()
        return updated.formatted(Calendar.current.isDate(updated, equalTo: .now, toGranularity: .year) ? style : style.year())
    }

    var body: some View {
        HStack(spacing: 14) {
            Text(time).font(Theme.small.monospacedDigit()).foregroundStyle(Theme.muted).frame(width: timeOnly ? 64 : 118, alignment: .trailing)
                .help(updated.map { windowDate($0) } ?? "")
            Text(totals.tokenText).font(Theme.label.monospacedDigit()).foregroundStyle(Theme.ink).frame(width: 66, alignment: .trailing)
                .help(totals.tokens.formatted(.number.locale(AppLanguage.locale)))
            Text(totals.costText(compact: true)).font(Theme.label.monospacedDigit()).foregroundStyle(Theme.muted).frame(width: 92, alignment: .trailing)
                .help(([totals.priceComposition] + totals.displayMoney.notes).filter { !$0.isEmpty }.joined(separator: "\n"))
        }.lineLimit(1).minimumScaleFactor(0.75)
    }
}

struct SessionLine: View {
    let session: LedgerSession
    var timeOnly = false
    var body: some View {
        let meta = session.metadata
        HStack(spacing: 10) {
            SourceBrandMark(source: meta.source, size: 24)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(session.displayTitle).lineLimit(1).font(Theme.label.weight(.medium)).foregroundStyle(Theme.ink)
                    if meta.isSubagent { WindowTag(text: String(localized: "子代理"), tone: Theme.muted) }
                }
                Text([meta.source.label, session.projectLabel, meta.model.flatMap { $0.isEmpty ? nil : $0 }].compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.small).foregroundStyle(Theme.muted).lineLimit(1)
            }
            Spacer(minLength: 12)
            SessionFigures(updated: meta.updatedAt, totals: session.totals, timeOnly: timeOnly)
        }.padding(.vertical, 7).contentShape(Rectangle())
    }
}

/// A plain row that answers the pointer with a quiet highlight.
struct RowButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }
    private struct Row: View {
        let configuration: Configuration
        @State private var hovering = false
        var body: some View {
            configuration.label.padding(.horizontal, 8)
                .background(configuration.isPressed ? Theme.layer : hovering ? Theme.layer.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 8))
                .onHover { hovering = $0 }
        }
    }
}

/// The surface that groups the rows of one day or one project.
struct ListCard<Content: View>: View {
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0, content: content)
            .padding(.horizontal, 5).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.border, lineWidth: 0.7) }
    }
}

private struct SessionFamilyRow: View {
    let family: SessionFamily
    var timeOnly = false
    let open: (LedgerSession) -> Void
    @State private var expanded = false

    private func row(_ session: LedgerSession) -> some View {
        Button { open(session) } label: { SessionLine(session: session, timeOnly: timeOnly) }
            .buttonStyle(RowButton()).help("会话详情").accessibilityIdentifier("sessions.row")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                // Every row keeps the disclosure slot, so the tool marks stay in one column.
                Group {
                    if !family.children.isEmpty {
                        Button { expanded.toggle() } label: {
                            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                                .rotationEffect(.degrees(expanded ? 90 : 0)).frame(width: 16, height: 28).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel("子会话")
                    } else { Color.clear }
                }.frame(width: 16, height: 28)
                row(family.main)
            }
            if expanded {
                ForEach(family.children, id: \.stableID) { child in row(child).padding(.leading, 40) }
            }
        }
    }
}

private enum SessionOrdering: String, CaseIterable {
    case recent = "最近活动"
    case tokens = "Token"
    case cost = "估值"
    case title = "标题"
    var sql: LedgerSessionSort {
        switch self {
        case .recent: .recent
        case .tokens: .tokens
        case .cost: MoneyDisplay.shared.usesYuan ? .costCNY : .cost
        case .title: .title
        }
    }
}
struct SessionsView: View {
    @ObservedObject var store: DesktopStore
    @ObservedObject private var query: ViewQueries
    @State private var search = ""
    @State private var sort = SessionOrdering.recent
    @State private var page = 0
    @State private var hasMore = false
    @State private var total: Int?
    @State private var rows: [SessionFamily] = []
    @State private var projects: [LedgerGroup] = []
    @State private var localSummary: (LedgerTotals, Int, Int)?
    @State private var phase = QueryPhase.loading
    @State private var expanded: Set<String> = []
    @State private var editing: ProjectRow?
    private let pageSize = 100

    init(store: DesktopStore) {
        self.store = store
        query = store.query
    }
    private struct Key: Equatable {
        let filter: LedgerFilter
        let search: String
        let currency: MoneyMode
        let sort: SessionOrdering
        let grouping: SessionGrouping
        let page: Int
        let revision: Int
        let dashboard: ViewQueries.ReportKey?
    }
    private var filter: LedgerFilter {
        var result = store.sessionInterval.map { store.filter.ledger(interval: $0) } ?? store.filter.ledger()
        result.hidesCodexAutoReview = store.hidesCodexAutoReview
        return result
    }
    private var key: Key {
        Key(filter: filter, search: search, currency: store.moneyMode, sort: sort,
            grouping: store.sessionGrouping, page: page, revision: store.revision, dashboard: query.completedReport)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            if let label = backTitle { Button(label, action: goBack).buttonStyle(DashboardButton()) }
            if store.selectedSession == nil {
                PageHeading(title: String(localized: "会话"), subtitle: store.sessionInterval.map {
                    $0.start.formatted(Date.FormatStyle(date: .abbreviated, time: $0.duration <= 3600 ? .shortened : .omitted, locale: AppLanguage.locale))
                } ?? String(localized: "按时间或项目浏览会话，点开一项查看逐条请求。"))
            }
            FilterChips(store: store)
            ZStack(alignment: .topLeading) {
                // Keep the list mounted while drilling down so its scroll position and open groups survive Back.
                browser.opacity(store.selectedSession == nil ? 1 : 0)
                    .allowsHitTesting(store.selectedSession == nil).accessibilityHidden(store.selectedSession != nil)
                if let selected = store.selectedSession {
                    SessionDetail(store: store, selected: selected, filter: filter)
                        .id(selected).background(Theme.background)
                }
            }
        }.padding(Theme.pagePadding).frame(maxWidth: .infinity, alignment: .leading).background(Theme.background)
        .sheet(item: $editing) { ProjectAssignmentSheet(store: store, row: $0) }
        .onChange(of: search) { page = 0 }
        .onChange(of: store.filter) { page = 0 }
        .onChange(of: store.hidesCodexAutoReview) { page = 0; store.selectedSession = nil }
        .onChange(of: sort) { page = 0 }
        .onChange(of: store.sessionGrouping) { page = 0 }
        .task(id: key) { await load(key) }
    }

    private var backTitle: String? {
        if store.selectedSession != nil && !store.sessionOpenedFromLink { return String(localized: "返回列表") }
        if let origin = store.sessionOrigin { return origin == .requests ? String(localized: "返回请求分析") : String(localized: "返回总览") }
        return nil
    }
    private func goBack() {
        if store.selectedSession != nil && !store.sessionOpenedFromLink { store.selectedSession = nil; return }
        if let origin = store.sessionOrigin { store.openSidebar(origin) }
    }
    private var browser: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            if let data = query.dashboard {
                let summary = store.sessionInterval == nil && !store.hidesCodexAutoReview ? (data.totals, data.sessionCount, data.projectCount) : localSummary
                if let (totals, sessions, projects) = summary {
                    MetricRibbon(items: [
                        .init(label: String(localized: "会话数"), value: sessions.formatted(.number.locale(AppLanguage.locale)), icon: "bubble.left.and.bubble.right.fill"),
                        .init(label: String(localized: "涉及项目"), value: projects.formatted(.number.locale(AppLanguage.locale)), icon: "folder"),
                        .init(label: "Token", value: totals.tokenText, icon: "waveform"),
                        .init(label: String(localized: "API 等价值"), value: totals.totalCostText, icon: "banknote")
                    ])
                }
            }
            HStack {
                SegmentStrip(options: SessionGrouping.allCases, value: $store.sessionGrouping) { $0.title }
                SearchBox(query: $search, prompt: String(localized: "搜索会话标题或项目"))
                ThemedPicker("排序", selection: $sort, values: SessionOrdering.allCases, fills: true) {
                    String(localized: String.LocalizationValue($0.rawValue))
                }.frame(width: 155)
            }
            if phase == .ready {
                if store.sessionGrouping == .project { projectList } else { dayList }
            } else {
                QueryNotice(phase: store.queryService == nil ? query.phase : phase, noun: String(localized: "匹配的会话")) {
                    Task { await store.retryReport(); await load(key) }
                }
                Spacer()
            }
        }
    }

    private var dayList: some View {
        let calendar = Calendar.current
        let keyed = rows.map { ($0.main.metadata.updatedAt.map { calendar.startOfDay(for: $0) }, $0) }
        let byDay = Dictionary(grouping: keyed, by: { $0.0 })
        var seen: Set<Date?> = []
        let days = keyed.compactMap { row in seen.insert(row.0).inserted ? Optional.some(row.0) : nil }
        return VStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(days, id: \.self) { day in
                        Text(day.map { calendar.isDateInToday($0) ? String(localized: "今天") : calendar.isDateInYesterday($0) ? String(localized: "昨天") : $0.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: AppLanguage.locale)) } ?? String(localized: "时间未知"))
                            .font(Theme.heading).padding(.top, day == days.first ? 0 : 8)
                        ListCard {
                            ForEach(byDay[day] ?? [], id: \.1.main.stableID) { entry in
                                SessionFamilyRow(family: entry.1, timeOnly: day != nil, open: openSession)
                            }
                        }
                    }
                }
            }
            PagingControls(page: $page, hasMore: hasMore, count: rows.count, total: total, pageSize: pageSize)
        }
    }
    private func openSession(_ session: LedgerSession) {
        store.sessionOpenedFromLink = false
        store.selectedSession = session.stableID
    }
    private struct ProjectJump: Equatable { let id: String?; let loaded: Bool }
    private var projectList: some View {
        let nameCounts = Dictionary(grouping: projects, by: \.displayName).mapValues(\.count)
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(projects, id: \.key) { group in
                        let row = ProjectRow(group: group)
                        let name = (nameCounts[group.displayName] ?? 0) > 1 && group.key.hasPrefix("/") ? group.key : row.name
                        let binding = Binding(get: { expanded.contains(row.id) }, set: {
                            if $0 { expanded.insert(row.id) } else { expanded.remove(row.id) }
                        })
                        SessionProjectSection(store: store, row: row, name: name, filter: filter, search: search, sort: sort.sql,
                                              expanded: binding, edit: { editing = row }, open: { session in
                            store.sessionOpenedFromLink = false
                            store.selectedSession = session.stableID
                        }).id(row.id)
                    }
                }
            }
            .task(id: ProjectJump(id: store.selectedProject, loaded: store.selectedProject.map { key in projects.contains { $0.key == key } } ?? false)) {
                if let id = store.selectedProject { expanded.insert(id); proxy.scrollTo(id, anchor: .top) }
            }
        }
    }
    private func load(_ request: Key) async {
        guard let service = store.queryService else { phase = query.phase; return }
        if !request.search.isEmpty { try? await Task.sleep(for: .milliseconds(150)) }
        guard !Task.isCancelled else { return }
        do {
            if store.sessionInterval != nil || request.filter.hidesCodexAutoReview {
                let data = try await service.dashboard(request.filter)
                guard !Task.isCancelled else { return }
                localSummary = (data.totals, data.sessionCount, data.projectCount)
            }
            if request.grouping == .time {
                let result = try await service.sessionFamilies(request.filter, search: request.search, sort: request.sort.sql,
                                                     limit: pageSize + 1, offset: request.page * pageSize, groupByDay: true)
                guard !Task.isCancelled else { return }
                let all = result.families
                total = result.total
                let last = PagingControls.lastPage(total: result.total, pageSize: pageSize)
                if all.isEmpty, page > last { page = last; return }
                hasMore = all.count > pageSize
                rows = Array(all.prefix(pageSize))
                phase = rows.isEmpty ? .empty : .ready
            } else {
                let headers: [LedgerGroup]
                if query.completedReport?.filter == request.filter, let cached = query.dashboard?.projects { headers = cached }
                else { headers = try await service.groups(.project, filter: request.filter) }
                let order = try await service.sessionProjectOrder(request.filter, search: request.search, sort: request.sort.sql)
                guard !Task.isCancelled else { return }
                let indexed = Dictionary(uniqueKeysWithValues: headers.map { ($0.key, $0) })
                projects = order.compactMap { indexed[$0] }
                phase = projects.isEmpty ? .empty : .ready
            }
        } catch { if !Task.isCancelled { phase = .failed } }
    }
}

private struct SessionProjectSection: View {
    let store: DesktopStore
    let row: ProjectRow
    let name: String
    var filter: LedgerFilter
    let search: String
    let sort: LedgerSessionSort
    @Binding var expanded: Bool
    let edit: () -> Void
    let open: (LedgerSession) -> Void
    @State private var information = false
    @State private var actions = false
    private var scopedFilter: LedgerFilter {
        var scoped = filter
        scoped.project = row.id
        return scoped
    }
    var body: some View {
        ListCard {
            HStack(spacing: 8) {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.muted)
                            .rotationEffect(.degrees(expanded ? 90 : 0)).frame(width: 16)
                        Text(name).font(Theme.heading).foregroundStyle(Theme.ink).lineLimit(1).truncationMode(.middle).help(name)
                        Text("\(row.count) 个会话").font(Theme.small).foregroundStyle(Theme.muted).fixedSize()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("sessions.project.header")
                Button { information.toggle() } label: { Image(systemName: "info.circle").foregroundStyle(Theme.muted) }
                    .buttonStyle(.plain).accessibilityLabel("项目信息")
                    .popover(isPresented: $information) { ProjectSummaryPopover(store: store, row: row, filter: scopedFilter) }
                Button { actions.toggle() } label: { Text("项目操作").font(Theme.small).foregroundStyle(Theme.muted).fixedSize() }
                    .buttonStyle(.plain).accessibilityLabel("项目操作").accessibilityIdentifier("sessions.project.actions")
                    .popover(isPresented: $actions, arrowEdge: .bottom) {
                        VStack(alignment: .leading, spacing: 8) {
                            if !row.id.isEmpty {
                                Button("更改归属…") { actions = false; edit() }
                            }
                            Button("只看该项目") { actions = false; store.filter.project = row.id }
                        }.buttonStyle(DashboardButton()).padding(8)
                    }
                Spacer(minLength: 8)
                SessionFigures(updated: row.group.lastActive, totals: row.group.totals)
            }
            .font(Theme.label).padding(.horizontal, 8).padding(.vertical, 7)
            // The rest of the heading opens and closes the project as well.
            .contentShape(Rectangle()).onTapGesture { expanded.toggle() }
            if expanded {
                Rectangle().fill(Theme.border.opacity(0.55)).frame(height: 0.7).padding(.horizontal, 8).padding(.vertical, 3)
                ProjectSessionRows(store: store, filter: scopedFilter, search: search, sort: sort, open: open)
            }
        }
    }
}

private struct ProjectSessionRows: View {
    let store: DesktopStore
    let filter: LedgerFilter
    let search: String
    let sort: LedgerSessionSort
    let open: (LedgerSession) -> Void
    @State private var rows: [SessionFamily] = []
    @State private var page = 0
    @State private var more = false
    @State private var total: Int?
    @State private var phase = QueryPhase.loading
    private let pageSize = 100
    private struct Key: Equatable {
        let filter: LedgerFilter
        let search: String
        let sort: LedgerSessionSort
        let revision: Int
    }
    private struct PageKey: Equatable { let key: Key; let page: Int }
    var body: some View {
        let key = Key(filter: filter, search: search, sort: sort, revision: store.revision)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows, id: \.main.stableID) { family in
                SessionFamilyRow(family: family, open: open)
            }
            Group {
                if phase == .failed { Button("重试") { Task { await load() } } }
                if phase == .loading { ProgressView().controlSize(.small) }
                if more || page > 0 { PagingControls(page: $page, hasMore: more, count: rows.count, total: total, pageSize: pageSize) }
            }.padding(.horizontal, 8).padding(.vertical, 6)
        }.onChange(of: key) { page = 0 }
        .task(id: PageKey(key: key, page: page)) { await load() }
    }
    private func load() async {
        guard let service = store.queryService else { return }
        do {
            let result = try await service.sessionFamilies(filter, search: search, sort: sort, limit: pageSize + 1, offset: page * pageSize)
            guard !Task.isCancelled else { return }
            let items = result.families
            total = result.total
            let last = PagingControls.lastPage(total: result.total, pageSize: pageSize)
            if items.isEmpty && page > last { page = last; return }
            rows = Array(items.prefix(pageSize))
            more = items.count > pageSize
            phase = .ready
        } catch { if !Task.isCancelled { phase = .failed } }
    }
}

struct PagingControls: View {
    @Binding var page: Int
    let hasMore: Bool, count: Int
    var total: Int?
    var pageSize = 1
    @State private var target = ""
    private var pages: Int? { total.map { Self.lastPage(total: $0, pageSize: pageSize) + 1 } }

    static func lastPage(total: Int, pageSize: Int) -> Int { max(0, (total - 1) / max(1, pageSize)) }

    var body: some View {
        HStack(spacing: 6) {
            Group {
                if let total, let pages { Text("第 \(page + 1) / \(pages) 页 · 共 \(total) 项") }
                else { Text("第 \(page+1) 页 · 本页 \(count) 项") }
            }.font(Theme.small).foregroundStyle(Theme.muted)
            Spacer()
            Button { go(0) } label: { Image(systemName: "chevron.left.to.line") }
                .help("首页").accessibilityLabel("首页").disabled(page == 0)
            Button("上一页") { go(page - 1) }.disabled(page == 0)
            if let pages {
                ForEach(Self.slots(page: page, pages: pages), id: \.self) { slot in
                    if slot < 0 {
                        Text(verbatim: "…").font(Theme.small).foregroundStyle(Theme.muted)
                    } else if slot == page {
                        Button { } label: { Text(verbatim: String(slot + 1)).monospacedDigit() }
                            .buttonStyle(.borderedProminent).tint(Theme.accent).allowsHitTesting(false)
                            .accessibilityLabel(String(localized: "第 \(slot + 1) 页"))
                    } else {
                        Button { go(slot) } label: { Text(verbatim: String(slot + 1)).monospacedDigit() }
                            .accessibilityLabel(String(localized: "第 \(slot + 1) 页"))
                    }
                }
            }
            Button(String(localized: "下一页")) { go(page + 1) }.disabled(!hasMore && (pages ?? 0) <= page + 1)
            if let pages {
                Button { go(pages - 1) } label: { Image(systemName: "chevron.right.to.line") }
                    .help("末页").accessibilityLabel("末页").disabled(page >= pages - 1)
                if pages > 1 {
                    TextField("页码", text: $target).textFieldStyle(.roundedBorder).frame(width: 52)
                        .multilineTextAlignment(.center).onSubmit { jump(pages) }
                    Button("跳转") { jump(pages) }.disabled(Int(target.trimmingCharacters(in: .whitespaces)) == nil)
                }
            }
        }.controlSize(.small)
    }

    private func go(_ value: Int) { page = max(0, pages.map { min(value, $0 - 1) } ?? value) }
    private func jump(_ pages: Int) {
        guard let number = Int(target.trimmingCharacters(in: .whitespaces)) else { return }
        go(min(max(number, 1), pages) - 1)
        target = ""
    }
    static func slots(page: Int, pages: Int) -> [Int] {
        guard pages > 7 else { return Array(0..<pages) }
        let low = max(1, min(page - 2, pages - 6)), high = min(pages - 2, max(page + 2, 5))
        return [0] + (low > 1 ? [-1] : []) + Array(low...high) + (high < pages - 2 ? [-2] : []) + [pages - 1]
    }
}

private struct SessionDetail: View {
    @ObservedObject var store: DesktopStore
    let selected: SessionSelection
    let filter: LedgerFilter
    @State private var inspected: MeasurementRow.ID?
    @State private var sort = TableSort<LedgerDetailSortKey>.recent
    @State private var session: LedgerSession?
    @State private var droidReading: DroidSessionReading?
    @State private var performance: SessionPerformance?
    @State private var performanceRevision: Int?
    @State private var rows: [MeasurementRow] = []
    @State private var page = 0
    @State private var hasMore = false
    @State private var total: Int?
    @State private var wantsMessages = true
    @State private var phase = QueryPhase.loading
    private struct Key: Equatable {
        let filter: LedgerFilter
        let page: Int
        let sort: TableSort<LedgerDetailSortKey>
        let rev: Int
    }
    private struct Position: Hashable {
        let page: Int
        let key: LedgerDetailSortKey
        let ascending: Bool
    }
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing) {
            if phase != .ready {
                QueryNotice(phase: phase, noun: String(localized: "会话明细")) { Task { await load() } }
                Spacer()
            } else if let s = session {
                heading(s)
                summary(s)
                let sourceURL = selected.source != .cursor && store.enabled.contains(selected.source) ? store.paths[selected.source] : nil
                HStack {
                    SectionHeading(title: sourceURL != nil && wantsMessages ? String(localized: "整场会话消息") : selected.source == .droid ? String(localized: "用量观测明细") : String(localized: "请求明细"))
                    Spacer()
                    SegmentStrip(options: [true, false], value: Binding(get: { wantsMessages && sourceURL != nil }, set: {
                        wantsMessages = $0
                        inspected = nil
                    }), disabled: { $0 && sourceURL == nil }) {
                        $0 ? String(localized: "消息") : selected.source == .droid ? String(localized: "用量观测") : String(localized: "请求")
                    }
                }
                if let sourceURL, wantsMessages {
                    SessionMessagesView(source: LocalSource(kind: selected.source, url: sourceURL), sessionID: selected.id, hidesCodexAutoReview: filter.hidesCodexAutoReview)
                        .id(sourceURL)
                } else {
                    RequestTable(rows: rows, selected: $inspected, sort: $sort, position: Position(page: page, key: sort.key, ascending: sort.ascending))
                    PagingControls(page: $page, hasMore: hasMore, count: rows.count, total: total, pageSize: 100)
                }
            }
        }
        .onChange(of: filter) { _, _ in
            page = 0
            inspected = nil
        }
        .onChange(of: sort) { page = 0 }
        .task(id: Key(filter: filter, page: page, sort: sort, rev: store.revision)) { await load() }
    }

    private func stamp(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale))
    }

    private func heading(_ s: LedgerSession) -> some View {
        var period = [s.metadata.startedAt, s.metadata.updatedAt].compactMap { $0 }.map(stamp)
        // A session within one day states the date once.
        if let start = s.metadata.startedAt, let end = s.metadata.updatedAt, Calendar.current.isDate(start, inSameDayAs: end) {
            period[1] = end.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: AppLanguage.locale))
        }
        return HStack(alignment: .top, spacing: 12) {
            SourceBrandMark(source: s.metadata.source, size: 36)
            VStack(alignment: .leading, spacing: 5) {
                Text(s.displayTitle).font(Theme.sheetTitle).foregroundStyle(Theme.ink)
                    .lineLimit(2).truncationMode(.tail)
                    .help(s.displayTitle).accessibilityLabel(s.displayTitle)
                Text(([s.metadata.source.label, ShortFormat.model(s.metadata.model), s.projectLabel] + (period.isEmpty ? [] : [period.joined(separator: " — ")]))
                    .joined(separator: "  ·  ")).font(Theme.label).foregroundStyle(Theme.muted)
            }
        }
    }

    @ViewBuilder private func summary(_ s: LedgerSession) -> some View {
        MetricRibbon(items: [
            .init(label: "Token", value: s.totals.tokenText, icon: "waveform", help: s.totals.tokens.formatted(.number.locale(AppLanguage.locale))),
            .init(label: String(localized: "API 等价值"), value: s.totals.costText, icon: "banknote",
                  help: ([s.totals.costText, s.totals.priceComposition] + s.totals.displayMoney.notes).filter { !$0.isEmpty }.joined(separator: "\n")),
            .init(label: String(localized: "缓存命中率"), value: s.totals.cacheHitRate, icon: "scope"),
            .init(label: selected.source == .droid ? String(localized: "用量观测") : String(localized: "请求数"),
                  value: total?.formatted(.number.locale(AppLanguage.locale)) ?? "—", icon: "list.bullet.rectangle"),
            .init(label: String(localized: "输出速度"), value: ShortFormat.speed(performance?.outputPerSecond), icon: "bolt"),
            .init(label: String(localized: "首 token 中位数"), value: ShortFormat.latency(performance?.firstTokenMedianMS), icon: "timer")
        ])
        if !s.totals.priceComposition.isEmpty {
            Text(String(localized: "API 等价值 \(s.totals.priceComposition)")).font(Theme.small).foregroundStyle(Theme.muted)
                .lineLimit(2).help(s.totals.displayMoney.notes.joined(separator: "\n")).padding(.top, -8)
        }
        if selected.source == .droid {
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("会话累计观测").foregroundStyle(Theme.muted)
                        if let credits = s.totals.factoryCredits { Text(credits.formatted(.number.locale(AppLanguage.locale).precision(.significantDigits(1...15))) + " FSC") }
                    }.font(Theme.label)
                    if let reading = droidReading {
                        Text(String(localized: "整场最近累计读数 · \(reading.observedAt.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale)))")).font(Theme.small)
                        Text([(String(localized: "输入"), "inputTokens"), (String(localized: "输出"), "outputTokens"), (String(localized: "推理"), "thinkingTokens"),
                              (String(localized: "缓存读"), "cacheReadTokens"), (String(localized: "缓存写"), "cacheCreationTokens")].map {
                            $0.0 + " " + (reading.counters[$0.1]?.formatted(.number.locale(AppLanguage.locale)) ?? String(localized: "未报告"))
                        }.joined(separator: "  ·  ")).font(Theme.label)
                        let labels = [(String(localized: "配置模型"), reading.configuredModel), (String(localized: "路由模型"), reading.routedModel),
                                      (String(localized: "渠道"), reading.provider), (String(localized: "推理强度"), reading.reasoningEffort)]
                        Text(labels.compactMap { label, value in value.map { label + " " + $0 } }.joined(separator: "  ·  "))
                            .font(Theme.small).foregroundStyle(Theme.muted)
                        if let n = reading.unallocatedDayTokens, n > 0 {
                            Text(String(localized: "时间未分配到具体日期 · \(n.formatted(.number.locale(AppLanguage.locale))) token")).font(Theme.small)
                        }
                        if reading.conflict { Text("累计读数出现冲突，当前展示最近可信读数。").font(Theme.small) }
                    }
                }
            }
        }
    }

    private func load() async {
        guard let service = store.queryService else { return }
        let f = filter
        let revision = store.revision
        do {
            guard let s = try await service.session(source: selected.source, id: selected.id, filter: f) else {
                if !Task.isCancelled { session = nil; phase = .empty }
                return
            }
            let reading = selected.source == .droid ? try await service.droidReading(sessionID: selected.id) : nil
            let timing: SessionPerformance?
            if let performance, performanceRevision == revision { timing = performance }
            else { timing = try await service.sessionPerformance(source: selected.source, id: selected.id) }
            let items = try await service.details(
                source: selected.source, sessionID: selected.id, filter: f, sort: sort.ledger, limit: 101, offset: page * 100)
            let count = try await service.detailCount(source: selected.source, sessionID: selected.id, filter: f)
            guard !Task.isCancelled else { return }
            let last = PagingControls.lastPage(total: count, pageSize: 100)
            if items.isEmpty && page > last { page = last; return }
            total = count
            session = s
            droidReading = reading
            performance = timing
            performanceRevision = revision
            rows = Array(items.prefix(100)).map(MeasurementRow.init)
            hasMore = items.count > 100
            if !rows.contains(where: { $0.id == inspected }) { inspected = nil }
            phase = .ready
        } catch { if !Task.isCancelled { phase = .failed } }
    }
}
