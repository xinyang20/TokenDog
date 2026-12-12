import Foundation
import SQLite3
import Testing

@testable import TokenDogCore

@Suite("Cursor 三个只读额度接口")
struct CursorQuotaTests {
  private var stamp: Date { Date(timeIntervalSince1970: 1_790_000_000) }
  private func jwt(_ id: String, expires: Int = 1_800_000_000) -> String {
    let data = Data("{\"sub\":\"\(id)\",\"exp\":\(expires)}".utf8)
    return "a."
      + data.base64EncodedString().replacingOccurrences(of: "=", with: "")
      .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_") + ".b"
  }
  private func body(_ json: String) -> Data { Data(json.utf8) }
  private func decode(_ usage: String, _ plan: String, _ sand: String) throws -> QuotaSnapshot {
    var warnings = [CursorQuotaIssue]()
    return try CursorQuotaDecoder.decode(
      [.usage: body(usage), .plan: body(plan), .sand: body(sand)], at: stamp, issues: &warnings)
  }

  @Test func legacyTracksWeeklyAndMissingValuesStaySeparate() throws {
    let usage =
      #"{"enabled":true,"billingCycleStart":"2026-09-01T00:00:00Z","billingCycleEnd":"2026-10-01T00:00:00Z","planUsage":{"autoPercentUsed":0,"apiPercentUsed":44.5,"totalPercentUsed":18}}"#
    let plan = #"{"planInfo":{"includedUsagePeriod":"INCLUDED_USAGE_PERIOD_MONTHLY"}}"#
    let sand =
      #"{"isUnified":false,"hasNonZeroIncludedLimit":true,"usagePercent":13,"nextResetTimestampUtc":"2026-09-28T00:00:00Z"}"#
    let snapshot = try decode(usage, plan, sand)
    #expect(snapshot.metrics.map(\.value) == [0, 44.5, 13])
    #expect(snapshot.windowSamples?.map(\.pool) == [.cursorModels, .otherModels, .grokBot])
    #expect(snapshot.windowSamples?.allSatisfy { $0.origin == .provider && $0.cap == nil } == true)
    #expect(snapshot.metrics[0].reset != snapshot.metrics[2].reset)
    #expect(snapshot.billing?.periodStart == (try Date.ISO8601FormatStyle().parse("2026-09-01T00:00:00Z")))
    #expect(snapshot.billing?.periodEnd == (try Date.ISO8601FormatStyle().parse("2026-10-01T00:00:00Z")))
    #expect(snapshot.billing?.planName == nil)
    let named = try decode(usage, #"{"planInfo":{"planName":" Pro ","includedUsagePeriod":"INCLUDED_USAGE_PERIOD_MONTHLY"}}"#, sand)
    #expect(named.billing?.planName == "Pro")
    let noOther = try decode(
      #"{"planUsage":{"autoPercentUsed":0}}"#, plan,
      #"{"includedLimitZero":true,"usagePercent":90}"#)
    #expect(noOther.windowSamples?.map(\.pool) == [.cursorModels])
    let unchanged = try decode(#"{"planUsage":{"remaining":75,"limit":100}}"#, plan, #"{}"#)
    #expect(unchanged.metrics.map(\.value) == [25])
    #expect(unchanged.windowSamples?.first?.pool == .plan)
  }

  @Test func mergedHasSingleSharedPoolAndDoesNotReuseInvoiceTracksOrTrialEnd() throws {
    let plan =
      #"{"isMerged":true,"planInfo":{"includedUsagePeriod":"INCLUDED_USAGE_PERIOD_WEEKLY","includedUsageResetsAt":"1792752426910"}}"#
    let sand = #"{"isUnified":true,"hasNonZeroIncludedLimit":true,"usagePercent":17}"#
    let snap = try decode(
      #"{"planUsage":{"totalPercentUsed":0,"apiPercentUsed":89},"billingCycleEnd":"1767225600000"}"#,
      plan, sand)
    #expect(snap.metrics.map(\.value) == [17] && snap.windowSamples?.map(\.pool) == [.shared])
    #expect(snap.metrics.first?.reset == Date(timeIntervalSince1970: 1_792_752_426.910))
    let fallback = try decode(#"{"planUsage":{"autoPercentUsed":91}}"#, plan, sand)
    #expect(fallback.metrics.map(\.value) == [17])
    let withoutSand = try decode(#"{"planUsage":{"totalPercentUsed":0}}"#, plan, "{}")
    #expect(withoutSand.metrics.map(\.value) == [0])
    let sandDate = try decode(#"{"planUsage":{"totalPercentUsed":90}}"#, plan,
      #"{"isUnified":true,"usagePercent":18,"nextResetTimestampUtc":"2026-11-07T12:00:00Z"}"#)
    #expect(sandDate.metrics.first?.value == 18)
    #expect(sandDate.metrics.first?.reset == (try Date.ISO8601FormatStyle().parse("2026-11-07T12:00:00Z")))
    #expect(throws: CursorQuotaIssue.self) {
      try decode(#"{"planUsage":{"totalPercentUsed":1}}"#,
        #"{"isMerged":false,"planInfo":{"includedUsagePeriod":"INCLUDED_USAGE_PERIOD_WEEKLY"}}"#, "{}")
    }
    #expect(throws: CursorQuotaIssue.self) {
      try decode(#"{"planUsage":{"apiPercentUsed":89}}"#, plan, #"{}"#)
    }
    let trial = try decode(
      #"{"enabled":false}"#, #"{"isMerged":false}"#,
      #"{"includedLimitZero":true,"usagePercent":50,"sandTrialExpiresAt":"2030-01-01T00:00:00Z","nextResetTimestampUtc":"2026-09-28T00:00:00Z"}"#
    )
    #expect(trial.metrics.first?.label == "Grok Bot（试用）" && trial.metrics.first?.reset == nil)
    #expect(throws: CursorQuotaIssue.self) {
      try decode(#"{"planUsage":{"autoPercentUsed":12}}"#, "{}", "{}")
    }
  }

  private final class AccessBox: @unchecked Sendable {
    private let lock = NSLock()
    private var token: String
    init(_ token: String) { self.token = token }
    func get() -> String { lock.withLock { token } }
    func set(_ next: String) { lock.withLock { token = next } }
  }
  private actor Transport {
    var calls = [URLRequest]()
    var responses: [String: (Int, String)] = [
      "GetCurrentPeriodUsage": (200, #"{"planUsage":{"autoPercentUsed":19}}"#),
      "GetPlanInfo": (200, #"{"planInfo":{"planName":"Pro"}}"#),
      "GetSandUsageStatus": (503, "private-error-must-stay-out"),
    ]
    func call(_ request: URLRequest) -> CursorQuotaResponse {
      calls.append(request)
      let r = responses[request.url!.lastPathComponent]!
      return .init(status: r.0, body: Data(r.1.utf8))
    }
    func change(_ method: String, _ code: Int, _ json: String) { responses[method] = (code, json) }
  }

  @Test func authenticatedRPCOnlyPartialSuccessAndScopeRotation() async throws {
    let box = AccessBox(jwt("account-1"))
    let sink = Transport()
    let clock = stamp
    let client = CursorQuotaClient(
      desktop: { box.get() }, keychain: { _ in throw CursorQuotaIssue.accessDenied },
      now: { clock }, send: { await sink.call($0) })
    let first = try await client.fetch()
    let calls = await sink.calls
    #expect(
      calls.compactMap { $0.url?.lastPathComponent } == CursorQuotaEndpoint.allCases.map(\.rawValue)
    )
    #expect(
      calls.allSatisfy {
        $0.url?.scheme == "https" && $0.url?.host == "api2.cursor.sh" && $0.httpMethod == "POST"
          && $0.httpBody == Data("{}".utf8)
          && $0.value(forHTTPHeaderField: "Connect-Protocol-Version") == "1"
          && $0.url?.path == "/aiserver.v1.DashboardService/" + $0.url!.lastPathComponent
      })
    #expect(first.snapshot.metrics.map(\.value) == [19] && first.warnings == [.network])
    #expect(first.notices.contains { $0.contains("Grok Bot") })
    let bytes = String(decoding: try JSONEncoder().encode(first.snapshot), as: UTF8.self)
    #expect(
      !bytes.contains(box.get()) && !bytes.contains("account-1") && !bytes.contains("private-error")
    )
    box.set(jwt("account-1", expires: 1_810_000_000))
    #expect(try await client.fetch().scope == first.scope)
    box.set(jwt("account-2"))
    let second = try await client.fetch()
    #expect(second.scope != first.scope && !second.scope.contains("account"))
    await sink.change("GetCurrentPeriodUsage", 401, "private account error")
    do {
      _ = try await client.fetch()
      Issue.record("401 must fail")
    } catch let e as CursorQuotaFailure {
      #expect(e.issue == .expired && e.scope == second.scope && !e.issue.canRetainLast)
      #expect(!e.localizedDescription.contains("private account error"))
    }
  }

  @Test func officialWithdrawalProducesASavableEmptyObservationBeforeNetworkFailure() async throws {
    let transport = Transport()
    let clock = stamp
    let token = jwt("same-account")
    let client = CursorQuotaClient(desktop: { token }, keychain: { _ in nil }, now: { clock },
                                   send: { await transport.call($0) })
    await transport.change("GetCurrentPeriodUsage", 200, #"{"planUsage":{"autoPercentUsed":5,"apiPercentUsed":22}}"#)
    await transport.change("GetSandUsageStatus", 200, #"{"isUnified":false,"usagePercent":15}"#)
    let before = try await client.fetch()
    #expect(before.snapshot.windowSamples?.map(\.pool) == [.cursorModels, .otherModels, .grokBot])
    await transport.change("GetCurrentPeriodUsage", 200, #"{"enabled":false}"#)
    await transport.change("GetSandUsageStatus", 200, #"{"hasNonZeroIncludedLimit":false}"#)
    let empty = try await client.fetch()
    #expect(empty.scope == before.scope && empty.warnings.isEmpty)
    let persisted = try JSONEncoder().encode(empty.snapshot)
    let latest = try JSONDecoder().decode(QuotaSnapshot.self, from: persisted)
    #expect(latest.metrics.isEmpty && latest.windowSamples?.isEmpty == true)
    for endpoint in CursorQuotaEndpoint.allCases { await transport.change(endpoint.rawValue, 503, "") }
    do {
      _ = try await client.fetch()
      Issue.record("all three endpoints failed")
    } catch let error as CursorQuotaFailure {
      #expect(error.scope == empty.scope && error.issue == .network && error.issue.canRetainLast)
    }
  }

  @Test func confirmedWithdrawalWinsOverAnotherEndpointsFailure() async throws {
    let transport = Transport()
    let clock = stamp
    let token = jwt("partial-withdrawal")
    let client = CursorQuotaClient(desktop: { token }, keychain: { _ in nil }, now: { clock },
                                   send: { await transport.call($0) })
    await transport.change("GetCurrentPeriodUsage", 200, #"{"enabled":false}"#)
    let missingSand = try await client.fetch()
    #expect(missingSand.snapshot.metrics.isEmpty && missingSand.warnings == [.network])
    #expect(missingSand.notices.contains { $0.contains("Grok Bot") })
    await transport.change("GetSandUsageStatus", 200, #"{"isUnified":false,"usagePercent":18}"#)
    #expect(try await client.fetch().snapshot.windowSamples?.map(\.pool) == [.grokBot])
    await transport.change("GetCurrentPeriodUsage", 503, "")
    await transport.change("GetPlanInfo", 503, "")
    await transport.change("GetSandUsageStatus", 200, #"{"includedLimitZero":true}"#)
    let missingIDE = try await client.fetch()
    #expect(missingIDE.snapshot.metrics.isEmpty && missingIDE.snapshot.plan == nil)
    #expect(missingIDE.warnings == [.network] && missingIDE.notices.contains { $0.contains("IDE") })
    await transport.change("GetCurrentPeriodUsage", 200, #"{"planUsage":{"autoPercentUsed":0}}"#)
    await transport.change("GetPlanInfo", 200, #"{"isMerged":false}"#)
    #expect(try await client.fetch().snapshot.windowSamples?.map(\.pool) == [.cursorModels])
  }

  @Test func signedOutAndExpiredNeverMakeRequests() async throws {
    let sink = Transport()
    let clock = stamp
    for (token, expected) in [(nil, .notSignedIn), (jwt("x", expires: 100), .expired)]
      as [(String?, CursorQuotaIssue)]
    {
      let c = CursorQuotaClient(
        desktop: { token }, keychain: { _ in nil }, now: { clock }, send: { await sink.call($0) })
      do {
        _ = try await c.fetch()
        Issue.record("unexpected success")
      } catch let e as CursorQuotaFailure { #expect(e.issue == expected) }
    }
    #expect(await sink.calls.isEmpty)
    let fallback = jwt("from-keychain")
    let c = CursorQuotaClient(
      desktop: { nil }, keychain: { _ in fallback }, now: { clock }, send: { await sink.call($0) })
    #expect(try await c.fetch().snapshot.metrics.count == 1)
  }

  @Test func missingDesktopAccessKeyUsesTheRefreshInteractionPolicy() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "state.vscdb")
    let setup = Process()
    setup.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    setup.arguments = ["-init", "/dev/null", file.path, "CREATE TABLE ItemTable(key TEXT PRIMARY KEY,value TEXT)"]
    try setup.run()
    setup.waitUntilExit()
    try #require(setup.terminationStatus == 0)
    let sink = Transport(), token = jwt("fixture"), clock = stamp
    let client = CursorQuotaClient(desktop: { try CursorQuotaCredential.database(file) }, keychain: { allowed in
      guard allowed else { throw CursorQuotaIssue.accessDenied }
      return token
    }, now: { clock }, send: { await sink.call($0) })
    do { _ = try await client.fetch(); Issue.record("expected passive denial") }
    catch let failure as CursorQuotaFailure { #expect(failure.issue == .accessDenied && failure.scope == nil) }
    #expect(await sink.calls.isEmpty)
    #expect(try await client.fetch(allowCredentialPrompt: true).snapshot.metrics.count == 1)
    #expect(await sink.calls.count == 3)
  }

  @Test func readsOnlyAccessKeyWithoutWritingSourceOrSidecars() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      .resolvingSymlinksInPath()
    defer { try? FileManager.default.removeItem(at: dir) }
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let path = dir.appending(path: "state.vscdb")
    // Cursor owns the WAL connection in another process. A same-process writer
    // would share SQLite's already-writable VFS mapping with the test reader.
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
    process.arguments = ["-batch", "-init", "/dev/null", path.path]
    let input = Pipe()
    process.standardInput = input
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer {
      try? input.fileHandleForWriting.close()
      process.waitUntilExit()
    }
    let ready = dir.appending(path: "ready")
    let setup = """
      PRAGMA journal_mode=WAL;
      CREATE TABLE ItemTable(key TEXT PRIMARY KEY,value TEXT);
      INSERT INTO ItemTable VALUES('cursorAuth/refreshToken','forbidden'),('cursorAuth/accessToken','\(jwt("valid"))');
      .once "\(ready.path)"
      SELECT 1;

      """
    try input.fileHandleForWriting.write(contentsOf: Data(setup.utf8))
    let deadline = Date.now.addingTimeInterval(3)
    while Date.now < deadline && (try? Data(contentsOf: ready).count) != 2 {
      Thread.sleep(forTimeInterval: 0.01)
    }
    try #require((try? Data(contentsOf: ready).count) == 2)
    func contents() throws -> [Data] {
      try ["", "-wal", "-shm"].map { try Data(contentsOf: URL(fileURLWithPath: path.path + $0)) }
    }
    let before = try contents()
    #expect(try CursorQuotaCredential.database(path) == jwt("valid"))
    #expect(try contents() == before)
  }

  @Test func encryptedDesktopRecordFallsBackToKeychain() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      .resolvingSymlinksInPath()
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "state.vscdb")
    let db = try SQLiteConnection(file, flags: SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE)
    try db.execute("""
      CREATE TABLE ItemTable(key TEXT PRIMARY KEY,value TEXT);
      INSERT INTO ItemTable VALUES('cursorAuth/accessToken','cursor-safe-storage:v1:synthetic');
      """)
    let sink = Transport(), clock = stamp
    let desktop: CursorQuotaClient.ReadAccess = { try CursorQuotaCredential.database(file) }
    for (token, expected) in [(nil, CursorQuotaIssue.encryptedDesktop), (jwt("old", expires: 1), .expiredKeychain)] {
      let client = CursorQuotaClient(desktop: desktop, keychain: { _ in token }, now: { clock },
                                     send: { await sink.call($0) })
      do { _ = try await client.fetch(); Issue.record("Expected credential failure") }
      catch let failure as CursorQuotaFailure { #expect(failure.issue == expected) }
    }
    #expect(await sink.calls.isEmpty)
    let valid = jwt("keychain-account")
    let client = CursorQuotaClient(desktop: desktop, keychain: { _ in valid }, now: { clock },
                                   send: { await sink.call($0) })
    #expect(try await client.fetch().snapshot.metrics.count == 1)
    #expect(await sink.calls.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer " + valid })
  }

  @Test func authorizedTokenSurvivesRestartAndNetworkFailure() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let vault = CredentialDatabase(directory: dir), sink = Transport(), clock = stamp
    let valid = jwt("saved")
    let initial = CursorQuotaClient(desktop: { throw CursorQuotaIssue.encryptedDesktop }, keychain: { allowed in
      #expect(allowed)
      return valid
    }, vault: vault, now: { clock }, send: { await sink.call($0) })
    _ = try await initial.fetch(allowCredentialPrompt: true)
    let reopened = CursorQuotaClient(desktop: { Issue.record("Unexpected desktop read"); return nil },
      keychain: { _ in Issue.record("Unexpected Keychain read"); return nil },
      vault: CredentialDatabase(directory: dir), now: { clock }, send: { await sink.call($0) })
    #expect(try await reopened.fetch().snapshot.metrics.count == 1)
    for endpoint in CursorQuotaEndpoint.allCases { await sink.change(endpoint.rawValue, 503, "") }
    await #expect(throws: CursorQuotaFailure.self) { try await reopened.fetch() }
    #expect(try vault.cursorAccessToken() == valid)
    let sealed = try Data(contentsOf: dir.appending(path: "credentials.sqlite"))
    #expect(sealed.range(of: Data(valid.utf8)) == nil && !sealed.starts(with: Data("SQLite format 3".utf8)))
  }

  @Test(arguments: [true, false]) func renewsExpiredOrRejectedCacheOnce(expired: Bool) async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let vault = CredentialDatabase(directory: dir), clock = stamp, sink = Transport()
    let old = jwt("old", expires: expired ? 1 : 1_800_000_000), new = jwt("new")
    try vault.cacheCursorToken(old)
    let client = CursorQuotaClient(desktop: { old }, keychain: { manual in
      #expect(!manual)
      return new
    }, vault: vault, now: { clock }, send: { request in
      if request.value(forHTTPHeaderField: "Authorization") == "Bearer " + old {
        #expect(!expired)
        return .init(status: 401, body: Data())
      }
      return await sink.call(request)
    })
    #expect(try await client.fetch().snapshot.metrics.count == 1)
    #expect(await sink.calls.count == 3)
    try vault.discardCursorToken(old)
    #expect(try vault.cursorAccessToken() == new)
  }

  @Test func sameAccountAcrossInstancesKeepsInstallationScopeButOtherAccountsDoNot() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let clock = stamp
    let transport = Transport()
    func client(_ token: String) -> CursorQuotaClient {
      CursorQuotaClient(
        desktop: { token }, keychain: { _ in nil }, scopeDirectory: dir, now: { clock },
        send: { await transport.call($0) })
    }
    let first = client(jwt("synthetic-one"))
    let second = client(jwt("synthetic-one", expires: 1_810_000_000))
    async let a = first.fetch()
    async let b = second.fetch()
    let values = try await (a, b)
    #expect(values.0.scope == values.1.scope)
    #expect(try await client(jwt("synthetic-two")).fetch().scope != values.0.scope)
    let file = dir.appending(path: "cursor-scope.key")
    #expect(
      try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        == 0o600)
    #expect(try Data(contentsOf: file).count == 32)
    let noSub = CursorQuotaScope(directory: dir)
    #expect(try noSub.id(for: nil) != noSub.id(for: nil))
  }
}
