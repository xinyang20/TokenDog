import Foundation
import LocalAuthentication
import Security

public enum ClaudeQuotaIssue: String, Error, LocalizedError, Sendable, CaseIterable {
  case notSignedIn, expired, keychainLocked, accessDenied, credentialStorage, network, forbidden, rateLimited,
    incompatible, unavailable

  public var label: String {
    switch self {
    case .notSignedIn: String(localized: "Claude Code 未登录", bundle: .module)
    case .expired: String(localized: "Claude Code 登录已过期", bundle: .module)
    case .keychainLocked: String(localized: "需要钥匙串授权", bundle: .module)
    case .accessDenied: String(localized: "无法读取 Claude Code 登录状态", bundle: .module)
    case .credentialStorage: String(localized: "无法访问 TokenDog 凭据库", bundle: .module)
    case .network: String(localized: "Claude 额度服务暂时无法连接", bundle: .module)
    case .forbidden: String(localized: "此登录无权读取 Claude 额度", bundle: .module)
    case .rateLimited: String(localized: "Claude 额度服务已限流", bundle: .module)
    case .incompatible: String(localized: "未识别 Claude 返回的额度字段", bundle: .module)
    case .unavailable: String(localized: "Claude 未提供可用的额度字段", bundle: .module)
    }
  }

  public var guidance: String {
    switch self {
    case .notSignedIn, .expired:
      String(localized: "请在终端运行 claude 并完成登录，或在 Claude Code 中执行 /login，再点「立即刷新」。", bundle: .module)
    case .keychainLocked:
      String(localized: "点「立即刷新」，在系统对话框中允许 TokenDog 读取 Claude Code 的登录凭据。", bundle: .module)
    case .accessDenied:
      String(localized: "请解锁钥匙串后点「立即刷新」，并允许 TokenDog 读取 Claude Code 的登录凭据。", bundle: .module)
    case .credentialStorage: String(localized: "请检查本机加密凭据库后重新读取。", bundle: .module)
    case .forbidden:
      String(localized: "当前登录方式不支持读取订阅额度，例如使用 API key 或 setup-token。请用 Claude 订阅账户登录 Claude Code。", bundle: .module)
    case .network, .rateLimited: String(localized: "请稍后重新读取。", bundle: .module)
    case .incompatible, .unavailable: String(localized: "可在 Claude 设置的用量页面核对。", bundle: .module)
    }
  }

  public var errorDescription: String? { label + "。" + guidance }
}

public struct ClaudeQuotaFailure: Error, LocalizedError, Sendable {
  public let issue: ClaudeQuotaIssue
  public let scope: String?
  public init(issue: ClaudeQuotaIssue, scope: String? = nil) { self.issue = issue; self.scope = scope }
  public var errorDescription: String? { issue.errorDescription }
}

public struct ClaudeQuotaReading: Sendable {
  public let snapshot: QuotaSnapshot
  public let scope: String
  /// The reading came from Claude Code's own cached response instead of a fresh request.
  public let fromClaudeCodeCache: Bool
  /// Why a fresh reading was not available when the cached response is shown.
  public let warning: ClaudeQuotaIssue?
  public init(snapshot: QuotaSnapshot, scope: String, fromClaudeCodeCache: Bool = false, warning: ClaudeQuotaIssue? = nil) {
    self.snapshot = snapshot; self.scope = scope; self.fromClaudeCodeCache = fromClaudeCodeCache; self.warning = warning
  }
}

/// Fields from the access-token record. The refresh token in the same keychain item is never extracted.
struct ClaudeAccessToken: Codable, Equatable, Sendable {
  let token: String
  let expiresAt: Date?
  let subscriptionType: String?
  let rateLimitTier: String?

  static func parse(_ data: Data) throws -> ClaudeAccessToken? {
    guard data.count <= 262_144, let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw ClaudeQuotaIssue.accessDenied
    }
    guard let oauth = root["claudeAiOauth"] as? [String: Any],
      let token = (oauth["accessToken"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !token.isEmpty, token.utf8.count <= 8192,
      token.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil
    else { return nil }
    let expiry = QuotaDecoder.number(oauth["expiresAt"]).map { Date(timeIntervalSince1970: $0 > 10_000_000_000 ? $0 / 1000 : $0) }
    return ClaudeAccessToken(token: token, expiresAt: expiry, subscriptionType: ClaudeLocalAccount.code(oauth["subscriptionType"]),
                             rateLimitTier: ClaudeLocalAccount.code(oauth["rateLimitTier"]))
  }
}

/// Account identity and Claude Code's last usage response from `~/.claude.json`.
/// Only plan codes, UUIDs and usage figures are projected; email and names are not kept.
struct ClaudeLocalAccount: Sendable {
  let accountID: String?
  let organizationID: String?
  let organizationType: String?
  let cachedUsage: Data?
  let cachedAt: Date?

