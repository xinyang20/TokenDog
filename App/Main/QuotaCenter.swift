import SwiftUI
import Security
import LocalAuthentication
import TokenDogCore

private enum LegacyCredentialMigration: Error { case required }

struct Login: Codable, Sendable, Equatable {
    let key: String
    let organization: String
}

struct QuotaProblem: Equatable {
    let label: String
    let action: String
    init(_ label: String, _ action: String) {
        self.label = label
        self.action = action
    }

    init(_ error: Error) {
        if error as? CredentialRecoveryError == .cannotDecrypt {
            (label, action) = (String(localized: "凭据库无法解密"), String(localized: "打开「管理连接」重置本机凭据库，然后重新填写凭据。"))
        } else if error is LegacyCredentialMigration {
            (label, action) = (String(localized: "凭据待迁移"), String(localized: "点「立即刷新」一次，将旧凭据转入本机加密数据库。"))
        } else if let failure = error as? QuotaFailure {
            switch failure {
            case .credential: (label, action) = (String(localized: "凭据失效"), String(localized: "请打开「管理连接」重新填写凭据，再刷新。"))
            case .forbidden: (label, action) = (String(localized: "未授权"), String(localized: "服务未授权当前账户读取用量。请核对账户权限，再重新连接。"))
            case .organization: (label, action) = (String(localized: "组织不匹配"), String(localized: "请从所选 Devin 组织的用量页核对内部组织 ID，再重新连接。"))
            case .noPlan: (label, action) = (String(localized: "无订阅"), String(localized: "请在服务商页面确认此账户的套餐，再重新连接。"))
            case .invalidFormat: (label, action) = (String(localized: "接口改版"), String(localized: "返回字段与当前版本不兼容，请检查客户端更新或稍后重试。"))
            case .unavailable: (label, action) = (String(localized: "未提供额度"), String(localized: "服务未返回可用字段。请在官方用量页核对后重试。"))
            case .rateLimited(let until):
                label = String(localized: "请求受限")
                action = until.map { String(localized: "请在 \($0.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: AppLanguage.locale))) 后刷新。") } ?? String(localized: "请稍后刷新。")
            case .badStatus(let code): (label, action) = (String(localized: "服务异常"), String(localized: "服务返回 HTTP \(code)。请稍后重试。"))
            }
        } else if error is URLError {
            (label, action) = (String(localized: "网络不可用"), String(localized: "请检查网络连接，然后点击「立即刷新」。"))
        } else if (error as NSError).domain == NSOSStatusErrorDomain {
            if (error as NSError).code == Int(errSecInteractionNotAllowed) {
                (label, action) = (String(localized: "钥匙串需要授权"), String(localized: "解锁钥匙串后，点「立即刷新」以允许本次读取。"))
            } else {
                (label, action) = (String(localized: "钥匙串不可读"), String(localized: "请解锁钥匙串并允许 TokenDog 读取此凭据，再重试。"))
            }
        } else {
            (label, action) = (String(localized: "快照不可用"), String(localized: "未能读取或保存本次快照。请检查本机存储空间和数据目录权限，再刷新。"))
        }
    }
}

@QuotaKeychain final class QuotaVault {
    static let shared = QuotaVault()
    private nonisolated static func query(_ provider: QuotaProvider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "TokenDog.quota",
         kSecAttrAccount as String: provider.rawValue]
    }

    private let database = CredentialDatabase(directory: URL.applicationSupportDirectory.appending(path: "TokenDog/Credentials"))

    func save(_ login: Login, for provider: QuotaProvider, replacingLegacy: Bool) throws {
        try database.store(JSONEncoder().encode(login), for: provider, removeLegacyAfterSave: replacingLegacy && provider != .factory)
    }

    nonisolated static func readQuery(_ provider: QuotaProvider, allowCredentialPrompt: Bool) -> [String: Any] {
        var selector = query(provider)
        selector[kSecReturnData as String] = true
        let context = LAContext()
        context.interactionNotAllowed = !allowCredentialPrompt
        selector[kSecUseAuthenticationContext as String] = context
        return selector
    }

    nonisolated static func legacyPresenceQuery(_ provider: QuotaProvider) -> [String: Any] {
        var selector = readQuery(provider, allowCredentialPrompt: false)
        selector.removeValue(forKey: kSecReturnData as String)
        selector[kSecReturnAttributes as String] = true
        selector[kSecMatchLimit as String] = kSecMatchLimitOne
        return selector
    }

    func resetUnreadable() throws -> URL { try database.resetUnreadable() }

    func load(_ provider: QuotaProvider, allowCredentialPrompt: Bool) throws -> Login {
        if let data = try database.read(provider) {
            let login = try JSONDecoder().decode(Login.self, from: data)
            if allowCredentialPrompt, try database.needsLegacyCleanup(provider) {
                try removeLegacy(provider)
                try database.markLegacyRemoved(provider)
            }
            return login
        }
        guard provider != .factory else { throw QuotaFailure.credential }
        guard allowCredentialPrompt else {
            let attributes = Self.legacyPresenceQuery(provider)
            let status = try QuotaKeychain.withInteraction(allowed: false) {
                SecItemCopyMatching(attributes as CFDictionary, nil)
            }
            switch status {
            case errSecSuccess: throw LegacyCredentialMigration.required
            case errSecItemNotFound: throw QuotaFailure.credential
            default: throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
            }
        }
        let selector = Self.readQuery(provider, allowCredentialPrompt: true)
        var result: CFTypeRef?
        let status = try QuotaKeychain.withInteraction(allowed: allowCredentialPrompt) {
            SecItemCopyMatching(selector as CFDictionary, &result)
        }
        if status == errSecItemNotFound { throw QuotaFailure.credential }
        guard status == errSecSuccess, let data = result as? Data else { throw NSError(domain:NSOSStatusErrorDomain,code:Int(status)) }
        let login = try JSONDecoder().decode(Login.self, from: data)
        try save(login, for: provider, replacingLegacy: true)
        guard let copy = try database.read(provider), try JSONDecoder().decode(Login.self, from: copy) == login else { throw CocoaError(.fileWriteUnknown) }
        try removeLegacy(provider)
        try database.markLegacyRemoved(provider)
        return login
    }

    func removeRetired(_ provider: String) throws { try database.removeRetired(provider) }

    func remove(_ provider: QuotaProvider) throws {
        try removeLegacy(provider)
        try database.remove(provider)
    }

    private func removeLegacy(_ provider: QuotaProvider) throws {
        guard provider != .factory else { return }
        let status = SecItemDelete(Self.query(provider) as CFDictionary)
        guard [errSecSuccess, errSecItemNotFound].contains(status) else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}

@MainActor
final class QuotaCenter: ObservableObject {
    static let providerKeys = desktopKeys + QuotaProvider.allCases.map(\.rawValue)
    static let desktopKeys = ["codex", "cursor", "claude", "antigravity", "googleCredits"]
    /// Automatic sources that read another client's login stay off until the user enables them.
    nonisolated static let optInDesktopKeys: Set<String> = ["claude", "antigravity", "googleCredits"]
    private let visibilityDefaults: UserDefaults?
    @Published var showsWindowUsage: Bool {
        didSet { visibilityDefaults?.set(showsWindowUsage, forKey: "quota.showsWindowUsage") }
    }
    @Published private(set) var cardOrder: [String] {
        didSet { visibilityDefaults?.set(cardOrder, forKey: "quota.cardOrder") }
    }
    @Published private(set) var trackedMenuQuotas: [MenuQuotaID]? {
        didSet {
            if let trackedMenuQuotas {
                visibilityDefaults?.set(try? JSONEncoder().encode(trackedMenuQuotas), forKey: "quota.menuTracked")
            } else { visibilityDefaults?.removeObject(forKey: "quota.menuTracked") }
        }
    }

    func moveCard(_ source: String, onto target: String) -> Bool {
        guard source != target, let from = cardOrder.firstIndex(of: source),
              let to = cardOrder.firstIndex(of: target) else { return false }
        var result = cardOrder
        result.insert(result.remove(at: from), at: to)
        cardOrder = result
        return true
    }

