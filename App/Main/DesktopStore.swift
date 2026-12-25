import AppKit
import Combine
import SwiftUI
import TokenDogCore

enum SessionGrouping: String, CaseIterable {
    case time, project
    var title: String {
        self == .time ? String(localized: "按时间") : String(localized: "按项目")
    }
}

enum Page: String, CaseIterable {
    case dashboard, sessions, requests, models, quota
    var title: String {
        switch self {
        case .dashboard: String(localized: "总览")
        case .sessions: String(localized: "会话")
        case .requests: String(localized: "请求分析")
        case .models: String(localized: "模型")
        case .quota: String(localized: "额度")
        }
    }
    var symbol: String {
        switch self {
        case .dashboard: "chart.bar.xaxis"
        case .sessions: "folder"
        case .requests: "list.bullet.rectangle"
        case .models: "cpu"
        case .quota: "gauge.with.dots.needle.50percent"
        }
    }
}

extension NotificationCenter {
    // Foundation can post the midnight notification on a background queue.
    static var calendarChangesOnMain: some Combine.Publisher<Notification, Never> {
        NotificationCenter.default.publisher(for: .NSCalendarDayChanged)
            .merge(with: NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange))
            .receive(on: DispatchQueue.main)
    }
}

struct CursorPreference: Codable {
    let file: URL
    let interval: DateInterval
}

@MainActor final class DesktopStore: ObservableObject {
    @Published var page = Page.dashboard
    @Published var filter = UsageFilter()
    @Published var sessionGrouping = SessionGrouping(rawValue: DemoMode.defaults.string(forKey: "sessions.grouping") ?? "") ?? .time {
        didSet { DemoMode.defaults.set(sessionGrouping.rawValue, forKey: "sessions.grouping") }
    }
    @Published var hidesCodexAutoReview = DemoMode.defaults.bool(forKey: "sessions.hideCodexAutoReview") {
        didSet { DemoMode.defaults.set(hidesCodexAutoReview, forKey: "sessions.hideCodexAutoReview") }
    }
    var sessionOpenedFromLink = false
    @Published var sessionInterval: DateInterval?
    @Published var sessionOrigin: Page?
    @Published var requestPage = 0
    @Published var requestSelection: MeasurementRow.ID?
    @Published var requestSort = TableSort<LedgerDetailSortKey>.recent

    func openSessions(from origin: Page, group: SessionGrouping? = nil, project: String? = nil,
                      interval: DateInterval? = nil, session: SessionSelection? = nil) {
        sessionOpenedFromLink = session != nil
        sessionOrigin = origin
        if let group { sessionGrouping = group }
        selectedProject = project
        sessionInterval = interval
        selectedSession = session
        page = .sessions
    }

    func openSidebar(_ destination: Page) {
        sessionOpenedFromLink = false
        sessionOrigin = nil
        sessionInterval = nil
        selectedSession = nil
        selectedProject = nil
        page = destination
    }
    @Published var selectedProject: String?
    @Published var selectedSession: SessionSelection?
    @Published var error: String?
    @Published var welcome = false
    @Published private(set) var revision = 0
    @Published private(set) var cursorReviewCount = 0
    @Published private(set) var sourceStats: [SourceKind: LedgerSourceStat] = [:]
    @Published private(set) var cursorUserDirectory: URL?
    @Published private(set) var cursorPreference: CursorPreference?
    @Published private(set) var queryService: TokenDogService?
    @Published var hideDockIcon: Bool {
        didSet { DemoMode.defaults.set(hideDockIcon, forKey: "hideDockIcon") }
    }