  static func code(_ value: Any?) -> String? {
    guard let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, text.count <= 128,
      text.range(of: #"^[A-Za-z0-9_.:-]+$"#, options: .regularExpression) != nil else { return nil }
    return text
  }

  static func read(_ file: URL) -> ClaudeLocalAccount? {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
      (attributes[.size] as? Int ?? .max) <= 16_777_216,
      let data = try? Data(contentsOf: file), let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }
    let account = root["oauthAccount"] as? [String: Any]
    let accountID = code(account?["accountUuid"])
    var usage: Data?, cachedAt: Date?
    if let cached = root["cachedUsageUtilization"] as? [String: Any], let accountID, code(cached["accountUuid"]) == accountID,
      let body = cached["utilization"] as? [String: Any], let fetched = QuotaDecoder.number(cached["fetchedAtMs"]), fetched > 0 {
      usage = try? JSONSerialization.data(withJSONObject: body)
      cachedAt = Date(timeIntervalSince1970: fetched / 1000)
    }
    return ClaudeLocalAccount(accountID: accountID, organizationID: code(account?["organizationUuid"]),
                              organizationType: code(account?["organizationType"]), cachedUsage: usage, cachedAt: cachedAt)
  }
}

enum ClaudeUsageDecoder {
  static func planLabel(subscription: String?, tier: String?, organizationType: String?) -> String? {
    let kind = (subscription ?? organizationType.map { $0.hasPrefix("claude_") ? String($0.dropFirst(7)) : $0 })?.lowercased()
    let base: String
    switch kind {
    case "pro": base = "Claude Pro"
    case "max": base = "Claude Max"
    case "team": base = "Claude Team"
    case "enterprise": base = "Claude Enterprise"
    case "free": base = "Claude Free"
    default: return nil
    }
    guard base == "Claude Max", let tier = tier?.lowercased() else { return base }
    if tier.hasSuffix("20x") { return "Claude Max 20x" }
    if tier.hasSuffix("5x") { return "Claude Max 5x" }
    return base
  }

  static func decode(_ data: Data, at time: Date, plan: String?) throws -> QuotaSnapshot {
    guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw ClaudeQuotaIssue.incompatible }
    var samples: [SubscriptionWindowSample] = []
    var metrics: [QuotaMetric] = []
    func percent(_ value: Any?) -> Double? { QuotaDecoder.number(value).flatMap { $0 >= 0 ? min($0, 100) : nil } }
    func add(key: String, label: String, cycle: SubscriptionCycle, minutes: Int, used: Double?, reset: Any?) {
      guard let used else { return }
      let resetsAt = QuotaDecoder.reset(reset)
      samples.append(.init(plan: .claude, pool: .plan, scope: "", windowKey: key, label: label, cycle: cycle,
                           observedAt: time, resetsAt: resetsAt, durationMinutes: minutes, percentUsed: used))
      metrics.append(QuotaMetric(label, used, "%", resetsAt))
    }
    let named: [(String, String, SubscriptionCycle, Int)] = [
      ("five_hour", "5 小时", .fiveHours, 300), ("seven_day", "本周", .weekly, 10080),
      ("seven_day_opus", "本周 · Opus", .weekly, 10080), ("seven_day_sonnet", "本周 · Sonnet", .weekly, 10080),
    ]
    var known = false
    for (key, label, cycle, minutes) in named {
      guard body.keys.contains(key) else { continue }
      known = true
      let row = body[key] as? [String: Any]
      add(key: key, label: label, cycle: cycle, minutes: minutes, used: percent(row?["utilization"]), reset: row?["resets_at"])
    }
    let existing = Set(samples.map { $0.label.lowercased() })
    for entry in body["limits"] as? [[String: Any]] ?? [] where entry["kind"] as? String == "weekly_scoped" {
      known = true
      let model = (entry["scope"] as? [String: Any])?["model"] as? [String: Any]
      guard let name = (model?["display_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
        !name.isEmpty, name.count <= 64 else { continue }
      let label = "本周 · " + name
      guard !existing.contains(label.lowercased()) else { continue }
      add(key: "scoped/" + name.lowercased(), label: label, cycle: .weekly, minutes: 10080,
          used: percent(entry["percent"] ?? entry["utilization"]), reset: entry["resets_at"])
    }
    if let extra = body["extra_usage"] as? [String: Any] {
      known = true
      if extra["is_enabled"] as? Bool == true {
        let places = QuotaDecoder.number(extra["decimal_places"]).flatMap { (0...6).contains($0) ? $0 : nil } ?? 2
        let scale = pow(10, places)
        let currency = ClaudeLocalAccount.code(extra["currency"])?.uppercased() ?? "USD"
        if let used = QuotaDecoder.number(extra["used_credits"]), used >= 0 { metrics.append(QuotaMetric("额外用量", used / scale, currency)) }
        if let cap = QuotaDecoder.number(extra["monthly_limit"]), cap >= 0 { metrics.append(QuotaMetric("额外用量月上限", cap / scale, currency)) }
      }
    }
    guard known else { throw ClaudeQuotaIssue.incompatible }
    guard !metrics.isEmpty else { throw ClaudeQuotaIssue.unavailable }
    return QuotaSnapshot(observedAt: time, metrics: metrics, plan: plan, windowSamples: samples)
  }
}

private final class ClaudeNoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) { completionHandler(nil) }
}