    func setTrackedMenuQuotas(_ ids: [MenuQuotaID]?) {
        trackedMenuQuotas = ids.map { ids in
            var seen = Set<MenuQuotaID>()
            return Array(ids.filter { seen.insert($0).inserted }.prefix(3))
        }
    }

    @Published private(set) var hiddenQuotaItems: Set<String> {
        didSet { visibilityDefaults?.set(hiddenQuotaItems.sorted(), forKey: "quota.hiddenItems") }
    }

    func isVisible(_ provider: String, line: String? = nil) -> Bool {
        !hiddenQuotaItems.contains(visibilityKey(provider, line))
    }

    func setVisible(_ visible: Bool, provider: String, line: String? = nil) {
        let key = visibilityKey(provider, line)
        if visible { hiddenQuotaItems.remove(key) } else { hiddenQuotaItems.insert(key) }
    }

    private func visibilityKey(_ provider: String, _ line: String?) -> String {
        line.map { provider + "/" + $0 } ?? provider
    }
    static let shared = QuotaCenter(demoState: DemoMode.isEnabled ? DemoMode.state :
        (ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ? .empty : nil))
    let demoState: DemoMode.State?
    @Published private(set) var snapshots: [String: QuotaSnapshot] = [:]
    @Published private(set) var localCodex: CodexLocalQuotaSnapshot?
    @Published private(set) var liveCodex: CodexLiveQuotaResult?
    @Published private(set) var creditHistory = CodexCreditHistory()
    @Published private(set) var creditHistoryFailed = false
    private(set) var creditRevision = 0
    private var creditTask: Task<Void, Never>?

    func waitForCreditHistory() async { await creditTask?.value }

    private func updateCredits(_ reading: CodexLiveQuotaResult?) {
        guard usesDiskHistory else { return }
        let root = codexLiveScope
        let previous = creditTask
        let archive = historyArchive
        creditTask = Task { [weak self] in
            await previous?.value
            do {
                let history = try await archive.creditHistory(root: root, reading: reading)
                guard let self, self.codexLiveScope == root,
                      self.liveCodex?.snapshot.observedAt == reading?.snapshot.observedAt else { return }
                if self.creditHistory.exclusions != history.exclusions { self.creditRevision += 1 }
                self.creditHistory = history
                self.creditHistoryFailed = false
            } catch {
                guard let self, self.codexLiveScope == root else { return }
                self.creditHistoryFailed = true
            }
        }
    }
    @Published private(set) var cursorReading: CursorQuotaReading?
    private var cursorScopeConfirmed = false
    @Published private(set) var vaultNeedsReset = false
    @Published var showsManualCursor = false
    @Published private(set) var desktopProblems: [String: QuotaProblem] = [:]
    @Published private(set) var desktopRefreshing: Set<String> = []
    @Published private(set) var desktopEnabled: Set<String> = Set(QuotaCenter.desktopKeys).subtracting(QuotaCenter.optInDesktopKeys)
    private var desktopTasks: [String: Task<Void, Never>] = [:]
    private var desktopRetryAfter: [String: Date] = [:]
    private var agySignInRequired = Set<String>()
    private var desktopGenerations: [String: UUID] = [:]
    private let cursorClient = CursorQuotaClient()
    private let claudeClient = ClaudeQuotaClient()
    /// The displayed Claude reading is Claude Code's own cached response rather than a fresh request.
    @Published private(set) var claudeFromCache = false {
        didSet { if demoState == nil { defaults.set(claudeFromCache, forKey: "quota.claude.fromCache") } }
    }
    private var codexLiveScope = UUID().uuidString
    var codexWindows: [CodexQuotaWindow] { liveCodex?.windows ?? localCodex?.windows ?? [] }
    @Published private(set) var windowHistory: [SubscriptionWindowRecord] = []
    /// Readings behind each displayed forecast; a nil history means the archive could not be read.
    @Published private(set) var forecastHistories: [String: (sample: SubscriptionWindowSample, history: ForecastHistory?)] = [:]
    @Published private(set) var historyError: String?
    @Published private(set) var historyLoading = false
    @Published var pinned: String {
        didSet { if demoState == nil { defaults.set(pinned, forKey: "quota.pinned") } }
    }
    @Published private(set) var status: [QuotaProvider: String] = [:]
    @Published private(set) var problems: [QuotaProvider: QuotaProblem] = [:]
    @Published private(set) var lapsed: Set<QuotaProvider> = []
    private enum MenuReadFailure: Equatable {
        case stale(scope: String)
        case invalid(scope: String)
    }
    private var menuReadFailures: [QuotaProvider: MenuReadFailure] = [:]
    @Published private(set) var enabled: Set<QuotaProvider> = []
    @Published var minutes: Int {
        didSet { if demoState == nil { defaults.set(minutes, forKey: "quota.interval"); schedule() } }
    }
    private let defaults: UserDefaults
    private var tasks: [QuotaProvider: Task<Void, Never>] = [:]
    private var generations: [QuotaProvider: UUID] = [:]
    private var retryAfter: [QuotaProvider: Date] = [:]
    @Published private(set) var subscriptionTerms: [SubscriptionTerm] = []
    @Published private(set) var agyProjection: URL?
    @Published private(set) var linkedAgyProfile: String?
    private var prefersManualFactory = false
    private var scopes: [String: String]
    @Published private(set) var lastRefreshAttempt: Date?
    private var lastProviderAttempt: [String: Date] = [:]
    private var lastGlobalTick: Date?
    private var automaticBatchTime: Date?
    private var timer: Task<Void, Never>?
    @Published private(set) var nextRefreshAt: Date?
    private var resetTask: Task<Void, Never>?
    private var started = false
    private let folder: URL
    private let usesDiskHistory: Bool
    private lazy var historyArchive = SubscriptionWindowArchive(directory:folder)
    private var historyTask: Task<Void,Never>?
    private var historyDirty = false
    private var historyRequested = false
    private var pendingHistory: [SubscriptionWindowSample] = []
    private var demoHistory: [SubscriptionWindowSample] = []
    private var manualScopes: [String:String] = [:]
    private var lastImportedCodex: [CodexQuotaWindow] = []
    private var legacyRPCScope: String?
    private var archivedRecords: [SubscriptionWindowRecord] = []
    private var activeCodexRoot: String?
    private var activeCodexScope: String?

