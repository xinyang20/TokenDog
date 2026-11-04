import AppKit
import SwiftUI
import TokenDogCore

enum Page: String, CaseIterable {
    case dashboard = "总览", projects = "项目与会话", quota = "订阅与额度", sources = "数据来源"
    var symbol: String {
        switch self {
        case .dashboard: "chart.bar.xaxis"
        case .projects: "folder"
        case .quota: "gauge.with.dots.needle.50percent"
        case .sources: "externaldrive"
        }
    }
}

struct CursorPreference: Codable {
    let file: URL
    let interval: DateInterval
}

@MainActor final class DesktopStore: ObservableObject {
    @Published var page = Page.dashboard
    @Published var filter = UsageFilter()
    @Published var overview = Overview()
    @Published var report = Report()
    @Published var selectedProject: String?
    @Published var error: String?
    @Published private(set) var statuses: [SourceKind: String] = [:]
    @Published private(set) var enabled: Set<SourceKind>
    @Published private(set) var activeSource: SourceKind?
    @Published private(set) var isScanning = false
    @Published private(set) var revision = 0
    @Published private(set) var paths: [SourceKind: URL]
    @Published private(set) var cursorUserDirectory: URL?
    @Published private(set) var cursorReviewCount = 0
    @Published private(set) var cursorPreference: CursorPreference?
    @Published var islandEnabled: Bool {
        didSet { UserDefaults.standard.set(islandEnabled, forKey: "islandEnabled") }
    }
    let island = IslandController()
    private var service: TokenDogService?
    private var booted = false
    private var scanTask: Task<Void, Never>?
    private var clockTask: Task<Void, Never>?
    private var reloadGeneration = 0

    init() {
        let defaults = UserDefaults.standard
        enabled = Set((defaults.stringArray(forKey: "enabledSources") ?? []).compactMap(SourceKind.init))
        islandEnabled = defaults.object(forKey: "islandEnabled") as? Bool ?? false
        paths = Dictionary(uniqueKeysWithValues: SourceLocator.defaults().map { ($0.kind, $0.url) })
        cursorUserDirectory = defaults.string(forKey: "cursorUserDirectory").map { URL(fileURLWithPath: $0) }
        if let data = defaults.data(forKey: "cursorPreference") {
            cursorPreference = try? JSONDecoder().decode(CursorPreference.self, from: data)
        }
        for (key, raw) in (defaults.dictionary(forKey: "sourcePaths") as? [String: String] ?? [:]) {
            if let kind = SourceKind(rawValue: key) { paths[kind] = URL(fileURLWithPath: raw) }
        }
    }