    @Published var menuBarEnabled: Bool {
        didSet {
            DemoMode.defaults.set(menuBarEnabled, forKey: "menuBarEnabled")
            updateActivityObservation()
            reloadMenuTotals()
        }
    }
    @Published private var savedMenuConfiguration: MenuBarConfiguration
    var menuConfiguration: MenuBarConfiguration {
        get { savedMenuConfiguration }
        set {
            let value = newValue.normalized()
            guard value != savedMenuConfiguration else { return }
            savedMenuConfiguration = value
            value.save(to: DemoMode.defaults)
            updateActivityObservation()
            reloadMenuTotals()
        }
    }
    let menuTotals = MenuStatusTotals()
    @Published var islandEnabled: Bool {
        didSet {
            DemoMode.defaults.set(islandEnabled, forKey: "islandEnabled")
            updateActivityObservation()
            reloadMenuTotals()
        }
    }
    @Published private var savedIslandConfiguration: IslandConfiguration
    var islandConfiguration: IslandConfiguration {
        get { savedIslandConfiguration }
        set {
            let value = newValue.normalized()
            guard value != savedIslandConfiguration else { return }
            savedIslandConfiguration = value
            value.save(to: DemoMode.defaults)
            updateActivityObservation()
            reloadMenuTotals()
        }
    }
    private var surfaceMetrics: [MenuMetricChoice] {
        (menuBarEnabled ? menuConfiguration.metrics : []) + (islandEnabled ? islandConfiguration.metrics : [])
    }
    private var scanService: TokenDogService?
    let query: ViewQueries
    let scans = ScanCoordinator()
    let island = IslandController()
    private var links: Set<AnyCancellable> = []
    private var booted = false
    private(set) var suspended = false
    var isScanning: Bool { scans.busy }
    var activeSource: SourceKind? { scans.active }
    var statuses: [SourceKind:String] { scans.statuses }
    var enabled: Set<SourceKind> { scans.enabled }
    var paths: [SourceKind:URL] { scans.paths }