    init(demoState: DemoMode.State? = nil, historyDirectory: URL? = nil, visibilityDefaults: UserDefaults? = nil,
         accountDefaults: UserDefaults = .standard) {
        self.demoState = demoState
        self.defaults = accountDefaults
        let displayStore = visibilityDefaults ?? (demoState == nil ? .standard : nil)
        self.visibilityDefaults = displayStore
        showsWindowUsage = displayStore?.object(forKey: "quota.showsWindowUsage") as? Bool ?? true
        var seen = Set<String>()
        let savedOrder = displayStore?.stringArray(forKey: "quota.cardOrder") ?? []
        cardOrder = (savedOrder + Self.providerKeys).filter { Self.providerKeys.contains($0) && seen.insert($0).inserted }
        trackedMenuQuotas = displayStore?.data(forKey: "quota.menuTracked").flatMap {
            try? JSONDecoder().decode([MenuQuotaID].self, from: $0)
        }
        hiddenQuotaItems = Set(displayStore?.stringArray(forKey: "quota.hiddenItems") ?? [])
        self.folder = historyDirectory ?? URL.applicationSupportDirectory.appending(path: "TokenDog/quotas")
        self.usesDiskHistory = demoState == nil || historyDirectory != nil
        if let demoState {
            pinned = ""; minutes = 5; scopes = [:]
            if demoState == .ready {
                let now = Date.now
                snapshots["go"] = .init(observedAt: now.addingTimeInterval(-150), metrics: [
                    QuotaMetric("5 小时", 37, "%", now.addingTimeInterval(11520)), QuotaMetric("每周", 78, "%", now.addingTimeInterval(192000))], plan: "Go")
                snapshots["cursor"] = .init(observedAt: now.addingTimeInterval(-600), metrics: [QuotaMetric("共享周池", 52, "%", now.addingTimeInterval(242000)), QuotaMetric("预付余额", 12.5, "USD")], plan: "The X Subscription")
                let glmRead = now.addingTimeInterval(-4300), glmReset = now.addingTimeInterval(2900)
                let glmWindow = SubscriptionWindowSample(plan: .glmDomestic, pool: .plan, scope: "demo",
                    windowKey: "fiveHours", label: "5 小时", cycle: .fiveHours, observedAt: glmRead,
                    resetsAt: glmReset, durationMinutes: 300, percentUsed: 94, cap: 500, used: 470, unit: String(localized: "积分"))
                snapshots["glmCN"] = .init(observedAt: glmRead, metrics: [QuotaMetric("5 小时", 94, "%", glmReset)],
                                           plan: "Coding Plan", windowSamples: [glmWindow])
                let factory = Data(#"{"usesTokenRateLimitsBilling":true,"limits":{"standard":{"fiveHour":{"usedPercent":18,"secondsRemaining":7200},"weekly":{"usedPercent":31,"secondsRemaining":345600}},"core":{"monthly":{"usedPercent":0,"secondsRemaining":1728000}}},"extraUsageBalanceCents":250}"#.utf8)
                snapshots["factory"] = try? QuotaDecoder.decode(factory, for: .factory, at: now)
                enabled = [.go, .glmCN, .factory]
                demoHistory = snapshots.flatMap { key,snap in SubscriptionWindowSample.sourceSamples(snap,provider:key,scope:"demo") }
                let current = demoHistory
                for sample in current {
                    guard let end = sample.resetsAt else { continue }
                    let minutes = sample.durationMinutes ?? (sample.cycle == .weekly ? 10080 : sample.cycle == .monthly ? 43200 : 300)
                    if let percent = sample.percentUsed {
                        for step in 1...6 {
                            let at = sample.observedAt.addingTimeInterval(-Double(step * 600))
                            guard at >= end.addingTimeInterval(-Double(minutes * 60)) else { continue }
                            demoHistory.append(.init(plan: sample.plan, pool: sample.pool, scope: sample.scope,
                                windowKey: sample.windowKey, label: sample.label, cycle: sample.cycle, observedAt: at,
                                resetsAt: end, durationMinutes: minutes, percentUsed: max(0, percent - Double(step)), origin: sample.origin))
                        }
                    }
                    for offset in 1...14 {
                        let delta = Double(-offset * minutes * 60)
                        demoHistory.append(.init(plan: sample.plan, pool: sample.pool, scope: sample.scope,
                            windowKey: sample.windowKey, label: sample.label, cycle: sample.cycle,
                            observedAt: sample.observedAt.addingTimeInterval(delta), resetsAt: end.addingTimeInterval(delta),
                            durationMinutes: minutes, percentUsed: Double(20 + offset * 4), origin: sample.origin))
                    }
                }
                archivedRecords = SubscriptionWindowRecord.group(demoHistory)
                windowHistory = archivedRecords
                subscriptionTerms = SubscriptionTerm.demo(now: now)
            }
            return
        }
        agyProjection = defaults.url(forKey: "quota.agyProjection")
        linkedAgyProfile = defaults.string(forKey: "quota.linkedAgyProfile")
        prefersManualFactory = defaults.bool(forKey: "quota.factory.preferManual")
        pinned = defaults.string(forKey: "quota.pinned") ?? ""
        lastProviderAttempt = defaults.dictionary(forKey: "quota.lastAttempts") as? [String: Date] ?? [:]
        lastRefreshAttempt = lastProviderAttempt.values.max()
        lastGlobalTick = defaults.object(forKey: "quota.globalTick") as? Date
        minutes = defaults.object(forKey: "quota.interval") as? Int ?? 5
        scopes = defaults.dictionary(forKey: "quota.scopes") as? [String: String] ?? [:]
        retireGeminiApps()
        desktopEnabled.subtract(defaults.stringArray(forKey: "quota.disabledDesktopSources") ?? [])
        desktopEnabled.formUnion(Set(defaults.stringArray(forKey: "quota.enabledDesktopSources") ?? []).intersection(Self.optInDesktopKeys))
        claudeFromCache = defaults.bool(forKey: "quota.claude.fromCache")
        manualScopes = defaults.dictionary(forKey:"quota.manualWindowScopes") as? [String:String] ?? [:]
        enabled = Set(QuotaProvider.allCases.filter { accountDefaults.bool(forKey: "quota.enabled." + $0.rawValue) })
        lapsed = Set((defaults.stringArray(forKey: "quota.lapsed") ?? []).compactMap(QuotaProvider.init(rawValue:)))
        // Google subscriptions moved from the credits card to the Antigravity card.
        subscriptionTerms = (defaults.data(forKey: Self.subscriptionTermsKey)
            .flatMap { try? JSONDecoder().decode(SubscriptionTermDocument.self, from: $0).terms } ?? []).map { term in
                var term = term
                if term.binding.card == "googleCredits" { term.binding.card = "antigravity" }
                return term
            }
        for (key, scope) in scopes {
            if key == "codex.rpc" { continue }
            if key == "cursor.auto", lastProviderAttempt["cursor"] != nil { continue }
            let url = folder.appending(path: scope + ".json")
            guard let data = try? Data(contentsOf: url), let snap = try? JSONDecoder().decode(QuotaSnapshot.self, from: data) else { continue }
            if key == "cursor.auto" {
                // Migrate only the request timing. The desktop login still confirms the current account.
                lastProviderAttempt["cursor"] = snap.observedAt
            } else { snapshots[key] = snap }
        }
    }

    var summary: String {
        guard let first = favorites.first else { return String(localized: "尚无额度快照") }
        return first.label + " · " + first.value
    }

    func updateLocalCodex(_ windows: [CodexQuotaWindow]) {
        localCodex = windows.map(\.observedAt).max().map { .init(observedAt: $0, windows: windows) }
    }
    func updateLocalPacket(_ packet: CodexLocalQuotaSnapshot?) {
        guard localCodex != packet else { return }
        localCodex = packet
        scheduleResetDisplay()
    }

    func activateCodexRoot(_ sourceRoot:URL?) {
        let selected = sourceRoot?.standardizedFileURL.path
        guard selected != activeCodexRoot else { return }
        activeCodexRoot = selected
        activeCodexScope = selected.map { "codex-root:" + manualScope("codex-local:" + $0) }
        cancelDesktop("codex")
        localCodex = nil
        liveCodex = nil
        legacyRPCScope = selected.flatMap { manualScopes["codex-rpc:" + $0] }.map { "rpc-unverified:" + $0 }
        codexLiveScope = activeCodexScope ?? UUID().uuidString
        creditRevision += 1
        creditHistory = .init()
        creditHistoryFailed = false
        if selected != nil { updateCredits(nil) }
        lastImportedCodex = []
        publishHistory()
        if historyRequested { queueHistory([]) }
        if started { refreshAutomatically() }
    }

    func includeCodexHistory(_ windows:[CodexQuotaWindow],sourceRoot:URL?) {
        guard let root = sourceRoot?.standardizedFileURL.path, activeCodexRoot == root,
              windows != lastImportedCodex else { return }
        lastImportedCodex = windows
        queueHistory([])
    }

    /// Loading the history is opt-in at the owning view. App startup never reads whole JSONL histories.
    func prepareWindowHistory() async {
        guard usesDiskHistory else { return }
        let scopes = visibleScopes.union([legacyRPCScope].compactMap { $0 })
        // loadWindowHistory retries and reports the error if preparation failed.
        try? await historyArchive.prepareHistory(scopes: scopes)
    }

    func loadWindowHistory() {
        historyRequested = true
        queueHistory([])
    }

    private func manualScope(_ id:String) -> String {
        if let old = manualScopes[id] { return old }
        let scope = UUID().uuidString
        selectManualScope(scope, for:id)
        return scope
    }

    private func selectManualScope(_ scope:String, for id:String) {
        manualScopes[id] = scope
        if demoState == nil { defaults.set(manualScopes,forKey:"quota.manualWindowScopes") }
    }

    private var visibleScopes: Set<String> {
        var visible = Set(scopes.filter { $0.key != "cursor.auto" }.values)
            .union(manualScopes.filter { !$0.key.hasPrefix("codex-local:") && !$0.key.hasPrefix("codex-rpc:") }.values)
        if activeCodexRoot != nil || liveCodex != nil { visible.insert(codexLiveScope) }
        if cursorScopeConfirmed, let scope = cursorReading?.scope { visible.insert(scope) }
        if demoState != nil { visible.insert("demo") }
        if let agyHistoryScope { visible.insert(agyHistoryScope) }
        return visible
    }

    private func publishHistory() {
        let selected = visibleScopes
        windowHistory = archivedRecords.filter { selected.contains($0.scope) }
    }

    private func queueHistory(_ samples:[SubscriptionWindowSample]) {
        let selected = visibleScopes
        if !usesDiskHistory {
            demoHistory += samples
            archivedRecords = SubscriptionWindowRecord.group(demoHistory.filter { selected.contains($0.scope) } + lastImportedCodex.compactMap { SubscriptionWindowSample.codex($0, scope: codexLiveScope) })
            publishHistory()
            return
        }
        if archivedRecords.contains(where:{ !selected.contains($0.scope) }) { publishHistory() }
        pendingHistory += samples
        historyDirty = true
        guard historyTask == nil else { return }
        historyTask = Task { [weak self] in
            guard let self else { return }
            defer { self.historyLoading = false; self.historyTask = nil }
            while self.historyDirty {
                self.historyDirty = false
                let batch = self.pendingHistory
                self.pendingHistory.removeAll(keepingCapacity:true)
                var problem:String?
                do { try await self.historyArchive.add(batch) }
                catch {
                    self.pendingHistory.insert(contentsOf:batch, at:0)
                    problem = String(localized: "部分新观测尚未保存。请检查本机数据目录后刷新，待保存观测会重新尝试。")
                }
                guard self.historyRequested else { self.historyError = problem; continue }
                self.historyLoading = true
                let sources = self.scopes, scopes = self.visibleScopes
                var partial = false
                for (provider,scope) in sources {
                    do {
                        if try await self.historyArchive.migrateLegacy(provider:provider,scope:scope) > 0 { partial = true }
                    } catch { partial = true }
                }
                do {
                    let records = try await self.historyArchive.records(scopes: scopes, codexLocal: self.lastImportedCodex, codexScope: self.activeCodexScope, legacyRPCScope: self.legacyRPCScope)
                    if !self.historyDirty { self.archivedRecords = records; self.publishHistory() }
                } catch { problem = String(localized: "窗口历史未能读取。请检查本机数据目录后刷新，已显示的记录仍保留。") }
                if partial, problem == nil { problem = String(localized: "部分旧快照无法导入。已保存的观测仍可查看，请检查本机快照文件后刷新。") }
                if !self.historyDirty { self.historyError = problem }
            }
        }
    }
    func hasStoredConfiguration(_ provider: QuotaProvider) -> Bool { scopes[provider.rawValue] != nil }

    func start() {
        guard !started, demoState == nil else { return }
        prepareGlobalClock()
        started = true
        if !defaults.bool(forKey: Self.geminiCookieRemovedKey) {
            Task { if (try? await QuotaVault.shared.removeRetired("geminiWeb")) != nil { defaults.set(true, forKey: Self.geminiCookieRemovedKey) } }
        }
        scheduleResetDisplay()
        refreshAutomatically()
        for key in ["antigravity", "googleCredits"] where snapshots[key] == nil { refreshDesktop(key) }
    }

    /// Requests already sent finish on their own; nothing new starts until `start()`.
    func suspend() {
        started = false
        timer?.cancel()
        timer = nil
        nextRefreshAt = nil
    }

    static let geminiCookieRemovedKey = "quota.geminiCookieRemoved"

    /// Gemini Apps quotas are no longer read. Their saved snapshots and settings are removed;
    /// the saved cookie is removed from the credential vault once the app starts.
    private func retireGeminiApps() {
        var changed = false
        for key in ["geminiWeb", "geminiWeb.manual"] {
            guard let scope = scopes.removeValue(forKey: key) else { continue }
            try? FileManager.default.removeItem(at: folder.appending(path: scope + ".json"))
            changed = true
        }
        if changed { defaults.set(scopes, forKey: "quota.scopes") }
        defaults.removeObject(forKey: "quota.enabled.geminiWeb")
        if lastProviderAttempt.removeValue(forKey: "geminiWeb") != nil {
            defaults.set(lastProviderAttempt, forKey: "quota.lastAttempts")
            lastRefreshAttempt = lastProviderAttempt.values.max()
        }
    }

    private var automaticKeys: [String] {
        enabled.map(\.rawValue) + desktopEnabled.filter { $0 != "codex" || activeCodexRoot != nil }
    }

    private func previousRead(_ key: String) -> Date? {
        lastProviderAttempt[key] ?? (key == "cursor" ? nil : snapshots[key]?.observedAt)
    }

    private func prepareGlobalClock() {
        guard lastGlobalTick == nil, !automaticKeys.isEmpty else { return }
        // Migrate staggered legacy attempts once, respecting the most recent read.
        lastGlobalTick = automaticKeys.compactMap { previousRead($0) }.max() ?? .distantPast
        defaults.set(lastGlobalTick, forKey: "quota.globalTick")
    }

    func automaticDeadline(for key: String, now: Date) -> Date? {
        QuotaClock.nextRefresh(after: lastGlobalTick ?? previousRead(key), minutes: minutes, now: now)
    }

    private func schedule() {
        guard started else { return }
        let now = Date.now
        let deadline = automaticKeys.compactMap { automaticDeadline(for: $0, now: now) }.min()
        if deadline == nextRefreshAt, timer != nil { return }
        timer?.cancel()
        timer = nil
        if deadline != nextRefreshAt { nextRefreshAt = deadline }
        guard let deadline else { return }
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) } catch { return }
            guard !Task.isCancelled else { return }
            self?.timer = nil
            self?.refreshAutomatically()
        }
    }

    func refreshAutomatically(now: Date = .now) {
        guard started, !automaticKeys.isEmpty, minutes > 0 else { schedule(); return }
        prepareGlobalClock()
        guard let due = QuotaClock.nextRefresh(after: lastGlobalTick, minutes: minutes, now: now), due <= now else {
            schedule()
            return
        }
        lastGlobalTick = now
        defaults.set(now, forKey: "quota.globalTick")
        automaticBatchTime = now
        for key in automaticKeys {
            if let provider = QuotaProvider(rawValue: key) { refresh(provider, allowCredentialPrompt: false) }
            else { refreshDesktop(key, allowCredentialPrompt: false) }
        }
        automaticBatchTime = nil
        schedule()
    }

    func canRefreshCard(_ key: String) -> Bool {
        guard demoState == nil, automaticKeys.contains(key) else { return false }
        if let provider = QuotaProvider(rawValue: key) {
            return tasks[provider] == nil && (retryAfter[provider] ?? .distantPast) <= .now
        }
        return !desktopRefreshing.contains(key) && (desktopRetryAfter[key] ?? .distantPast) <= .now
    }

    func refreshCard(_ key: String) {
        guard canRefreshCard(key) else { return }
        prepareGlobalClock()
        if let provider = QuotaProvider(rawValue: key) { refresh(provider) }
        else { refreshDesktop(key, allowCredentialPrompt: true) }
    }

    private func recordAttempt(_ key: String) {
        let now = automaticBatchTime ?? .now
        lastRefreshAttempt = now
        lastProviderAttempt[key] = now
        if demoState == nil { defaults.set(lastProviderAttempt, forKey: "quota.lastAttempts") }
        schedule()
    }

    func resetUnreadableCredentials() async throws -> URL {
        let backup = try await QuotaVault.shared.resetUnreadable()
        vaultNeedsReset = false
        for provider in QuotaProvider.allCases where hasStoredConfiguration(provider) || enabled.contains(provider) {
            setEnabled(false, provider)
            if let scope = scopes[provider.rawValue] { menuReadFailures[provider] = .invalid(scope: scope) }
            let problem = QuotaProblem(String(localized: "需要重新填写凭据"), String(localized: "本机凭据库已重置。请打开连接设置重新填写凭据。"))
            problems[provider] = problem
            status[provider] = problem.label
        }
        return backup
    }

    func configure(_ provider: QuotaProvider, key: String, org: String) async throws {
        guard demoState == nil else { throw QuotaFailure.unavailable }
        let parsed = try QuotaClient.normalizedKey(key, for: provider)
        try await QuotaVault.shared.save(Login(key: parsed, organization: org), for: provider, replacingLegacy: hasStoredConfiguration(provider))
        tasks[provider]?.cancel()
        tasks[provider] = nil
        generations[provider] = UUID()
        retryAfter.removeValue(forKey: provider)
        scopes[provider.rawValue] = UUID().uuidString
        defaults.set(scopes, forKey: "quota.scopes")
        snapshots[provider.rawValue] = nil
        if historyRequested { queueHistory([]) }
        if provider == .factory { selectManualFactory(false) }
        setEnabled(true, provider)
        refresh(provider)
    }

    func setEnabled(_ active: Bool, _ provider: QuotaProvider) {
        guard demoState == nil else { return }
        applyReadingEnabled(active, for: provider)
    }

    func applyReadingEnabled(_ active: Bool, for provider: QuotaProvider) {
        if demoState == nil { defaults.set(active, forKey: "quota.enabled." + provider.rawValue) }
        problems.removeValue(forKey:provider)
        if active { enabled.insert(provider) }
        else {
            enabled.remove(provider)
            tasks[provider]?.cancel()
            generations[provider] = UUID()
            tasks[provider] = nil
            status[provider] = String(localized: "联网读取已停用")
        }
        schedule()
    }

    func forget(_ provider: QuotaProvider) async throws {
        guard demoState == nil else { return }
        try await QuotaVault.shared.remove(provider)
        setEnabled(false, provider)
        scopes.removeValue(forKey: provider.rawValue)
        defaults.set(scopes, forKey: "quota.scopes")
        snapshots[provider.rawValue] = nil
        if historyRequested { queueHistory([]) }
        setLapsed(false, provider)
        status[provider] = String(localized: "凭据已移除")
    }

    func refreshAll() {
        for provider in enabled { refresh(provider, allowCredentialPrompt: true) }
        for key in desktopEnabled { refreshDesktop(key, allowCredentialPrompt: true) }
    }
    func refresh(_ provider: QuotaProvider, allowCredentialPrompt: Bool = true) {
        guard demoState == nil, enabled.contains(provider), tasks[provider] == nil else { return }
        if let earliest = retryAfter[provider], earliest > .now { return }
        let version = beginProviderRefresh(provider)
        tasks[provider] = Task {
            defer { if generations[provider] == version { tasks[provider] = nil } }
            do {
                let login = try await QuotaVault.shared.load(provider, allowCredentialPrompt: allowCredentialPrompt)
                guard generations[provider] == version, enabled.contains(provider), !Task.isCancelled else { return }
                let snap = try await QuotaClient.fetch(provider, key: login.key, org: login.organization)
                guard generations[provider] == version, enabled.contains(provider), !Task.isCancelled else { return }
                try acceptProvider(snap, for: provider)
            } catch {
                guard generations[provider] == version, !Task.isCancelled else { return }
                rejectProvider(provider, error: error)
            }
        }
    }

    @discardableResult
    func beginProviderRefresh(_ provider: QuotaProvider) -> UUID {
        let version = UUID()
        generations[provider] = version
        recordAttempt(provider.rawValue)
        problems.removeValue(forKey: provider)
        status[provider] = String(localized: "正在刷新")
        return version
    }

    func acceptProvider(_ snapshot: QuotaSnapshot, for provider: QuotaProvider) throws {
        let key = provider.rawValue
        try keep(snapshot, key: key)
        if snapshots[key]?.observedAt == snapshot.observedAt { menuReadFailures.removeValue(forKey: provider) }
        problems.removeValue(forKey: provider)
        status[provider] = String(localized: "已更新")
    }

    private func setLapsed(_ value: Bool, _ provider: QuotaProvider) {
        guard lapsed.contains(provider) != value else { return }
        if value { lapsed.insert(provider) } else { lapsed.remove(provider) }
        if demoState == nil { defaults.set(lapsed.map(\.rawValue).sorted(), forKey: "quota.lapsed") }
    }

    func rejectProvider(_ provider: QuotaProvider, error: Error) {
        let scope = scopes[provider.rawValue]
        if let scope, menuReadFailures[provider] != .invalid(scope: scope) {
            menuReadFailures[provider] = .stale(scope: scope)
        }
        if let failure = error as? QuotaFailure {
            switch failure {
            case .credential, .forbidden, .organization, .noPlan:
                menuReadFailures[provider] = scope.map { .invalid(scope: $0) }
                applyReadingEnabled(false, for: provider)
                if case .noPlan = failure { setLapsed(true, provider) }
            case .rateLimited(let until):
                retryAfter[provider] = until ?? .now.addingTimeInterval(900)
                schedule()
            default: break
            }
        }
        if error as? CredentialRecoveryError == .cannotDecrypt { vaultNeedsReset = true }
        let problem = QuotaProblem(error)
        problems[provider] = problem
        status[provider] = problem.label
    }

    func keepCursor(_ snapshot:QuotaSnapshot, windowSamples:[SubscriptionWindowSample], newScope:Bool = false) async throws {
        let scope = newScope ? UUID().uuidString : scopes["cursor"] ?? UUID().uuidString
        var stored = snapshot
        stored.windowSamples = windowSamples.map { $0.scopedForHistory(scope,origin:.manual) }
        let samples = SubscriptionWindowSample.sourceSamples(stored,provider:"cursor",scope:scope)
        if usesDiskHistory { try await historyArchive.add(samples) }
        try keep(stored,key:"cursor",scopeOverride:scope,historyAlreadySaved:usesDiskHistory)
        showsManualCursor = true
    }

    func keepVisibleWindow(_ sample:SubscriptionWindowSample,newScope:Bool = false) async throws {
        guard sample.percentUsed != nil || ((sample.cap != nil || sample.used != nil || sample.remaining != nil) && sample.unit != nil),
              !sample.windowKey.isEmpty
        else { throw QuotaFailure.invalidFormat }
        if let start = sample.startsAt, let end = sample.resetsAt, start >= end { throw QuotaFailure.invalidFormat }
        let provider: String?
        switch sample.plan {
        case .openCodeGo: provider = "go"
        case .factory: provider = "factory"
        case .devin: provider = "devin"
        case .glmDomestic: provider = "glmCN"
        case .glmInternational: provider = "glmGlobal"
        case .cursorLegacy, .xSubscription: provider = "cursor"
        case .deepSeekAPI: provider = "deepSeek"
        default: provider = nil
        }
        if sample.plan == .factory {
            let key = "factory.manual"
            let scope = newScope ? UUID().uuidString : scopes[key] ?? UUID().uuidString
            var points = scopes[key] == scope ? snapshots[key]?.windowSamples ?? [] : []
            let point = sample.scopedForHistory(scope, origin: .manual)
            if !points.contains(where: { $0.windowKey == point.windowKey && $0.observedAt > point.observedAt }) {
                points.removeAll { $0.windowKey == point.windowKey && $0.pool == point.pool }
                points.append(point)
            }
            let current = QuotaSnapshot(observedAt: points.map(\.observedAt).max() ?? point.observedAt,
                metrics: points.compactMap { s in s.percentUsed.map { QuotaMetric(s.label, $0, "%", s.resetsAt) } }, windowSamples: points)
            if usesDiskHistory { try await historyArchive.add([point]) }
            try keep(current, key: key, scopeOverride: scope, historyAlreadySaved: true)
            if !usesDiskHistory { queueHistory([point]) }
            selectManualFactory(true)
            return
        }
        let id = sample.plan.rawValue
        let configuredScope = provider.flatMap { scopes[$0] }
        let previous = manualScopes[id]
        let scope = newScope ? UUID().uuidString : previous ?? configuredScope ?? UUID().uuidString
        let point = sample.scopedForHistory(scope,origin:.manual)
        if usesDiskHistory { try await historyArchive.add([point]) }
        if scope != configuredScope { selectManualScope(scope,for:id) }
        queueHistory(usesDiskHistory ? [] : [point])
    }

    func keep(_ snapshot: QuotaSnapshot, key: String, scopeOverride:String? = nil, historyAlreadySaved:Bool = false) throws {
        var snapshot = snapshot
        let knownIdentity = key == "factory" ? snapshots[key]?.factoryIdentity : nil
        // The scope already changes with the API key. A reading without account fields keeps the known account.
        if snapshot.factoryIdentity == nil { snapshot.factoryIdentity = knownIdentity }
        let identityChanged = knownIdentity != nil && snapshot.factoryIdentity != knownIdentity
        let scope = scopeOverride ?? (identityChanged ? nil : scopes[key]) ?? UUID().uuidString
        let isLatest = scopes[key] != scope || (snapshots[key]?.observedAt ?? .distantPast) <= snapshot.observedAt
        let samples = historyAlreadySaved ? [] : SubscriptionWindowSample.sourceSamples(snapshot,provider:key,scope:scope)
        if !usesDiskHistory {
            scopes[key] = scope
            if isLatest { snapshots[key] = snapshot }
            queueHistory(samples)
            if isLatest, let provider = QuotaProvider(rawValue: key) { setLapsed(false, provider) }
            return
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let data = try JSONEncoder().encode(snapshot)
        let history = folder.appending(path: scope + ".jsonl")
        if !FileManager.default.fileExists(atPath: history.path) {
            try Data().write(to: history)
        }
        let handle = try FileHandle(forWritingTo: history)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data + Data([10]))
        if isLatest { try data.write(to: folder.appending(path: scope + ".json"), options: .atomic) }
        scopes[key] = scope
        if demoState == nil { defaults.set(scopes, forKey: "quota.scopes") }
        if isLatest { snapshots[key] = snapshot }
        queueHistory(samples)
        scheduleResetDisplay()
        if isLatest, let provider = QuotaProvider(rawValue: key) { setLapsed(false, provider) }
    }
}

