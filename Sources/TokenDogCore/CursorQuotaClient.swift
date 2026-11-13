import Foundation
import LocalAuthentication
import SQLite3
import Security

public enum CursorQuotaIssue: String, Error, LocalizedError, Sendable, CaseIterable {
  case notSignedIn, expired, encryptedDesktop, expiredKeychain, accessDenied, network, forbidden, rateLimited, incompatible,
    unavailable, noPlan, credentialStorage

  public var label: String {
    switch self {
    case .notSignedIn: String(localized: "Cursor 未登录", bundle: .module)
    case .expired: String(localized: "Cursor 登录已过期", bundle: .module)
    case .encryptedDesktop: String(localized: "Cursor 桌面凭据已加密", bundle: .module)
    case .expiredKeychain: String(localized: "Cursor 钥匙串登录已失效", bundle: .module)
    case .accessDenied: String(localized: "无法读取 Cursor 登录状态", bundle: .module)
    case .credentialStorage: String(localized: "无法访问 TokenDog 凭据库", bundle: .module)
    case .network: String(localized: "Cursor 额度服务暂时无法连接", bundle: .module)
    case .forbidden: String(localized: "此账户无权读取这项额度", bundle: .module)
    case .rateLimited: String(localized: "Cursor 额度服务已限流", bundle: .module)
    case .incompatible: String(localized: "未识别 Cursor 返回的额度字段", bundle: .module)
    case .unavailable: String(localized: "Cursor 未提供可用的额度字段", bundle: .module)
    case .noPlan: String(localized: "当前账户无此订阅额度", bundle: .module)
    }
  }
  public var guidance: String {
    switch self {
    case .notSignedIn, .expired: String(localized: "请打开 Cursor 完成登录，然后重新读取。", bundle: .module)
    case .encryptedDesktop, .expiredKeychain: String(localized: "在终端运行 cursor-agent login，用要查看额度的 Cursor 账号完成浏览器登录，再点「立即刷新」。", bundle: .module)
    case .accessDenied: String(localized: "请检查 Cursor 桌面端，或点「立即刷新」授权读取钥匙串。未能确认当前账户。", bundle: .module)
    case .credentialStorage: String(localized: "请检查本机加密凭据库后重新读取。", bundle: .module)
    case .network, .rateLimited: String(localized: "请稍后重新读取。", bundle: .module)
    default: "可打开账户页面核对，或手动录入可见额度。"
    }
  }
  public var canRetainLast: Bool { [.network, .rateLimited, .incompatible].contains(self) }
  public var errorDescription: String? { label + "。" + guidance }
}

public struct CursorQuotaFailure: Error, LocalizedError, Sendable {
  public let issue: CursorQuotaIssue
  public let scope: String?
  public init(issue: CursorQuotaIssue, scope: String? = nil) { self.issue = issue; self.scope = scope }
  public var errorDescription: String? { issue.errorDescription }
}

public struct CursorQuotaReading: Sendable {
  public let snapshot: QuotaSnapshot
  public let scope: String
  public let warnings: [CursorQuotaIssue]
  public let notices: [String]
  public init(snapshot: QuotaSnapshot, scope: String, warnings: [CursorQuotaIssue] = [], notices: [String] = []) {
    self.snapshot = snapshot; self.scope = scope; self.warnings = warnings; self.notices = notices
  }
}

enum CursorQuotaEndpoint: String, CaseIterable, Sendable {
  case usage = "GetCurrentPeriodUsage"
  case plan = "GetPlanInfo"
  case sand = "GetSandUsageStatus"

  var label: String {
    switch self {
    case .usage: String(localized: "IDE 当期用量", bundle: .module)
    case .plan: String(localized: "套餐信息", bundle: .module)
    case .sand: String(localized: "Grok Bot 额度", bundle: .module)
    }
  }

  func request(access: String) -> URLRequest {
    let base = URL(string: "https://api2.cursor.sh/aiserver.v1.DashboardService/")!
    var request = URLRequest(url: base.appendingPathComponent(rawValue), timeoutInterval: 10)
    request.httpMethod = "POST"
    request.setValue("Bearer " + access, forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
    request.httpBody = Data("{}".utf8)
    return request
  }
}

private final class CursorNoRedirect: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) { completionHandler(nil) }
}

struct CursorQuotaResponse: Sendable {
  let status: Int
  let body: Data
}

