import Combine
import Foundation
import TokenDogCore

@MainActor final class ScanCoordinator: ObservableObject {
    @Published private(set) var statuses: [SourceKind: String] = [:]
    @Published private(set) var enabled: Set<SourceKind>
    @Published private(set) var active: SourceKind?
    @Published private(set) var busy = false
    @Published private(set) var paths: [SourceKind: URL]
    @Published private(set) var finished = 0
    @Published private(set) var planned = 0
    @Published private(set) var lastSuccessful: [SourceKind: Date] = [:]
    @Published private(set) var needsSetup: Bool
    private let defaults: UserDefaults
    private let watcher = SourceWatcher()
    let harnessMonitor = HarnessMonitor()
    var live: HarnessMonitor.Display { harnessMonitor.display }
    private var liveUpdates: AnyCancellable?
    private var observesIsland = false
    private var menuRateSources: Set<SourceKind> = []

    func observeHarnesses(island: Bool, menuRateSources: Set<SourceKind>) {
        observesIsland = island
        self.menuRateSources = menuRateSources
        if liveUpdates == nil {
            liveUpdates = harnessMonitor.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        }
        let rates = DemoMode.isEnabled ? menuRateSources : menuRateSources.intersection(enabled)
        harnessMonitor.configure(watching: island || !rates.isEmpty, sources: island ? enabled : rates,
                                 menuRateSources: rates, demo: DemoMode.isEnabled)
    }
    private var scanner: TokenDogService?
    private var scan: Task<Void, Never>?
    private var sweep: Task<Void, Never>?
    private var rolloutCheck: Task<Void, Never>?
    private var pending: Set<URL> = []
    private var fullPending = false
    private var didRead: (@MainActor () async -> Void)?

    init(defaults selectedDefaults: UserDefaults? = nil, paths selectedPaths: [SourceKind:URL]? = nil) {
        defaults = selectedDefaults ?? DemoMode.defaults
        needsSetup = !DemoMode.isEnabled && !defaults.bool(forKey: "completedGlobalScan.r1")
        enabled = Set((defaults.stringArray(forKey: "enabledSources") ?? []).compactMap(SourceKind.init))
        if DemoMode.isEnabled { paths = [:]; return }
        paths = selectedPaths ?? Dictionary(uniqueKeysWithValues: SourceLocator.defaults().map { ($0.kind, $0.url) })
        for (key, path) in defaults.dictionary(forKey: "sourcePaths") as? [String: String] ?? [:] {
            if let kind = SourceKind(rawValue: key) { paths[kind] = URL(fileURLWithPath: path) }
        }
        for (key, value) in defaults.dictionary(forKey: "sourceLastRead") as? [String: Date] ?? [:] {
            if let kind = SourceKind(rawValue: key) { lastSuccessful[kind] = value }
        }
        for key in defaults.stringArray(forKey: "emptyDetectedSources") ?? [] {
            if let kind = SourceKind(rawValue: key), !enabled.contains(kind) { statuses[kind] = String(localized: "未找到数据，已关闭") }
        }
    }