extension QuotaCenter {
    func setDesktopEnabled(_ key: String, _ value: Bool) {
        guard demoState == nil, Self.desktopKeys.contains(key) else { return }
        if value {
            agySignInRequired.remove(key)
            desktopEnabled.insert(key)
            refreshDesktop(key, allowCredentialPrompt: true)
        } else {
            desktopEnabled.remove(key)
            cancelDesktop(key)
            if key == "codex" { liveCodex = nil }
            else if key == "cursor" { cursorReading = nil }
            else if key == "antigravity" || key == "googleCredits" { snapshots[key] = nil }
            publishHistory()
        }
        schedule()
        defaults.set(Self.desktopKeys.filter { !Self.optInDesktopKeys.contains($0) && !desktopEnabled.contains($0) }, forKey: "quota.disabledDesktopSources")
        defaults.set(Self.desktopKeys.filter { Self.optInDesktopKeys.contains($0) && desktopEnabled.contains($0) }, forKey: "quota.enabledDesktopSources")
    }

    private func cancelDesktop(_ key: String) {
        desktopTasks.removeValue(forKey: key)?.cancel()
        desktopGenerations.removeValue(forKey: key)
        desktopRefreshing.remove(key)
        desktopProblems.removeValue(forKey: key)
    }

    func refreshDesktop(_ key: String, allowCredentialPrompt: Bool = false) {
        guard demoState == nil, desktopEnabled.contains(key), desktopTasks[key] == nil else { return }
        if let until = desktopRetryAfter[key], until > .now { return }
        if agySignInRequired.contains(key), !allowCredentialPrompt { return }
        var home: URL?
        if key == "codex" {
            guard let path = activeCodexRoot else { return }
            let root = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            let standard = SourceLocator.defaults().first { $0.kind == .codex }?.url.resolvingSymlinksInPath()
            // An imported rollout or sessions directory does not select a login profile.
            guard root.standardizedFileURL.path == standard?.standardizedFileURL.path || (root.lastPathComponent == ".codex" && FileManager.default.fileExists(atPath: root.appending(path: "config.toml").path)) else { return }
            home = root
        }
        recordAttempt(key)
        let request = UUID()
        desktopGenerations[key] = request
        desktopRefreshing.insert(key)
        desktopTasks[key] = Task {
            defer {
                if desktopGenerations[key] == request {
                    desktopTasks[key] = nil
                    desktopRefreshing.remove(key)
                }
            }
            do {
                if key == "codex" {
                    let result = try await CodexLiveQuota.fetch(codexHome: home)
                    guard desktopGenerations[key] == request, !Task.isCancelled else { return }
                    acceptCodex(result)
                } else if key == "antigravity" || key == "googleCredits" {
                    let snapshot: QuotaSnapshot
                    if key == "antigravity", let file = agyProjection {
                        snapshot = try await Task.detached { try AgyReport.projection(AgyReport.readFile(file)) }.value
                    } else { snapshot = try await AgyReport.fetch(credits: key == "googleCredits") }
                    guard desktopGenerations[key] == request, !Task.isCancelled else { return }
                    if snapshot.observedAt > (snapshots[key]?.observedAt ?? .distantPast) {
                        snapshots[key] = snapshot
                        recordLinkedAgyWindows(snapshot, key: key)
                    }
                    desktopProblems.removeValue(forKey: key)
                    agySignInRequired.remove(key)
                    scheduleResetDisplay()
                } else if key == "claude" {
                    let result = try await claudeClient.fetch(allowCredentialPrompt: allowCredentialPrompt)
                    guard desktopGenerations[key] == request, !Task.isCancelled else { return }
                    try acceptClaude(result)
                } else {
                    let result = try await cursorClient.fetch(allowCredentialPrompt: allowCredentialPrompt)
                    guard desktopGenerations[key] == request, !Task.isCancelled else { return }
                    try acceptCursor(result)
                }
            } catch {
                guard desktopGenerations[key] == request, !Task.isCancelled else { return }
                rejectDesktop(key, error: error)
            }
        }
    }

