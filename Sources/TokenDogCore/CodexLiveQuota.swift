import Foundation

public enum CodexRPCFailure: Error, LocalizedError, Equatable, Sendable {
  case missingExecutable, notLoggedIn, timedOut, incompatible, unavailable
  public var errorDescription: String? {
    switch self {
    case .missingExecutable: "未找到 Codex。请安装 Codex CLI 或 ChatGPT 桌面端后重试。"
    case .notLoggedIn: "当前 Codex 账户未登录或授权已失效。请在 Codex 中登录后刷新。"
    case .timedOut: "Codex 读取超时，已关闭本次查询。请稍后刷新。"
    case .incompatible: "当前 Codex 返回的额度协议无法识别。请检查 CLI 版本后重试。"
    case .unavailable: "Codex 暂时未能读取账户额度。请检查 Codex 的连接后重试。"
    }
  }
}

public struct CodexLiveQuotaResult: Sendable {
  public let windows: [CodexQuotaWindow]
  public let snapshot: QuotaSnapshot
  public let bankedResets: CodexBankedResets?
  public internal(set) var credits: CodexCredits?
  var creditAccount: String?
  public init(windows: [CodexQuotaWindow], snapshot: QuotaSnapshot, bankedResets: CodexBankedResets? = nil) {
    self.windows = windows
    self.snapshot = snapshot
    self.bankedResets = bankedResets
  }
}

/// The server may report more available resets than it returns in the detail list.
public struct CodexBankedResets: Sendable {
  private let availableCount: Int
  private let nonExpiringCount: Int
  public let expirations: [Date]

  init?(_ summary: LogFields, observedAt: Date) {
    guard let count = summary.count("availableCount") else { return nil }
    availableCount = count
    var dates: [Date] = []
    var nonExpiring = 0
    var seen = Set<String>()
    for case let credit as LogFields in summary["credits"] as? [Any] ?? [] {
      guard credit.string("status") == "available", credit.string("resetType") == "codexRateLimits",
        let id = credit.string("id"), seen.insert(id).inserted else { continue }
      if let seconds = credit.count("expiresAt") {
        let date = Date(timeIntervalSince1970: Double(seconds))
        if date > observedAt { dates.append(date) }
      } else if credit["expiresAt"] is NSNull {
        nonExpiring += 1
      }
    }
    expirations = dates.sorted()
    nonExpiringCount = nonExpiring
  }

  public func remaining(at now: Date) -> Int {
    max(0, availableCount - expirations.prefix { $0 <= now }.count)
  }

  public func nextExpirations(at now: Date) -> [Date] {
    Array(expirations.lazy.filter { $0 > now }.prefix(min(3, remaining(at: now))))
  }

  public func allRemainingAreNonExpiring(at now: Date) -> Bool {
    let count = remaining(at: now)
    return count > 0 && nonExpiringCount == count
  }
}

extension CodexQuotaWindow {
  public func hasReset(at now: Date = .now) -> Bool { resetsAt.map { $0 <= now } ?? false }
  public func currentPercent(at now: Date = .now) -> Double? {
    hasReset(at: now) ? nil : usedPercent
  }
  public var displayName: String {
    let title = label ?? limitID
    guard let minutes = windowMinutes else { return title + " · " + slot }
    let duration: String
    if minutes.isMultiple(of: 1440) {
      duration = "\(minutes / 1440) 天"
    } else if minutes.isMultiple(of: 60) {
      duration = "\(minutes / 60) 小时"
    } else {
      duration = "\(minutes) 分钟"
    }
    return title + " · " + duration
  }
}