struct ClaudeQuotaResponse: Sendable {
  let status: Int
  let body: Data
  let retryAfter: String?
}

/// Reads the Claude Code subscription windows with the signed-in Claude Code access token.
/// Only `GET https://api.anthropic.com/api/oauth/usage` is requested. Tokens are never refreshed.
public actor ClaudeQuotaClient {
  typealias Send = @Sendable (URLRequest) async throws -> ClaudeQuotaResponse
  private let keychain: @Sendable (Bool) async throws -> ClaudeAccessToken?
  private let account: @Sendable () -> ClaudeLocalAccount?
  private let send: Send
  private let now: @Sendable () -> Date
  private let scopeResolver: CursorQuotaScope
  private let vault: CredentialDatabase?

  public init() {
    let support = URL.applicationSupportDirectory.appending(path: "TokenDog")
    vault = CredentialDatabase(directory: support.appending(path: "Credentials"))
    scopeResolver = CursorQuotaScope(directory: support)
    keychain = { try await ClaudeQuotaClient.keychainToken(allowCredentialPrompt: $0) }
    // Claude Code keeps the default profile's global configuration beside the home directory.
    let file = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude.json")
    account = { ClaudeLocalAccount.read(file) }
    let config = URLSessionConfiguration.ephemeral
    config.httpShouldSetCookies = false
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.timeoutIntervalForResource = 15
    let session = URLSession(configuration: config, delegate: ClaudeNoRedirect(), delegateQueue: nil)
    send = { request in
      let (data, response) = try await session.data(for: request)
      guard let response = response as? HTTPURLResponse, data.count <= 1_048_576 else { throw ClaudeQuotaIssue.incompatible }
      return .init(status: response.statusCode, body: data, retryAfter: response.value(forHTTPHeaderField: "Retry-After"))
    }
    now = { .now }
  }

  init(keychain: @escaping @Sendable (Bool) async throws -> ClaudeAccessToken?, account: @escaping @Sendable () -> ClaudeLocalAccount?,
       scopeDirectory: URL? = nil, vault: CredentialDatabase? = nil, now: @escaping @Sendable () -> Date = { .now },
       send: @escaping Send) {
    self.keychain = keychain
    self.account = account
    self.scopeResolver = CursorQuotaScope(directory: scopeDirectory)
    self.vault = vault
    self.now = now
    self.send = send
  }

  static func request(token: String) -> URLRequest {
    var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!, timeoutInterval: 12)
    request.httpMethod = "GET"
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("TokenDog", forHTTPHeaderField: "User-Agent")
    return request
  }

  public func fetch(allowCredentialPrompt: Bool = false) async throws -> ClaudeQuotaReading {
    let local = account()
    let scope: String
    do {
      scope = try scopeResolver.id(for: local?.accountID.map { "claude:" + $0 + ":" + (local?.organizationID ?? "") })
    } catch { throw ClaudeQuotaFailure(issue: .accessDenied) }
    // The usage endpoint's request budget is shared with Claude Code. Its own recent copy is enough.
    if let at = local?.cachedAt, now().timeIntervalSince(at) >= 0, now().timeIntervalSince(at) < 180,
      let reading = cachedReading(local, scope: scope, warning: nil) {
      return reading
    }
    do {
      return try await live(scope: scope, local: local, allowCredentialPrompt: allowCredentialPrompt)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      let issue = (error as? ClaudeQuotaIssue) ?? .network
      // Claude Code saves its own last response; showing it costs no request and no credential.
      if let reading = cachedReading(local, scope: scope, warning: issue) { return reading }
      throw ClaudeQuotaFailure(issue: issue, scope: scope)
    }
  }

  private func cachedReading(_ local: ClaudeLocalAccount?, scope: String, warning: ClaudeQuotaIssue?) -> ClaudeQuotaReading? {
    guard let data = local?.cachedUsage, let at = local?.cachedAt,
      let snapshot = try? ClaudeUsageDecoder.decode(data, at: at, plan: ClaudeUsageDecoder.planLabel(
        subscription: nil, tier: nil, organizationType: local?.organizationType)) else { return nil }
    return ClaudeQuotaReading(snapshot: snapshot, scope: scope, fromClaudeCodeCache: true, warning: warning)
  }

  private func live(scope: String, local: ClaudeLocalAccount?, allowCredentialPrompt: Bool) async throws -> ClaudeQuotaReading {
    var rejected: String?
    if let cached = try storage({ try vault?.claudeAccessToken() }) {
      if usable(cached) {
        do { return try await read(cached, scope: scope, local: local) }
        catch ClaudeQuotaIssue.expired { rejected = cached.token }
      }
      try storage { try vault?.discardClaudeToken(cached.token) }
    }
    try Task.checkCancellation()
    // Claude Code refreshes its own login. A token it has not replaced yet cannot be retried.
    guard let token = try await keychain(allowCredentialPrompt) else { throw ClaudeQuotaIssue.notSignedIn }
    guard usable(token), token.token != rejected else { throw ClaudeQuotaIssue.expired }
    try storage { try vault?.cacheClaudeToken(token) }
    do { return try await read(token, scope: scope, local: local) }
    catch ClaudeQuotaIssue.expired {
      try storage { try vault?.discardClaudeToken(token.token) }
      throw ClaudeQuotaIssue.expired
    }
  }

  private func usable(_ token: ClaudeAccessToken) -> Bool {
    token.expiresAt.map { $0 > now().addingTimeInterval(60) } ?? true
  }

  private func storage<T>(_ operation: () throws -> T) throws -> T {
    do { return try operation() } catch { throw ClaudeQuotaIssue.credentialStorage }
  }

  private func read(_ token: ClaudeAccessToken, scope: String, local: ClaudeLocalAccount?) async throws -> ClaudeQuotaReading {
    let response: ClaudeQuotaResponse
    do { response = try await send(Self.request(token: token.token)) }
    catch let issue as ClaudeQuotaIssue { throw issue }
    catch {
      try Task.checkCancellation()
      throw ClaudeQuotaIssue.network
    }
    try Task.checkCancellation()
    switch response.status {
    case 200..<300: break
    case 401: throw ClaudeQuotaIssue.expired
    case 403: throw ClaudeQuotaIssue.forbidden
    case 429: throw ClaudeQuotaIssue.rateLimited
    default: throw ClaudeQuotaIssue.network
    }
    let plan = ClaudeUsageDecoder.planLabel(subscription: token.subscriptionType, tier: token.rateLimitTier,
                                            organizationType: local?.organizationType)
    return ClaudeQuotaReading(snapshot: try ClaudeUsageDecoder.decode(response.body, at: now(), plan: plan), scope: scope)
  }

  @QuotaKeychain static func keychainToken(allowCredentialPrompt: Bool) throws -> ClaudeAccessToken? {
    let auth = LAContext()
    auth.interactionNotAllowed = !allowCredentialPrompt
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword, kSecAttrService: "Claude Code-credentials",
      kSecMatchLimit: kSecMatchLimitOne, kSecReturnData: true, kSecUseAuthenticationContext: auth,
    ]
    var value: CFTypeRef?
    let status = try QuotaKeychain.withInteraction(allowed: allowCredentialPrompt) {
      SecItemCopyMatching(query as CFDictionary, &value)
    }
    switch status {
    case errSecItemNotFound: return nil
    case errSecSuccess:
      guard let data = value as? Data else { throw ClaudeQuotaIssue.accessDenied }
      return try ClaudeAccessToken.parse(data)
    // Claude Code's item only trusts Claude Code. Without a prompt macOS reports an authorization failure.
    case errSecInteractionNotAllowed: throw ClaudeQuotaIssue.keychainLocked
    case errSecAuthFailed where !allowCredentialPrompt: throw ClaudeQuotaIssue.keychainLocked
    default: throw ClaudeQuotaIssue.accessDenied
    }
  }
}