    func acceptCodex(_ result: CodexLiveQuotaResult) {
        // Replace the entire observation so omitted windows or reset credits do not carry over.
        liveCodex = result
        updateCredits(result)
        desktopProblems.removeValue(forKey: "codex")
        queueHistory((result.snapshot.windowSamples ?? []).map { $0.scopedForHistory(codexLiveScope, origin: .codexRPC) })
        publishHistory()
        scheduleResetDisplay()
    }

    func acceptCursor(_ result: CursorQuotaReading) throws {
        cursorScopeConfirmed = true
        cursorReading = result
        desktopProblems.removeValue(forKey: "cursor")
        try keep(result.snapshot, key: "cursor.auto", scopeOverride: result.scope)
        publishHistory()
    }

    func acceptClaude(_ result: ClaudeQuotaReading) throws {
        // A different Claude Code login starts a separate account scope.
        if scopes["claude"] != result.scope { snapshots["claude"] = nil }
        let previous = snapshots["claude"]?.observedAt
        try keep(result.snapshot, key: "claude", scopeOverride: result.scope)
        if snapshots["claude"]?.observedAt != previous || previous == nil { claudeFromCache = result.fromClaudeCodeCache }
        if let warning = result.warning { desktopProblems["claude"] = QuotaProblem(warning.label, warning.guidance) }
        else { desktopProblems.removeValue(forKey: "claude") }
        publishHistory()
    }

