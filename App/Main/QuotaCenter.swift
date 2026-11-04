import SwiftUI
import Security
import TokenDogCore

private struct Login: Codable {
    let key: String
    let organization: String
}

private enum Vault {
    static func query(_ provider: QuotaProvider) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "TokenDog.quota",
         kSecAttrAccount as String: provider.rawValue]
    }

    static func save(_ login: Login, for provider: QuotaProvider) throws {
        let data = try JSONEncoder().encode(login)
        let selector = query(provider)
        let changes = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly] as [String : Any]
        var status = SecItemUpdate(selector as CFDictionary, changes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(selector.merging(changes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    static func load(_ provider: QuotaProvider) throws -> Login {
        var selector = query(provider)
        selector[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(selector as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { throw QuotaFailure.credential }
        return try JSONDecoder().decode(Login.self, from: data)
    }

    static func remove(_ provider: QuotaProvider) throws {
        let status = SecItemDelete(query(provider) as CFDictionary)
        guard [errSecSuccess, errSecItemNotFound].contains(status) else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }
}

@MainActor
final class QuotaCenter: ObservableObject {
    static let shared = QuotaCenter()
    @Published private(set) var snapshots: [String: QuotaSnapshot] = [:]
    @Published private(set) var codexWindows: [CodexQuotaWindow] = []
    @Published var pinned: String {
        didSet { UserDefaults.standard.set(pinned, forKey: "quota.pinned") }
    }
    @Published private(set) var status: [QuotaProvider: String] = [:]
    @Published private(set) var enabled: Set<QuotaProvider> = []
    @Published var minutes: Int {
        didSet { UserDefaults.standard.set(minutes, forKey: "quota.interval"); schedule() }
    }
    private let defaults = UserDefaults.standard
    private var tasks: [QuotaProvider: Task<Void, Never>] = [:]
    private var generations: [QuotaProvider: UUID] = [:]
    private var retryAfter: [QuotaProvider: Date] = [:]
    private var scopes: [String: String]
    private var timer: Task<Void, Never>?
    private var started = false
    private let folder = URL.applicationSupportDirectory.appending(path: "TokenDog/quotas")

    private init() {
        pinned = UserDefaults.standard.string(forKey: "quota.pinned") ?? ""
        minutes = UserDefaults.standard.object(forKey: "quota.interval") as? Int ?? 5
        scopes = UserDefaults.standard.dictionary(forKey: "quota.scopes") as? [String: String] ?? [:]
        enabled = Set(QuotaProvider.allCases.filter { UserDefaults.standard.bool(forKey: "quota.enabled." + $0.rawValue) })
        for (key, scope) in scopes {
            let url = folder.appending(path: scope + ".json")
            if let data = try? Data(contentsOf: url), let snap = try? JSONDecoder().decode(QuotaSnapshot.self, from: data) { snapshots[key] = snap }
        }
    }

    var summary: String {
        let all = QuotaProvider.allCases.filter { enabled.contains($0) }.map(\.rawValue) + ["cursor", "codex"]
        let keys = pinned.isEmpty ? all : [pinned]
        for key in keys {
            if key == "codex", let row = codexWindows.first(where: { $0.usedPercent != nil }), let used = row.usedPercent {
                return "Codex · \((100-used).formatted())% 剩余 · \(row.observedAt.formatted(date: .abbreviated, time: .shortened))"
            }
            guard let snap = snapshots[key], let item = snap.metrics.first else { continue }
            let label = QuotaProvider(rawValue: key)?.label ?? "Cursor"
            let amount = item.unit == "%" ? (100 - item.value).formatted() + "% 剩余" : item.value.formatted() + " " + item.unit
            return "\(label) · \(item.label) \(amount) · \(snap.observedAt.formatted(date: .abbreviated, time: .shortened))"
        }
        return "尚无额度快照"
    }

    func updateLocalCodex(_ windows: [CodexQuotaWindow]) { codexWindows = windows }

    func start() {
        guard !started else { return }
        started = true
        schedule()
        if minutes > 0 { refreshAll() }
    }

    private func schedule() {
        timer?.cancel()
        guard started, [5, 15, 30].contains(minutes) else { return }
        let interval = minutes
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(interval * 60)) } catch { return }
                self?.refreshAll()
            }
        }
    }

    func configure(_ provider: QuotaProvider, key: String, org: String) throws {
        guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw QuotaFailure.credential }
        try Vault.save(Login(key: key, organization: org), for: provider)
        tasks[provider]?.cancel()
        tasks[provider] = nil
        generations[provider] = UUID()
        retryAfter.removeValue(forKey: provider)
        scopes[provider.rawValue] = UUID().uuidString
        defaults.set(scopes, forKey: "quota.scopes")
        snapshots[provider.rawValue] = nil
        setEnabled(true, provider)
        refresh(provider)
    }

    func setEnabled(_ active: Bool, _ provider: QuotaProvider) {
        defaults.set(active, forKey: "quota.enabled." + provider.rawValue)
        if active { enabled.insert(provider) }
        else {
            enabled.remove(provider)
            tasks[provider]?.cancel()
            generations[provider] = UUID()
            tasks[provider] = nil
            status[provider] = "联网读取已停用"
        }
    }

    func forget(_ provider: QuotaProvider) throws {
        try Vault.remove(provider)
        setEnabled(false, provider)
        scopes.removeValue(forKey: provider.rawValue)
        defaults.set(scopes, forKey: "quota.scopes")
        snapshots[provider.rawValue] = nil
        status[provider] = "凭据已移除"
    }

    func refreshAll() { for provider in enabled { refresh(provider) } }
    func refresh(_ provider: QuotaProvider) {
        guard enabled.contains(provider), tasks[provider] == nil else { return }
        if let earliest = retryAfter[provider], earliest > .now { return }
        let version = UUID()
        generations[provider] = version
        status[provider] = "正在刷新"
        tasks[provider] = Task {
            defer { if generations[provider] == version { tasks[provider] = nil } }
            do {
                let login = try Vault.load(provider)
                let snap = try await QuotaClient.fetch(provider, key: login.key, org: login.organization)
                guard generations[provider] == version, enabled.contains(provider), !Task.isCancelled else { return }
                try keep(snap, key: provider.rawValue)
                status[provider] = "已更新"
            } catch {
                guard generations[provider] == version, !Task.isCancelled else { return }
                if let failure = error as? QuotaFailure {
                    switch failure {
                    case .credential, .forbidden, .organization, .noPlan:
                        setEnabled(false, provider)
                    case .rateLimited(let until):
                        retryAfter[provider] = until ?? .now.addingTimeInterval(900)
                    default: break
                    }
                }
                status[provider] = error.localizedDescription
            }
        }
    }

    func keep(_ snapshot: QuotaSnapshot, key: String) throws {
        let scope = scopes[key] ?? UUID().uuidString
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
        try data.write(to: folder.appending(path: scope + ".json"), options: .atomic)
        scopes[key] = scope
        defaults.set(scopes, forKey: "quota.scopes")
        snapshots[key] = snapshot
    }
}