public enum CodexLiveQuota {
  /// Passing nil explicitly selects the Codex account used by the local CLI.
  /// A custom home must be a profile directory selected by the user.
  public static func fetch(codexHome: URL? = nil) async throws -> CodexLiveQuotaResult {
    let inherited = ProcessInfo.processInfo.environment
    var env = inherited
    if let codexHome {
      guard codexHome.isFileURL,
        (try? codexHome.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
      else {
        throw CodexRPCFailure.unavailable
      }
      env["CODEX_HOME"] = codexHome.resolvingSymlinksInPath().standardizedFileURL.path
    }
    let executable = try executable(path: inherited["PATH"])
    return try await fetch(executable: executable, environment: env, timeout: 12)
  }

  static func executable(path: String?) throws -> URL {
    let paths = (path ?? "").split(separator: ":").filter { $0.hasPrefix("/") }.map {
      String($0) + "/codex"
    }
    let bundled = ["ChatGPT", "Codex"].flatMap { name in
      ["codex-cli/CodexCLI.app/Contents/MacOS/codex", "codex-cli/bin/codex", "codex"].map {
        "/Applications/\(name).app/Contents/Resources/" + $0
      }
    }
    for candidate in paths + bundled + ["/opt/homebrew/bin/codex", "/usr/local/bin/codex"] {
      let url = URL(fileURLWithPath: candidate).resolvingSymlinksInPath()
      if FileManager.default.isExecutableFile(atPath: url.path),
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
      {
        return url
      }
    }
    throw CodexRPCFailure.missingExecutable
  }

  static func fetch(executable: URL, environment: [String: String], timeout: TimeInterval)
    async throws -> CodexLiveQuotaResult
  {
    let worker = Task.detached(priority: .utility) {
      let wire = try CodexQuotaRPC(executable: executable, environment: environment)
      defer { wire.shutdown() }
      let data = try wire.rateLimits(timeout: timeout)
      return try decode(data, observedAt: .now)
    }
    return try await withTaskCancellationHandler {
      try await worker.value
    } onCancel: {
      worker.cancel()
    }
  }

  static func decode(_ envelope: Data, observedAt: Date) throws -> CodexLiveQuotaResult {
    guard let object = try? JSONSerialization.jsonObject(with: envelope) as? LogFields,
      let result = object.field("result")
    else { throw CodexRPCFailure.incompatible }
    let base = result.field("rateLimits") ?? result.field("rate_limits")
    let map = result["rateLimitsByLimitId"] ?? result["rate_limits_by_limit_id"]
    let limits: [(String, LogFields)]
    if let map, !(map is NSNull) {
      guard let entries = map as? [String: LogFields] else { throw CodexRPCFailure.incompatible }
      limits = entries.sorted { $0.key < $1.key }
    } else if let base {
      limits = [(base.string("limitId") ?? base.string("limit_id") ?? "codex", base)]
    } else {
      throw CodexRPCFailure.incompatible
    }

    var windows: [CodexQuotaWindow] = []
    var plan = base?.string("planType") ?? base?.string("plan_type")
    for (key, limit) in limits {
      plan = plan ?? limit.string("planType") ?? limit.string("plan_type")
      let id = limit.string("limitId") ?? limit.string("limit_id") ?? key
      let label = limit.string("limitName") ?? limit.string("limit_name")
      let windowFields: Set<String> = [
        "usedPercent", "used_percent", "resetsAt", "resets_at", "windowDurationMins",
        "window_minutes",
      ]
      let slots = limit.keys.filter { key in
        if ["credits", "individualLimit", "individual_limit"].contains(key) { return false }
        return ["primary", "secondary"].contains(key)
          || limit.field(key).map { !windowFields.isDisjoint(with: $0.keys) } == true
      }
      guard
        limit.isEmpty || !slots.isEmpty
          || [
            "limitId", "limit_id", "planType", "plan_type", "credits", "individualLimit",
            "individual_limit",
          ].contains(where: { limit[$0] != nil })
      else { throw CodexRPCFailure.incompatible }
      for slot in slots.sorted() {
        if limit[slot] is NSNull { continue }
        guard let w = limit.field(slot) else { throw CodexRPCFailure.incompatible }
        let raw = (w["usedPercent"] ?? w["used_percent"]) as? NSNumber
        let percent = raw.flatMap { n in
          CFGetTypeID(n) != CFBooleanGetTypeID() && (0...100).contains(n.doubleValue)
            ? n.doubleValue : nil
        }
        let duration = w.count("windowDurationMins") ?? w.count("window_minutes")
        let reset = w.count("resetsAt") ?? w.count("resets_at")
        windows.append(
          .init(
            limitID: id, label: label, slot: slot, usedPercent: percent,
            windowMinutes: duration.flatMap { $0 > 0 ? $0 : nil },
            resetsAt: reset.flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil },
            observedAt: observedAt, provider: "openai"))
      }
    }
    let metrics = windows.compactMap { w in
      w.currentPercent(at: observedAt).map { QuotaMetric(w.displayName, $0, "%", w.resetsAt) }
    }
    let samples = windows.compactMap { w in
      SubscriptionWindowSample.codex(w, scope: "")?.scopedForHistory("", origin: .provider)
    }
    var reading = CodexLiveQuotaResult(
      windows: windows,
      snapshot: .init(observedAt: observedAt, metrics: metrics, plan: plan, windowSamples: samples),
      bankedResets: result.field("rateLimitResetCredits").flatMap { CodexBankedResets($0, observedAt: observedAt) })
    let codex = limits.first { $0.0 == "codex" }?.1
    if let fields = codex?.field("credits") ?? base?.field("credits") {
      reading.credits = CodexCredits(fields)
      reading.creditAccount = result.string("accountId") ?? result.string("account_id")
    }
    return reading
  }
}