public actor CursorQuotaClient {
  typealias ReadAccess = @Sendable () throws -> String?
  typealias Send = @Sendable (URLRequest) async throws -> CursorQuotaResponse
  private let desktop: ReadAccess
  private let keychain: @Sendable (Bool) async throws -> String?
  private let send: Send
  private let now: @Sendable () -> Date
  private let scopeResolver: CursorQuotaScope
  private let vault: CredentialDatabase?
  private var currentScope: String?

  public init() {
    vault = CredentialDatabase(directory: URL.applicationSupportDirectory.appending(path: "TokenDog/Credentials"))
    scopeResolver = CursorQuotaScope(
      directory: URL.applicationSupportDirectory.appending(path: "TokenDog"))
    desktop = {
      let file = URL.applicationSupportDirectory.appending(
        path: "Cursor/User/globalStorage/state.vscdb")
      return try CursorQuotaCredential.database(file)
    }
    keychain = { try await CursorQuotaCredential.keychain(allowCredentialPrompt: $0) }
    let config = URLSessionConfiguration.ephemeral
    config.httpShouldSetCookies = false
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.timeoutIntervalForResource = 15
    let session = URLSession(
      configuration: config, delegate: CursorNoRedirect(), delegateQueue: nil)
    send = { request in
      let (data, response) = try await session.data(for: request)
      guard let response = response as? HTTPURLResponse, data.count <= 1_048_576 else {
        throw CursorQuotaIssue.incompatible
      }
      return .init(status: response.statusCode, body: data)
    }
    now = { Date.now }
  }

  init(
    desktop: @escaping ReadAccess, keychain: @escaping @Sendable (Bool) async throws -> String?,
    scopeDirectory: URL? = nil, vault: CredentialDatabase? = nil,
    now: @escaping @Sendable () -> Date = { .now }, send: @escaping Send
  ) {
    self.vault = vault
    self.scopeResolver = CursorQuotaScope(directory: scopeDirectory)
    self.desktop = desktop
    self.keychain = keychain
    self.now = now
    self.send = send
  }

  public func fetch(allowCredentialPrompt: Bool = false) async throws -> CursorQuotaReading {
    let cached = try accessVault { try vault?.cursorAccessToken() }
    if let cached {
      do { return try await readQuota(token: cached, invalidSession: .expired) }
      catch let failure as CursorQuotaFailure where failure.issue == .expired {
        try accessVault { try vault?.discardCursorToken(cached) }
      }
    }
    try Task.checkCancellation()
    let token: String
    let invalidSession: CursorQuotaIssue
    var desktopError: CursorQuotaIssue?
    do {
      let value: String?
      do { value = try desktop() } catch {
        value = nil
        desktopError = error as? CursorQuotaIssue ?? .accessDenied
      }
      if let value, value != cached, let claims = try? CursorQuotaCredential.claims(value), claims.expiry > now() {
        token = value
        invalidSession = .expired
      } else if let other = try await keychain(allowCredentialPrompt) {
        token = other
        invalidSession = .expiredKeychain
      } else {
        throw desktopError ?? (value != nil || cached != nil ? .expired : .notSignedIn)
      }
    } catch {
      currentScope = nil
      throw CursorQuotaFailure(issue: error as? CursorQuotaIssue ?? .accessDenied, scope: nil)
    }
    guard token != cached else {
      currentScope = nil
      throw CursorQuotaFailure(issue: invalidSession)
    }
    try Task.checkCancellation()
    do { return try await readQuota(token: token, invalidSession: invalidSession, saveCredential: true) }
    catch let failure as CursorQuotaFailure where failure.issue == invalidSession {
      try accessVault { try vault?.discardCursorToken(token) }
      throw failure
    }
  }

  private func accessVault<T>(_ operation: () throws -> T) throws -> T {
    do { return try operation() }
    catch { throw CursorQuotaFailure(issue: .credentialStorage) }
  }

  private func readQuota(token: String, invalidSession: CursorQuotaIssue, saveCredential: Bool = false) async throws -> CursorQuotaReading {
    let credentials: (subject: String?, expiry: Date)
    do { credentials = try CursorQuotaCredential.claims(token) } catch {
      currentScope = nil
      throw CursorQuotaFailure(issue: invalidSession, scope: nil)
    }
    let scope: String
    do { scope = try scopeResolver.id(for: credentials.subject) } catch {
      currentScope = nil
      throw CursorQuotaFailure(issue: .accessDenied, scope: nil)
    }
    currentScope = scope
    guard credentials.expiry > now() else {
      throw CursorQuotaFailure(issue: invalidSession, scope: scope)
    }
    if saveCredential { try accessVault { try vault?.cacheCursorToken(token) } }
    var bodies = [CursorQuotaEndpoint: Data]()
    var issues = [CursorQuotaIssue]()
    var notices = [String]()
    for endpoint in CursorQuotaEndpoint.allCases {
      try Task.checkCancellation()
      do {
        let response = try await send(endpoint.request(access: token))
        switch response.status {
        case 200..<300: bodies[endpoint] = response.body
        case 401: throw CursorQuotaFailure(issue: invalidSession, scope: scope)
        case 403: throw CursorQuotaIssue.forbidden
        case 429: throw CursorQuotaIssue.rateLimited
        default: throw CursorQuotaIssue.network
        }
      } catch let invalid as CursorQuotaFailure { throw invalid } catch {
        try Task.checkCancellation()
        let issue = error as? CursorQuotaIssue ?? .network
        issues.append(issue)
        notices.append(endpoint.label + " · " + issue.label)
      }
    }
    try Task.checkCancellation()
    guard currentScope == scope else { throw CancellationError() }
    do {
      let transportIssueCount = issues.count
      let result = try CursorQuotaDecoder.decode(bodies, at: now(), issues: &issues)
      for issue in CursorQuotaIssue.allCases where issues.dropFirst(transportIssueCount).contains(issue) {
        notices.append(issue.label)
      }
      return CursorQuotaReading(
        snapshot: result, scope: scope,
        warnings: CursorQuotaIssue.allCases.filter(issues.contains), notices: notices)
    } catch let issue as CursorQuotaIssue {
      throw CursorQuotaFailure(issue: issue, scope: scope)
    }
  }
}