    func rejectDesktop(_ key: String, error: Error) {
        if let failure = error as? AgyReportFailure {
            let label: String
            switch failure {
            case .missingExecutable: label = String(localized: "找不到 agy")
            case .unsupportedVersion: label = String(localized: "需要 agy 1.1.11 或更高版本")
            case .signInRequired:
                agySignInRequired.insert(key)
                label = String(localized: "请先登录 agy")
            case .commandFailed: label = String(localized: "agy 报告读取失败")
            }
            desktopProblems[key] = QuotaProblem(label, String(localized: "请在终端检查 agy 的版本和登录状态，然后点「立即刷新」。"))
        } else if case .rateLimited(let until) = error as? QuotaFailure {
            desktopRetryAfter[key] = until ?? .now.addingTimeInterval(900)
            schedule()
            desktopProblems[key] = QuotaProblem(error)
        } else if let failed = error as? ClaudeQuotaFailure {
            if let scope = failed.scope, scope != scopes["claude"] { snapshots["claude"] = nil }
            desktopProblems[key] = QuotaProblem(failed.issue.label, failed.issue.guidance)
        } else if let failed = error as? CursorQuotaFailure {
            let previouslyConfirmed = cursorScopeConfirmed
            cursorScopeConfirmed = false
            if let scope = failed.scope, failed.issue.canRetainLast, scope == scopes["cursor.auto"] {
                cursorScopeConfirmed = true
                if cursorReading?.scope != scope {
                    let file = folder.appending(path: scope + ".json")
                    let previous = snapshots["cursor.auto"] ?? (try? JSONDecoder().decode(QuotaSnapshot.self, from: Data(contentsOf: file)))
                    cursorReading = previous.map { CursorQuotaReading(snapshot: $0, scope: scope) }
                    if let previous { snapshots["cursor.auto"] = previous }
                    scheduleResetDisplay()
                }
                if !previouslyConfirmed { queueHistory([]) }
            } else if failed.issue != .accessDenied || failed.scope != nil {
                cursorReading = nil
            }
            desktopProblems[key] = QuotaProblem(failed.issue.label, failed.issue.guidance)
        } else if let failed = error as? CodexRPCFailure {
            if failed == .notLoggedIn {
                liveCodex = nil

            }
            desktopProblems[key] = QuotaProblem(String(localized: "Codex 读取失败"), failed.errorDescription ?? String(localized: "请重新读取。"))
        } else {
            desktopProblems[key] = QuotaProblem(error)
        }
        publishHistory()
    }