    func start(scanner: TokenDogService, didRead: @escaping @MainActor () async -> Void) {
        guard !DemoMode.isEnabled, self.scanner == nil else { return }
        self.scanner = scanner; self.didRead = didRead
        observe()
        sweep = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(900)) } catch { return }
                self?.refresh()
            }
        }
        rolloutCheck = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(6)) } catch { return }
                guard let self else { return }
                await self.checkOpenRollouts()
            }
        }
        if !needsSetup { refresh() }
    }

    func checkOpenRollouts() async {
        guard !needsSetup, enabled.contains(.codex), let root = paths[.codex], let scanner else { return }
        let changed = await scanner.changedCodexRollouts(in: root)
        guard !changed.isEmpty, !Task.isCancelled, self.scanner === scanner,
              enabled.contains(.codex), paths[.codex] == root else { return }
        pending.formUnion(changed)
        drain()
    }
    func discover() {
        guard !busy, scanner != nil else { return }
        run(SourceKind.allCases, changes: nil, discovering: true)
    }
    func enable(_ kind: SourceKind, _ value: Bool) {
        guard !busy, !DemoMode.isEnabled else { return }
        if value { enabled.insert(kind) } else { enabled.remove(kind) }
        persist(); observe()
        if value { run([kind], changes: nil) }
    }
    func setLocation(_ kind: SourceKind, _ url: URL) {
        guard !busy, !DemoMode.isEnabled else { return }
        harnessMonitor.discard(kind)
        paths[kind] = url
        defaults.set(Dictionary(uniqueKeysWithValues: paths.map { ($0.key.rawValue, $0.value.path) }), forKey: "sourcePaths")
        observe()
        if enabled.contains(kind) { run([kind], changes: nil) }
    }
    func cleared(_ kind: SourceKind) {
        enable(kind, false); statuses[kind] = String(localized: "已清除本地历史")
    }
    func cancel() { scan?.cancel() }
    func note(_ text: String, for kind: SourceKind) { statuses[kind] = text }
    func stop() {
        observeHarnesses(island: false, menuRateSources: [])
        scan?.cancel(); sweep?.cancel(); rolloutCheck?.cancel(); watcher.stop(); scanner = nil
        pending.removeAll(); fullPending = false
    }
    func refresh(_ kinds: [SourceKind]? = nil) {
        guard !DemoMode.isEnabled else { return }
        if busy { fullPending = true; return }
        run((kinds ?? SourceKind.allCases).filter { enabled.contains($0) }, changes: nil)
    }
    private func observe() {
        observeHarnesses(island: observesIsland, menuRateSources: menuRateSources)
        guard scanner != nil else { watcher.stop(); return }
        let sources = enabled.compactMap { kind in paths[kind].map { LocalSource(kind: kind, url: $0) } }
        watcher.observe(sources.flatMap(SourceLocator.watchRoots), interested: { file in sources.contains { SourceLocator.shouldObserve(file, for: $0) } }) { [weak self] changes in
            guard let self else { return }
            if let changes { pending.formUnion(changes) } else { fullPending = true }
            drain()
        }
    }
    private func drain() {
        guard !busy else { return }
        if fullPending { fullPending = false; pending.removeAll(); refresh(); return }
        let changed = pending
        pending.removeAll()
        guard !changed.isEmpty else { return }
        let relevant = SourceKind.allCases.filter { kind in
            guard enabled.contains(kind), let url = paths[kind] else { return false }
            return changed.contains { SourceLocator.shouldObserve($0, for: LocalSource(kind: kind, url: url)) }
        }
        run(relevant, changes: changed)
    }
    private func persist() {
        defaults.set(enabled.map(\.rawValue).sorted(), forKey: "enabledSources")
        defaults.set(statuses.filter { $0.value == String(localized: "未找到数据，已关闭") }.keys.map(\.rawValue), forKey: "emptyDetectedSources")
    }
    private func run(_ kinds: [SourceKind], changes: Set<URL>?, discovering: Bool = false) {
        guard !busy, !kinds.isEmpty, let scanner else { return }
        let previous = enabled
        if discovering {
            enabled.formUnion(kinds)
            observe()
        }
        busy = true; finished = 0; planned = kinds.count
        scan = Task {
            defer {
                if discovering && Task.isCancelled {
                    for kind in kinds.dropFirst(finished) where !previous.contains(kind) { enabled.remove(kind) }
                }
                busy = false; active = nil; scan = nil
                persist(); observe(); drain()
            }
            for kind in kinds {
                if Task.isCancelled { return }
                guard let root = paths[kind] else { continue }
                active = kind
                do {
                    let report = try await scanner.refresh(LocalSource(kind: kind, url: root), changedFiles: changes,
                                                           collectMenuOutput: menuRateSources.contains(kind))
                    if report.filesRead > 0 {
                        harnessMonitor.receive(report.activity, source: kind, output: report.recentOutput,
                                               boundaries: report.taskBoundaries)
                    }
                    if discovering, report.filesFailed == 0, report.counterConflicts == 0,
                       !(try await scanner.sourceStats().contains(where: { $0.source == kind && $0.events > 0 })) {
                        markAbsent(kind)
                    } else if report.counterConflicts > 0 {
                        statuses[kind] = String(localized: "\(report.counterConflicts) 份累计读数回退或副本冲突，已保留上一份可信读数。")
                    } else if report.filesFailed > 0 {
                        statuses[kind] = String(localized: "\(report.filesFailed) 份文件未完成。请检查来源格式和读取权限后重试。")
                    } else {
                        statuses[kind] = String(localized: "读取 \(report.filesRead) 份，沿用 \(report.filesSkipped) 份") +
                            (report.missingPreviouslySeen > 0 ? String(localized: " · 已保留移除文件的历史") : "")
                        lastSuccessful[kind] = .now
                        defaults.set(Dictionary(uniqueKeysWithValues: lastSuccessful.map { ($0.key.rawValue, $0.value) }), forKey: "sourceLastRead")
                    }
                    if discovering || report.filesRead > 0 { await didRead?() }
                } catch is CancellationError { return }
                catch {
                    let e = error as NSError
                    if discovering, (error as? ImportError == .noSource || (e.domain == NSCocoaErrorDomain && [NSFileNoSuchFileError, NSFileReadNoSuchFileError].contains(e.code))) {
                        // Missing source files do not erase already imported history.
                        if (try? await scanner.sourceStats().contains(where: { $0.source == kind && $0.events > 0 })) == false { markAbsent(kind) }
                        else { statuses[kind] = String(localized: "来源已移除，保留历史") }
                    } else { statuses[kind] = String(localized: "读取失败。请检查路径、权限或文件格式后重试。") }
                }
                finished += 1
            }
            if discovering && !Task.isCancelled { needsSetup = false; defaults.set(true, forKey: "completedGlobalScan.r1") }
        }
    }
    private func markAbsent(_ kind: SourceKind) {
        enabled.remove(kind); statuses[kind] = String(localized: "未找到数据，已关闭")
    }
}