enum CursorQuotaCredential {
  // Never copy this database to a temporary file. readonly_shm also prohibits the
  // native unix VFS from initializing or writing the source's shared-memory index.
  static func database(_ file: URL) throws -> String? {
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    guard file.standardizedFileURL.path == file.resolvingSymlinksInPath().path,
      let resolved = realpath(file.path, nil)
    else { throw CursorQuotaIssue.accessDenied }
    defer { free(resolved) }
    var uri = URLComponents()
    uri.scheme = "file"
    uri.path = String(cString: resolved)
    uri.queryItems = [.init(name: "mode", value: "ro"), .init(name: "readonly_shm", value: "1")]
    guard let path = uri.string else { throw CursorQuotaIssue.accessDenied }
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard
      sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOFOLLOW, nil)
        == SQLITE_OK
    else {
      throw CursorQuotaIssue.accessDenied
    }
    sqlite3_busy_timeout(db, 300)
    guard
      sqlite3_exec(
        db, "PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY", nil, nil,
        nil) == SQLITE_OK
    else {
      throw CursorQuotaIssue.accessDenied
    }
    var query: OpaquePointer?
    defer { sqlite3_finalize(query) }
    guard
      sqlite3_prepare_v2(
        db, "SELECT value FROM ItemTable WHERE key='cursorAuth/accessToken' LIMIT 1", -1, &query,
        nil) == SQLITE_OK
    else {
      throw CursorQuotaIssue.accessDenied
    }
    switch sqlite3_step(query) {
    case SQLITE_DONE: return nil
    case SQLITE_ROW:
      guard sqlite3_column_bytes(query, 0) <= 65536, let raw = sqlite3_column_text(query, 0) else {
        return nil
      }
      let token = String(cString: raw).trimmingCharacters(in: .whitespacesAndNewlines)
      if token.hasPrefix("cursor-safe-storage:") { throw CursorQuotaIssue.encryptedDesktop }
      return token.isEmpty ? nil : token
    default: throw CursorQuotaIssue.accessDenied
    }
  }

  @QuotaKeychain static func keychain(allowCredentialPrompt: Bool) throws -> String? {
    let auth = LAContext()
    auth.interactionNotAllowed = !allowCredentialPrompt
    let query: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword, kSecAttrService: "cursor-access-token",
      kSecMatchLimit: kSecMatchLimitOne, kSecReturnData: true,
      kSecUseAuthenticationContext: auth,
    ]
    var value: CFTypeRef?
    let status = try QuotaKeychain.withInteraction(allowed: allowCredentialPrompt) {
      SecItemCopyMatching(query as CFDictionary, &value)
    }
    switch status {
    case errSecItemNotFound: return nil
    case errSecSuccess:
      guard let data = value as? Data, data.count <= 65536,
        let raw = String(data: data, encoding: .utf8)
      else {
        throw CursorQuotaIssue.accessDenied
      }
      let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
      return token.isEmpty ? nil : token
    default: throw CursorQuotaIssue.accessDenied
    }
  }

  static func claims(_ token: String) throws -> (subject: String?, expiry: Date) {
    let parts = token.split(separator: ".", omittingEmptySubsequences: false)
    guard token.utf8.count <= 65536, parts.count == 3, parts.allSatisfy({ !$0.isEmpty }),
      token.utf8.allSatisfy({
        (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
          || [45, 46, 95].contains($0)
      })
    else { throw CursorQuotaIssue.expired }
    var payload = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(
      of: "_", with: "/")
    payload += String(repeating: "=", count: (4 - payload.utf8.count % 4) % 4)
    guard let bytes = Data(base64Encoded: payload),
      let claims = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
      let expiry = QuotaDecoder.number(claims["exp"])
    else { throw CursorQuotaIssue.expired }
    let sub = (claims["sub"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    let issuer = claims["iss"] as? String ?? ""
    let identity = sub.flatMap { $0.isEmpty ? nil : "\(issuer.utf8.count):\(issuer)\($0)" }
    return (identity, Date(timeIntervalSince1970: expiry))
  }
}