    func bootstrap() async {
        guard !booted else { return }
        booted = true
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return }
        do {
            let data = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
                .appendingPathComponent("TokenDog", isDirectory: true)
            try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            service = try TokenDogService(databaseURL: data.appendingPathComponent("usage.sqlite"))
            try await reload()
            refresh()
            clockTask = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(120)) } catch { break }
                    guard let self else { break }
                    await self.tick()
                }
            }
        } catch { self.error = error.localizedDescription }
    }

    func enable(_ kind: SourceKind, _ value: Bool) {
        if value { enabled.insert(kind) } else { enabled.remove(kind) }
        persistSettings()
        if value { refresh([kind]) }
    }

    func setLocation(_ kind: SourceKind, url: URL) {
        paths[kind] = url
        persistSettings()
        if enabled.contains(kind) { refresh([kind]) }
    }

    func setCursorUserDirectory(_ url: URL?) async {
        cursorUserDirectory = url
        if let url { UserDefaults.standard.set(url.path, forKey: "cursorUserDirectory") }
        else { UserDefaults.standard.removeObject(forKey: "cursorUserDirectory") }
        do { try await reload() } catch { self.error = error.localizedDescription }
    }

    func pendingCursorRows() async -> [UsageEvent] {
        guard let service else { return [] }
        return await service.cursorPending()
    }

    func saveCursorPreference(_ rule: CursorPreference?) async throws {
        guard let service else { throw ImportError.unreadable }
        if let rule {
            let report = try await service.refresh(LocalSource(kind: .cursor, url: rule.file))
            guard report.filesFailed == 0, report.filesRead + report.filesSkipped > 0 else { throw ImportError.incompatibleFormat }
            UserDefaults.standard.set(try JSONEncoder().encode(rule), forKey: "cursorPreference")
        } else {
            UserDefaults.standard.removeObject(forKey: "cursorPreference")
        }
        cursorPreference = rule
        try await reload()
    }

    private func persistSettings() {
        UserDefaults.standard.set(enabled.map(\.rawValue).sorted(), forKey: "enabledSources")
        var stored: [String: String] = [:]
        for (kind, path) in paths { stored[kind.rawValue] = path.path }
        UserDefaults.standard.set(stored, forKey: "sourcePaths")
    }

    func refresh(_ only: [SourceKind]? = nil) {
        guard !isScanning, let service else { return }
        let inputs = (only ?? SourceKind.allCases).filter { enabled.contains($0) }
        guard !inputs.isEmpty else { return }
        isScanning = true
        scanTask = Task {
            defer { isScanning = false; activeSource = nil; scanTask = nil }
            for kind in inputs {
                if Task.isCancelled { break }
                guard let url = paths[kind] else {
                    statuses[kind] = "请先选择文件或目录"
                    continue
                }
                activeSource = kind
                do {
                    let result = try await service.refresh(LocalSource(kind: kind, url: url))
                    if result.filesFailed > 0 {
                        statuses[kind] = "已读取 \(result.filesRead) 份，失败 \(result.filesFailed) 份 · \(result.firstFailure ?? "格式或权限异常")"
                    } else {
                        statuses[kind] = "\(Date.now.formatted(date: .omitted, time: .shortened)) · 已读取 \(result.filesRead) 份，沿用 \(result.filesSkipped) 份，处理 \(result.imported) 条"
                    }
                    if result.missingPreviouslySeen > 0 {
                        statuses[kind, default: ""] += " · \(result.missingPreviouslySeen) 份来源已不可读，已保留历史"
                    }
                } catch is CancellationError { break }
                catch { statuses[kind] = error.localizedDescription }
            }
            do { try await reload() } catch { self.error = error.localizedDescription }
        }
    }

    func cancel() { scanTask?.cancel() }

    func clear(_ kind: SourceKind) async {
        guard !isScanning, let service else { return }
        do {
            try await service.clear(source: kind)
            enable(kind, false)
            if kind == .cursor {
                cursorPreference = nil
                UserDefaults.standard.removeObject(forKey: "cursorPreference")
            }
            statuses[kind] = "已清除本地索引"
            try await reload()
        } catch { self.error = error.localizedDescription }
    }

    func reload() async throws {
        guard let service else { return }
        reloadGeneration += 1
        let generation = reloadGeneration
        let rule = cursorPreference
        let events: [UsageEvent]
        do {
            events = try await service.events(cursorUserDirectory: cursorUserDirectory, preferredCursorCSV: rule?.file, cursorCoverage: rule?.interval)
        } catch where cursorUserDirectory != nil {
            statuses[.cursor] = "工作区索引不可读，无法通过它归属项目。"
            events = try await service.events(preferredCursorCSV: rule?.file, cursorCoverage: rule?.interval)
        }
        let pendingCount = try await service.cursorReviewCount()
        QuotaCenter.shared.updateLocalCodex(try await service.codexQuotaWindows())
        let aliases = UserDefaults.standard.dictionary(forKey: "projectAliases") as? [String: String] ?? [:]
        let updated = await Task.detached(priority: .utility) { Overview(events: events, aliases: aliases) }.value
        guard reloadGeneration == generation else { return }
        overview = updated
        cursorReviewCount = pendingCount
        revision += 1
    }

    func renameProject(_ old: String, to name: String?) async {
        guard old != "未归属" else { return }
        let target = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard target == nil || (target != "" && target != "未归属") else { error = "请输入有效的项目名"; return }
        var aliases = UserDefaults.standard.dictionary(forKey: "projectAliases") as? [String: String] ?? [:]
        for entry in overview.entries where entry.project == old {
            if let original = entry.event.project { aliases[original] = target }
        }
        UserDefaults.standard.set(aliases, forKey: "projectAliases")
        if filter.project == old { filter.project = target }
        selectedProject = target
        do { try await reload() } catch { self.error = error.localizedDescription }
    }

    func tick() async {
        if !Calendar.current.isDateInToday(overview.day) {
            let entries = overview.entries
            overview = await Task.detached { Overview(entries: entries, now: .now) }.value
            revision += 1
        }
        refresh()
    }

    func updateReport() async {
        let input = overview.entries
        let selection = filter
        let worker = Task.detached(priority: .userInitiated) { Report(input, filter: selection) }
        let calculated = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        if !Task.isCancelled, selection == filter { report = calculated }
    }
}