    /// A linked profile keeps agy readings in one history across sessions. Earlier links keep their profile ID.
    var agyHistoryScope: String? { linkedAgyProfile.map { "agy-" + $0 } }

    func linkAgyProfile(_ active: Bool) {
        linkedAgyProfile = active ? linkedAgyProfile ?? "google-one-manual" : nil
        defaults.set(linkedAgyProfile, forKey: "quota.linkedAgyProfile")
        // A request started before the user's selection cannot establish account continuity.
        for key in ["antigravity", "googleCredits"] {
            cancelDesktop(key)
            if desktopEnabled.contains(key) { refreshDesktop(key) }
        }
        queueHistory([])
    }

    private func recordLinkedAgyWindows(_ snapshot: QuotaSnapshot, key: String) {
        guard key == "antigravity", let scope = agyHistoryScope else { return }
        queueHistory(SubscriptionWindowSample.sourceSamples(snapshot, provider: key, scope: scope))
    }

    static let subscriptionTermsKey = "quota.subscriptionTerms"

    /// A card holds one record today. The account in the binding is reserved for cards that
    /// will show several sign-ins of the same platform.
    func subscriptionTerm(for key: String) -> SubscriptionTerm? {
        let account = menuQuotaScope(for: key)
        let matches = subscriptionTerms.filter { $0.binding.matches(card: key, account: account) }
        return matches.first { $0.binding.account != nil } ?? matches.first
    }

    func saveSubscriptionTerm(_ term: SubscriptionTerm) throws {
        var updated = subscriptionTerms.filter { $0.id != term.id }
        updated.append(term)
        try storeSubscriptionTerms(updated)
    }

    func removeSubscriptionTerm(_ id: UUID) throws {
        try storeSubscriptionTerms(subscriptionTerms.filter { $0.id != id })
    }

    private func storeSubscriptionTerms(_ terms: [SubscriptionTerm]) throws {
        if demoState == nil { defaults.set(try JSONEncoder().encode(SubscriptionTermDocument(terms: terms)), forKey: Self.subscriptionTermsKey) }
        subscriptionTerms = terms
    }

    /// Runs the card's existing read once, only when the user asks for billing details in the form.
    func refreshForBillingHint(_ key: String) async {
        guard canRefreshCard(key) else { return }
        refreshCard(key)
        if let provider = QuotaProvider(rawValue: key) { await tasks[provider]?.value } else { await desktopTasks[key]?.value }
    }

    func setAgyProjection(_ url: URL?) throws {
        guard demoState == nil else { throw QuotaFailure.unavailable }
        if let url { _ = try AgyReport.projection(AgyReport.readFile(url)) }
        cancelDesktop("antigravity")
        agyProjection = url
        defaults.set(url, forKey: "quota.agyProjection")
        snapshots["antigravity"] = nil
        if url != nil { setDesktopEnabled("antigravity", true) }
        else if desktopEnabled.contains("antigravity") { refreshDesktop("antigravity") }
    }

    func importAgy(_ report: (key: String, snapshot: QuotaSnapshot), manual: Bool = false) throws {
        guard demoState == nil, ["antigravity", "googleCredits"].contains(report.key) else { throw QuotaFailure.invalidFormat }
        let key = report.key + ".import"
        if let previous = snapshots[key], previous.observedAt >= report.snapshot.observedAt { return }
        var snapshot = report.snapshot
        snapshot.manuallyEnteredBalance = manual
        let scope = scopes[key] ?? UUID().uuidString
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // An imported report has no account identity. Keep just the current observation on disk.
        try JSONEncoder().encode(snapshot).write(to: folder.appending(path: scope + ".json"), options: .atomic)
        scopes[key] = scope
        defaults.set(scopes, forKey: "quota.scopes")
        snapshots[key] = snapshot
        if !manual { recordLinkedAgyWindows(report.snapshot, key: report.key) }
        scheduleResetDisplay()
    }

    func displayedSnapshot(_ key: String) -> QuotaSnapshot? {
        if key == "antigravity" || key == "googleCredits" {
            return desktopEnabled.contains(key) ? snapshots[key] : snapshots[key + ".import"]
        }
        if key == "factory", let manual = snapshots["factory.manual"],
           snapshots[key] == nil || prefersManualFactory || lapsed.contains(.factory) { return manual }
        if key == "codex" { return liveCodex?.snapshot }
        if key == "claude" { return desktopEnabled.contains(key) || demoState != nil ? snapshots[key] : nil }
        if key == "cursor" {
            if showsManualCursor || !desktopEnabled.contains(key) { return snapshots[key] }
            return cursorReading?.snapshot ?? (demoState != nil && desktopProblems[key] == nil ? snapshots[key] : nil)
        }
        if let provider = QuotaProvider(rawValue: key), lapsed.contains(provider) { return nil }
        return snapshots[key]
    }

    var displaysManualFactory: Bool { displayedSnapshot("factory")?.windowSamples?.first?.origin == .manual }

    func selectManualFactory(_ manual: Bool) {
        prefersManualFactory = manual
        if demoState == nil { defaults.set(manual, forKey: "quota.factory.preferManual") }
        objectWillChange.send()
    }

    /// Match a saved menu selection only against the currently displayed profile or account.
    func currentWindowSamples(for key: String, scope: String) -> [SubscriptionWindowSample] {
        if key == "codex" { return codexWindows.compactMap { SubscriptionWindowSample.codex($0, scope: scope) } }
        guard let snapshot = displayedSnapshot(key) else { return [] }
        let provider = key == "cursor" && !showsManualCursor && cursorReading != nil ? "cursor.auto" : key
        return SubscriptionWindowSample.sourceSamples(snapshot, provider: provider, scope: scope)
    }

    func menuQuotaScope(for key: String) -> String? {
        if key == "factory", displaysManualFactory { return scopes["factory.manual"] }
        if let provider = QuotaProvider(rawValue: key) {
            guard enabled.contains(provider), let scope = scopes[key] ?? (demoState != nil ? "demo" : nil),
                  menuReadFailures[provider] != .invalid(scope: scope) else { return nil }
            return scope
        }
        switch key {
        case "antigravity", "googleCredits":
            guard displayedSnapshot(key) != nil else { return nil }
            return agyHistoryScope ?? (desktopEnabled.contains(key) ? "agy-local" : scopes[key + ".import"])
        case "codex" where liveCodex != nil: return codexLiveScope
        case "codex": return activeCodexScope ?? (demoState != nil ? "demo-local" : nil)
        case "cursor" where !showsManualCursor && desktopEnabled.contains(key) && cursorReading != nil:
            return cursorScopeConfirmed ? cursorReading?.scope : nil
        case "claude" where !desktopEnabled.contains(key) && demoState == nil: return nil
        default: return scopes[key] ?? (demoState != nil ? "demo" : nil)
        }
    }

