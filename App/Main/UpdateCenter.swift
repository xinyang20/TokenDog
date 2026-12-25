import AppKit
import Foundation
import TokenDogCore

@MainActor final class UpdateCenter: ObservableObject {
    static let shared = UpdateCenter()
    private enum Key {
        static let automatic = "updates.automatic", manifest = "updates.manifest", prompted = "updates.prompted"
        static let checked = "updates.checkedAt", attempted = "updates.attemptedAt"
    }

    @Published var automatic: Bool { didSet { defaults.set(automatic, forKey: Key.automatic) } }
    @Published private(set) var update: AppUpdate?
    @Published private(set) var checking = false
    @Published private(set) var checkedAt: Date?
    /// Only checks the user asked for report a failure.
    @Published private(set) var problem: String?
    @Published var showsDetails = false

    let current: ReleaseVersion
    private let defaults: UserDefaults
    private let system: OperatingSystemVersion
    private let fetch: @Sendable () async throws -> Data
    private var reportsResult = false
    private var schedule: Task<Void, Never>?

    init(defaults: UserDefaults? = nil, current: ReleaseVersion? = nil,
         system: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
         fetch: @escaping @Sendable () async throws -> Data = { try await AppUpdate.fetch() }) {
        let defaults = defaults ?? DemoMode.defaults
        self.defaults = defaults
        self.system = system
        self.fetch = fetch
        self.current = current ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            .flatMap(ReleaseVersion.init) ?? ReleaseVersion("0.0.0")!
        automatic = defaults.object(forKey: Key.automatic) as? Bool ?? true
        checkedAt = defaults.object(forKey: Key.checked) as? Date
        update = defaults.data(forKey: Key.manifest).flatMap { try? AppUpdate(data: $0) }
        offerOnce()
    }

    var status: AppUpdate.Status { update?.status(current: current, system: system) ?? .current }
    var isRequired: Bool { status == .required }
    /// The newer version this Mac can install, if any.
    var available: AppUpdate? { [.optional, .required].contains(status) ? update : nil }
    var notes: [AppUpdate.Notes] { update?.notes(since: current) ?? [] }

    func start() {
        guard schedule == nil, !DemoMode.isEnabled, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        schedule = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            if self?.automatic == true { await self?.check() }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(900)) } catch { return }
                guard let self else { return }
                if automatic, isDue() { await check() }
            }
        }
    }

    /// Daily after a success, every six hours after a failure. A clock set back never postpones the next check.
    func isDue(now: Date = .now) -> Bool {
        func elapsed(_ key: String, _ hours: Double) -> Bool {
            guard let date = defaults.object(forKey: key) as? Date, date <= now else { return true }
            return now.timeIntervalSince(date) >= hours * 3600
        }
        return elapsed(Key.checked, 24) && elapsed(Key.attempted, 6)
    }

    func check(manual: Bool = false) async {
        if manual { reportsResult = true; problem = nil }
        guard !checking else { return }
        checking = true
        defer { checking = false; reportsResult = false }
        defaults.set(Date.now, forKey: Key.attempted)
        do {
            let data = try await fetch()
            update = try AppUpdate(data: data)
            defaults.set(data, forKey: Key.manifest)
            checkedAt = .now
            defaults.set(checkedAt, forKey: Key.checked)
            problem = nil
            offerOnce()
        } catch {
            guard reportsResult else { return }
            problem = switch error as? AppUpdateError {
            case .unpublished: String(localized: "GitHub 上暂时没有更新信息。")
            case .invalid: String(localized: "无法识别 GitHub 上的更新信息，请到发布页面查看。")
            default: String(localized: "无法连接 GitHub，请检查网络后重试。")
            }
        }
    }

    private func offerOnce() {
        guard status == .optional, let update, defaults.string(forKey: Key.prompted) != update.version.description else { return }
        showsDetails = true
    }

    /// Recorded once the prompt is on screen, so a closed main window still gets it later.
    func markOffered() {
        guard let update else { return }
        defaults.set(update.version.description, forKey: Key.prompted)
    }

    func download() { if let url = available?.download { NSWorkspace.shared.open(url) } }
    func openReleases() { NSWorkspace.shared.open(AppUpdate.releasesPage) }
    func openDataFolder() { NSWorkspace.shared.open(URL.applicationSupportDirectory.appending(path: "TokenDog")) }
}