    init(demonstrationPhase: QueryPhase? = nil) {
        query = ViewQueries(demonstrationPhase: demonstrationPhase)
        let defaults = DemoMode.defaults
        hideDockIcon = defaults.bool(forKey: "hideDockIcon")
        menuBarEnabled = defaults.bool(forKey: "menuBarEnabled")
        savedMenuConfiguration = .load(from: defaults)
        islandEnabled = defaults.bool(forKey: "islandEnabled")
        savedIslandConfiguration = .load(from: defaults) { QuotaCenter.shared.firstTrackedPercentID(at: .now) }
        updateActivityObservation()
        cursorUserDirectory = defaults.string(forKey: "cursorUserDirectory").map { URL(fileURLWithPath: $0) }
        if let data = defaults.data(forKey: "cursorPreference") { cursorPreference = try? JSONDecoder().decode(CursorPreference.self, from: data) }
        scans.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &links)
        query.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &links)
        menuTotals.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &links)
        NotificationCenter.calendarChangesOnMain.sink { [weak self] _ in
            Task { @MainActor in await self?.clockChanged() }
        }.store(in: &links)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                Task { @MainActor in
                    if QuotaCenter.shared.nextRefreshAt.map({ $0 <= .now }) == true { QuotaCenter.shared.refreshAutomatically() }
                    self?.refresh()
                    await self?.clockChanged()
                }
            }.store(in: &links)
    }

    private func updateActivityObservation() {
        var rateSources = Set<SourceKind>()
        for metric in surfaceMetrics {
            guard case let .speed(source) = metric else { continue }
            if let source { rateSources.formUnion(source.toolSources) }
            else { rateSources.formUnion(SourceKind.allCases) }
        }
        scans.observeHarnesses(island: islandEnabled, menuRateSources: rateSources)
    }

    private func reloadMenuTotals() {
        menuTotals.reload(service: queryService, metrics: surfaceMetrics, revision: revision)
        scans.harnessMonitor.reloadCursorOutput(from: queryService)
    }

    /// Stops background work while a required update blocks the app. Ledger writes are transactional.
    func suspend() {
        guard !suspended else { return }
        suspended = true
        scans.stop()
        priceTask?.cancel()
        fxTask?.cancel()
    }

    func resume() async {
        guard suspended else { return }
        suspended = false
        guard queryService != nil else { await bootstrap(); return }
        updateActivityObservation()
        if let scanService { startScanning(scanService) }
        await clockChanged()
    }

    private func startScanning(_ reader: TokenDogService) {
        scans.start(scanner: reader) { [weak self] in try? await self?.reload() }
    }

    func bootstrap() async {
        guard !booted, !suspended else { return }
        booted = true
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil && !DemoMode.isEnabled { return }
        do {
            let demo = DemoMode.isEnabled
            let url = (demo ? DemoMode.folder : URL.applicationSupportDirectory.appending(path: "TokenDog")).appending(path: "usage.sqlite")
            let service = try await Task.detached(priority: .userInitiated) {
                if demo { try DemoMode.populate(at: url) }
                return try TokenDogService(databaseURL: url)
            }.value
            queryService = service
            monthlyRates = try await service.monthlyRates()
            MoneyDisplay.shared.configure(moneyMode, rates: monthlyRates)
            if !demo {
                try await service.setAntigravityProPeriods(AgyBilling.periods(DemoMode.defaults.data(forKey: AgyBilling.key) ?? Data()))
                let aliases = DemoMode.defaults.dictionary(forKey: "projectAliases") as? [String:String] ?? [:]
                try await service.setProjectAliases(aliases)
                do { try await configureCursor() }
                catch {
                    try? await service.configureCursor(userDirectory: nil, preferredCSV: cursorPreference?.file, coverage: cursorPreference?.interval)
                    scans.note(String(localized: "Cursor 工作区索引不可读。其他来源继续工作，请在设置中重新选择目录。"), for: .cursor)
                }
            }
            try await reload()
            if !demo {
                let reader = try await Task.detached { try TokenDogService(databaseURL: url) }.value
                scanService = reader
                if !suspended { startScanning(reader) }
                welcome = scans.needsSetup
            }
        } catch {
            queryService = nil
            booted = false
            query.failedToOpen()
            self.error = switch error as? LedgerOpenIssue {
            case .savedByNewerVersion: String(localized: "本地账本由更新版本的 TokenDog 保存，当前版本无法读取。请更新 TokenDog，账本没有改动。")
            case .backupFailed: String(localized: "升级账本前未能完成备份，账本没有改动。请检查磁盘剩余空间和数据目录权限，然后点击页面中的「重试」。")
            case nil: String(localized: "无法准备本地账本。请检查应用支持目录的访问权限，然后点击页面中的「重试」。")
            }
        }
    }

    func reload() async throws {
        guard let service = queryService else { return }
        await query.reload(service: service, filter: filter)
        await query.reloadCompact(service: service)
        cursorReviewCount = try await service.cursorReviewCount()
        sourceStats = Dictionary(uniqueKeysWithValues: try await service.sourceStats().map { ($0.source, $0) })
        if !DemoMode.isEnabled {
            let root = paths[.codex]
            QuotaCenter.shared.activateCodexRoot(root)
            if let root {
                let packet = try await service.codexLatestQuota(sourceRoot: root)
                if paths[.codex] == root { QuotaCenter.shared.updateLocalPacket(packet) }
            }
        }
        updateCatalogs()
        revision += 1
        reloadMenuTotals()
    }
    func useDemonstrationService(_ service: TokenDogService) async throws {
        guard DemoMode.isEnabled || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil else { return }
        monthlyRates = try await service.monthlyRates()
        MoneyDisplay.shared.configure(moneyMode, rates: monthlyRates)
        queryService = service; booted = true
        try await reload()
    }
    func updateReport() async {
        guard let service = queryService else { return }
        await query.reload(service: service, filter: filter)
    }
    func retryReport() async {
        if queryService == nil { await bootstrap() }
        else { await updateReport() }
    }
    func refresh(_ only: [SourceKind]? = nil) { scans.refresh(only) }
    func clockChanged() async {
        do { try await reload() }
        catch { self.error = String(localized: "时间范围已变化，但账本暂时不可读。请重试。") }
    }
    func enable(_ kind: SourceKind, _ value: Bool) { scans.enable(kind, value) }
    func setLocation(_ kind: SourceKind, url: URL) {
        scans.setLocation(kind, url)
        if kind == .codex, !DemoMode.isEnabled {
            QuotaCenter.shared.activateCodexRoot(paths[.codex])
            Task { await clockChanged() }
        }
    }
    func cancel() { scans.cancel() }
    func clear(_ kind: SourceKind) async {
        guard !isScanning, !DemoMode.isEnabled, let service = queryService else { return }
        do {
            try await service.clear(source: kind)
            scans.cleared(kind)
            if kind == .codex {
                QuotaCenter.shared.includeCodexHistory([], sourceRoot: paths[.codex])
                QuotaCenter.shared.updateLocalCodex([])
            }
            if kind == .cursor { cursorPreference = nil; DemoMode.defaults.removeObject(forKey: "cursorPreference"); try await configureCursor() }
            try await reload()
        } catch { self.error = String(localized: "未能清除该来源。请结束当前扫描后重试。") }
    }
    func pendingCursorRows(page: Int, limit: Int) async throws -> CursorReviewPage {
        guard let service = queryService else { throw ImportError.noSource }
        return try await CursorReviewPage.read(service, page: page, limit: limit)
    }
    private func configureCursor() async throws {
        try await queryService?.configureCursor(userDirectory: cursorUserDirectory, preferredCSV: cursorPreference?.file, coverage: cursorPreference?.interval)
    }
    func setCursorUserDirectory(_ url: URL?) async {
        guard !DemoMode.isEnabled else { return }
        let old = cursorUserDirectory
        cursorUserDirectory = url
        do { try await configureCursor(); DemoMode.defaults.set(url?.path, forKey: "cursorUserDirectory"); try await reload() }
        catch { cursorUserDirectory = old; self.error = String(localized: "无法读取工作区索引。请重新选择 Cursor 的 User 目录。") }
    }
    func saveCursorPreference(_ rule: CursorPreference?) async throws {
        guard !DemoMode.isEnabled, let service = queryService else { throw ImportError.unreadable }
        if let rule {
            let result = try await service.refresh(LocalSource(kind: .cursor, url: rule.file))
            guard result.filesFailed == 0, result.filesRead + result.filesSkipped > 0 else { throw ImportError.incompatibleFormat }
        }
        let old = cursorPreference; cursorPreference = rule
        do { try await configureCursor() } catch { cursorPreference = old; throw error }
        DemoMode.defaults.set(try rule.map { try JSONEncoder().encode($0) }, forKey: "cursorPreference")
        try await reload()
    }
    func renameProject(_ old: String, to name: String?) async {
        guard old != String(localized: "未归属"), let service = queryService else { return }
        let target = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard target == nil || (target != "" && target != String(localized: "未归属")) else { error = String(localized: "请输入有效的项目名。"); return }
        var aliases = DemoMode.defaults.dictionary(forKey: "projectAliases") as? [String:String] ?? [:]
        let selection = Self.editAliases(&aliases, project: old, name: target)
        do {
            try await service.setProjectAliases(aliases)
            DemoMode.defaults.set(aliases, forKey: "projectAliases")
            if filter.project == old { filter.project = selection }
            selectedProject = selection
            try await reload()
        } catch { self.error = String(localized: "未能更改归属。请重试。") }
    }
    static func editAliases(_ aliases: inout [String:String], project: String, name: String?) -> String? {
        let originals: [String]
        if project.hasPrefix("alias:") {
            let previous = String(project.dropFirst(6))
            originals = aliases.filter { $0.value == previous }.keys.sorted()
        } else { originals = [project] }
        for key in originals { aliases[key] = name }
        return name.map { "alias:" + $0 } ?? (originals.count == 1 ? originals.first : nil)
    }
    @Published var automaticPrices = DemoMode.defaults.bool(forKey: "prices.automatic") {
        didSet {
            DemoMode.defaults.set(automaticPrices, forKey: "prices.automatic")
            if automaticPrices { updateCatalogs() } else { priceTask?.cancel() }
        }
    }
    @Published var readsRates = (DemoMode.defaults.object(forKey: "rates.enabled") as? Bool) ?? true {
        didSet {
            DemoMode.defaults.set(readsRates, forKey: "rates.enabled")
            if readsRates { fxAttempt = nil; updateCatalogs() } else { fxTask?.cancel() }
        }
    }
    @Published var moneyMode = MoneyMode(rawValue: DemoMode.defaults.string(forKey: "money.mode") ?? "") ?? .automatic {
        didSet {
            DemoMode.defaults.set(moneyMode.rawValue, forKey: "money.mode")
            MoneyDisplay.shared.configure(moneyMode, rates: monthlyRates)
        }
    }
    @Published private(set) var monthlyRates: [MonthlyRate] = []
    @Published private(set) var priceUpdateStatus = DemoMode.defaults.string(forKey: "prices.status") ?? ""
    @Published private(set) var fxStatus = DemoMode.defaults.string(forKey: "rates.status") ?? ""
    private var fxAttempt: String?
    private var fxTask: Task<Void,Never>?
    private var priceTask: Task<Void,Never>?
    private var priceCheck: Date?

    func publicPriceTargets() async throws -> Set<String> {
        try await queryService?.publicPriceTargets().all ?? []
    }

    /// Daily, every recorded model a public rate can value is refreshed from OpenRouter. Between those runs,
    /// a model that newly lacks a rate is looked up once, at most one check a minute.
    private func updatePublicPrices(_ service: TokenDogService, today: Date) {
        guard automaticPrices, priceTask == nil else { return }
        let daily = DemoMode.defaults.object(forKey: "prices.attempt") as? Date != today
        guard daily || (priceCheck ?? .distantPast) < .now.addingTimeInterval(-60) else { return }
        priceCheck = .now
        priceTask = Task {
            defer { priceTask = nil }
            guard let targets = try? await service.publicPriceTargets() else { return }
            let checked = Set(DemoMode.defaults.stringArray(forKey: "prices.lookedUp") ?? [])
            let models = daily ? targets.all : targets.unpriced.subtracting(checked)
            if daily { DemoMode.defaults.set(today, forKey: "prices.attempt") }
            guard !models.isEmpty else { return }
            let stamp = Date.now.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale))
            do {
                let preview = try await PriceBook.preview(source: .openRouter, effectiveFrom: today, models: models)
                try Task.checkCancellation()
                try PriceBook.apply(preview)
                DemoMode.defaults.set(checked.union(targets.unpriced).sorted(), forKey: "prices.lookedUp")
                if !preview.changes.isEmpty { await reprice() }
                guard daily || !preview.changes.isEmpty else { return }
                priceUpdateStatus = stamp + " · " + (daily ? String(localized: "更新完成") : String(localized: "已为新模型补充 \(preview.changes.count) 项价目"))
            } catch is CancellationError { return }
            catch {
                priceCheck = .now.addingTimeInterval(3600)
                priceUpdateStatus = stamp + " · " + PriceFeed.openRouter.rawValue + " · " + PriceUpdateView.previewError(error)
            }
            DemoMode.defaults.set(priceUpdateStatus, forKey: "prices.status")
        }
    }

    private func updateCatalogs() {
        guard let service = queryService, !DemoMode.isEnabled, !suspended,
              ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let today = Calendar.current.startOfDay(for: .now)
        updatePublicPrices(service, today: today)
        let earliest = sourceStats.values.compactMap(\.first).min() ?? today
        let attempt = ExchangeRates.month(earliest) + "/" + String(today.timeIntervalSince1970)
        if readsRates, fxTask == nil, fxAttempt != attempt {
            fxAttempt = attempt
            fxTask = Task {
                defer { fxTask = nil }
                do {
                    monthlyRates = try await service.updateRates(earliest: earliest)
                    MoneyDisplay.shared.configure(moneyMode, rates: monthlyRates)
                    fxStatus = ""
                } catch {
                    if !Task.isCancelled { fxStatus = Date.now.formatted(Date.FormatStyle(date: .numeric, time: .shortened, locale: AppLanguage.locale)) + " · " + error.localizedDescription }
                }
                DemoMode.defaults.set(fxStatus, forKey: "rates.status")
            }
        }
    }

    @Published private(set) var repricing = false
    @Published private(set) var repricingFraction: Double?

    func reprice(all: Bool = false) async {
        repricing = true
        repricingFraction = nil
        defer { repricing = false }
        do {
            if all { try await queryService?.reprice() }
            else {
                try await queryService?.repriceChanged { [weak self] done, total in
                    Task { @MainActor in self?.repricingFraction = total > 0 ? Double(done) / Double(total) : 1 }
                }
            }
            try await reload()
        }
        catch { self.error = String(localized: "价目已保存，本地估值未完成重算。请在价目设置中重试。") }
    }
}