    func menuRetainsFailedReading(for key: String) -> Bool {
        if let provider = QuotaProvider(rawValue: key) {
            guard let scope = menuQuotaScope(for: key) else { return false }
            return menuReadFailures[provider] == .stale(scope: scope)
        }
        // A failed RPC did not read the separately observed local Codex log.
        if key == "codex", liveCodex == nil { return false }
        return displayedIssue(key) != nil
    }

    func currentSource(_ key: String) -> String? {
        if key == "antigravity" || key == "googleCredits" {
            guard displayedSnapshot(key) != nil else { return nil }
            if !desktopEnabled.contains(key) {
                return snapshots[key + ".import"]?.manuallyEnteredBalance == true ? String(localized: "手动录入") : "agy JSON"
            }
            return key == "antigravity" && agyProjection != nil ? "agy statusLine" : "agy"
        }
        if key == "factory" { return displaysManualFactory ? String(localized: "手动记录") : snapshots[key] == nil ? nil : "Factory API" }
        if key == "codex" {
            if liveCodex != nil { return "Codex app-server" }
            return localCodex == nil ? nil : String(localized: "本地会话日志")
        }
        if key == "claude" {
            guard displayedSnapshot(key) != nil else { return nil }
            return claudeFromCache ? String(localized: "Claude Code 缓存读数") : String(localized: "Claude 官方读数")
        }
        if key == "cursor" {
            if !showsManualCursor, desktopEnabled.contains(key), cursorReading != nil { return String(localized: "Cursor 官方读数") }
            return displayedSnapshot(key) == nil ? nil : String(localized: "手动录入")
        }
        return nil
    }

    // Refresh display at the first reset, including when only the menu bar or island is visible.
    // This timer does not issue requests or change the configured polling interval.
    private func scheduleResetDisplay() {
        guard started else { return }
        resetTask?.cancel()
        let now = Date.now
        let ends = snapshots.values.flatMap { $0.metrics.compactMap(\.reset) + ($0.windowSamples ?? []).compactMap(\.resetsAt) }
            + codexWindows.compactMap(\.resetsAt)
        let creditExpirations = liveCodex?.bankedResets?.expirations ?? []
        // Repaint the menu when a credit enters the seven-day and three-day reminder ranges.
        let warningDates = creditExpirations.flatMap { [$0.addingTimeInterval(-ExpiryReminder.soonInterval), $0.addingTimeInterval(-ExpiryReminder.urgentInterval)] }
        guard let next = (ends + creditExpirations + warningDates).filter({ $0 > now }).min() else { return }
        resetTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(next.timeIntervalSince(now))) } catch { return }
            self?.objectWillChange.send()
            self?.scheduleResetDisplay()
        }
    }

    func isCurrentObservation(_ record: SubscriptionWindowRecord) -> Bool {
        func matches(_ samples: [SubscriptionWindowSample]) -> Bool {
            samples.contains {
                $0.plan == record.plan && $0.pool == record.pool && $0.windowKey == record.windowKey
                    && abs(($0.resetsAt ?? .distantPast).timeIntervalSince(record.latest.resetsAt ?? .distantPast)) <= 120
                    && ($0.resetsAt != nil || $0.observedAt == record.latest.observedAt)
            }
        }
        if record.scope == agyHistoryScope {
            return matches(displayedSnapshot("antigravity")?.windowSamples ?? [])
        }
        if record.scope == activeCodexScope {
            if let liveCodex { return matches(liveCodex.snapshot.windowSamples ?? []) }
            return matches(codexWindows.compactMap { SubscriptionWindowSample.codex($0, scope: record.scope) })
        }
        if record.scope == codexLiveScope {
            return record.latest.observedAt == liveCodex?.snapshot.observedAt && matches(liveCodex?.snapshot.windowSamples ?? [])
        }
        if record.scope == scopes["cursor.auto"] {
            return cursorScopeConfirmed && matches(cursorReading?.snapshot.windowSamples ?? [])
        }
        for (key, scope) in scopes where scope == record.scope {
            if record.latest.origin == .manual && record.windowKey.hasPrefix("manual/") { return true }
            if key == "cursor", cursorReading != nil { return false }
            guard let snapshot = snapshots[key] else { return false }
            return matches(SubscriptionWindowSample.sourceSamples(snapshot, provider: key, scope: scope))
        }
        return true
    }

    func confirmsCurrentWindow(_ record: SubscriptionWindowRecord) -> Bool {
        guard record.latest.origin != .manual, isCurrentObservation(record) else { return false }
        return record.scope == activeCodexScope || record.scope == codexLiveScope || record.scope == agyHistoryScope || scopes.values.contains(record.scope)
    }
}

extension QuotaCenter {
    func forecastRecord(for sample: SubscriptionWindowSample) -> SubscriptionWindowRecord? {
        windowHistory.first {
            !$0.isSupersededForecast && !$0.isOutsideWindow && !$0.endedEarly && $0.scope == sample.scope
                && $0.plan == sample.plan && $0.pool == sample.pool && $0.windowKey == sample.windowKey
                && $0.cycle == sample.cycle && $0.latest.resetsAt == sample.resetsAt
        }
    }

    func forecastHistory(for sample: SubscriptionWindowSample, start: Date) async throws -> ForecastHistory {
        let archive = usesDiskHistory ? try await historyArchive.forecastHistory(for: sample, since: start) : .init()
        guard !usesDiskHistory || (sample.plan == .chatGPT && activeCodexScope == sample.scope) else { return archive }
        let local = usesDiskHistory ? lastImportedCodex.compactMap { row -> SubscriptionWindowSample? in
            guard row.observedAt >= start, row.observedAt <= sample.observedAt else { return nil }
            return SubscriptionWindowSample.codex(row, scope: sample.scope)
        } : demoHistory
        var points: [Date: ForecastPoint] = [:]
        for row in local where row.scope == sample.scope && row.plan == sample.plan && row.pool == sample.pool
            && row.seriesMatches(sample) && row.observedAt >= start && row.observedAt <= sample.observedAt {
            if let percent = row.forecastPercent { points[row.observedAt] = .init(row.observedAt, percent) }
        }
        for point in archive.curve + archive.recent { points[point.date] = point }
        return .init(points: Array(points.values), observed: sample.observedAt)
    }

    func cachedForecastHistory(_ sample: SubscriptionWindowSample?) -> (sample: SubscriptionWindowSample, history: ForecastHistory?)? {
        // While the current reading loads, the previous reading's history still covers the same series.
        sample.flatMap { forecastHistories[$0.forecastKey] }
    }

    func loadForecastHistory(for sample: SubscriptionWindowSample?) async {
        guard let sample, cachedForecastHistory(sample).map({ $0.sample != sample || $0.history == nil }) ?? true,
              case .pace(let pace) = QuotaForecast.calculate(sample: sample, record: forecastRecord(for: sample),
                                                             now: sample.observedAt, refreshMinutes: minutes) else { return }
        let history = try? await forecastHistory(for: sample, start: pace.start)
        guard !Task.isCancelled else { return }
        forecastHistories[sample.forecastKey] = (sample, history)
    }
}

private extension SubscriptionWindowSample {
    var forecastKey: String { [plan.rawValue, pool.rawValue, scope, windowKey, cycle.rawValue].joined(separator: "/") }

    func seriesMatches(_ other: Self) -> Bool {
        guard windowKey == other.windowKey, cycle == other.cycle, let reset = resetsAt, let end = other.resetsAt else { return false }
        return abs(reset.timeIntervalSince(end)) <= (plan == .chatGPT ? 240 : 120)
    }
}
