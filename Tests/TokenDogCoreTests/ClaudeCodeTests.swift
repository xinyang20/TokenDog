import Foundation
import Testing

@testable import TokenDogCore

@Suite("Claude Code 本地用量、计价与订阅额度")
struct ClaudeCodeTests {
  private func folder() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appending(path: "TokenDog-Claude-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  private func assistant(_ session: String, id: String, time: String, model: String = "claude-opus-5", input: Int = 10,
                         output: Int = 20, read: Int = 30, write: Int = 40, short: Int? = 40, long: Int? = 0,
                         entry: String = "cli", sidechain: Bool = false, extra: String = "") -> String {
    let creation = short.map { #","cache_creation":{"ephemeral_5m_input_tokens":\#($0),"ephemeral_1h_input_tokens":\#(long ?? 0)}"# } ?? ""
    return #"{"type":"assistant","sessionId":"\#(session)","timestamp":"\#(time)","cwd":"/synthetic/TokenDog","gitBranch":"main","isSidechain":\#(sidechain),"entrypoint":"\#(entry)","uuid":"u-\#(id)-\#(output)","message":{"id":"\#(id)","model":"\#(model)","role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"synthetic reply"}],"usage":{"input_tokens":\#(input),"output_tokens":\#(output),"cache_read_input_tokens":\#(read),"cache_creation_input_tokens":\#(write)\#(creation)\#(extra)}}}"#
  }

  private func write(_ lines: [String], to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: url)
  }

  @Test func readerKeepsTheMostCompleteCopyAndOnlyMeteringFields() async throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = "11111111-1111-4111-8111-111111111111"
    let file = root.appending(path: "projects/-synthetic-TokenDog/\(session).jsonl")
    try write([
      #"{"type":"user","sessionId":"\#(session)","timestamp":"2026-11-10T01:00:00.000Z","cwd":"/synthetic/TokenDog","message":{"role":"user","content":"private prompt"}}"#,
      assistant(session, id: "msg_a", time: "2026-11-10T01:00:05.000Z", output: 4),
      assistant(session, id: "msg_a", time: "2026-11-10T01:00:05.000Z", input: 0, output: 0, read: 0, write: 0, short: 0),
      assistant(session, id: "msg_a", time: "2026-11-10T01:00:05.000Z", output: 20),
      assistant(session, id: "msg_b", time: "2026-11-10T01:01:00.000Z", model: "claude-opus-4.8[1m]", write: 40, short: 10, long: 30,
                extra: #","output_tokens_details":{"thinking_tokens":7},"speed":"fast","inference_geo":"us""#),
      assistant(session, id: "msg_c", time: "2026-11-10T01:02:00.000Z", model: "claude-haiku-4-5-20251001", write: 9, short: 0, long: 0,
                entry: "claude-desktop-3p", sidechain: true),
      assistant(session, id: "msg_err", time: "2026-11-10T01:03:00.000Z", model: "<synthetic>", input: 0, output: 0),
      #"{"type":"ai-title","sessionId":"\#(session)","aiTitle":"Generated title"}"#,
      #"{"type":"custom-title","sessionId":"\#(session)","customTitle":"Chosen title"}"#,
      #"{"type":"ai-title","sessionId":"\#(session)","aiTitle":"Later generated title"}"#,
      #"{"type":"last-prompt","sessionId":"\#(session)","lastPrompt":"private prompt"}"#,
    ], to: file)
    let result = try ClaudeCodeReader.read(file)
    #expect(result.events.map(\.id) == ["msg_a", "msg_b", "msg_c"])
    let a = result.events[0], b = result.events[1], c = result.events[2]
    #expect(a.output == 20 && a.total == 100 && a.contextTokens == 80 && a.provider == "anthropic")
    #expect(a.cacheWrite1h == 0 && a.billingChannelCode == "claude_unconfirmed")
    #expect(b.model == "claude-opus-4-8" && b.cacheWrite1h == 30 && b.reasoning == 7 && b.serviceMode == "fast+us")
    #expect(c.model == "claude-haiku-4-5" && c.cacheWrite1h == nil && c.contextTokens == nil)
    #expect(c.provider == "third-party" && c.billingChannelCode == "claude_third_party")
    let meta = try #require(result.sessions.first)
    #expect(meta.id == session && meta.title == "Chosen title" && meta.directory == "/synthetic/TokenDog" && meta.gitBranch == "main")
    #expect(meta.startedAt == (try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-11-10T01:00:00.000Z")))
    #expect(result.activity?.phase == .ended)

    let page = try await SessionTranscript.read(source: LocalSource(kind: .claude, url: root), sessionID: session)
    #expect(page.messages.first == TranscriptMessage(role: "user", text: "private prompt"))
    #expect(page.messages.dropFirst().first?.role == "assistant" && page.messages.count == 4)

    let subagent = root.appending(path: "projects/-synthetic-TokenDog/\(session)/subagents/agent-a1.jsonl")
    try write([assistant(session, id: "msg_sub", time: "2026-11-10T01:04:00.000Z", sidechain: true)], to: subagent)
    let child = try ClaudeCodeReader.read(subagent)
    #expect(child.sessions.isEmpty && child.events.map(\.sessionID) == [session])
  }

  @Test func cacheWritesUseTheReportedLifetimeAndPremiumModes() throws {
    let time = try Date.ISO8601FormatStyle().parse("2026-11-14T08:00:00Z")
    var event = UsageEvent(id: "m", source: .claude, sessionID: "s", model: "claude-opus-5", provider: "anthropic",
                           timestamp: time, input: 1_000, output: 500, cacheRead: 2_000, cacheWrite: 3_000)
    event.cacheWrite1h = 1_000
    let catalog = PriceBook.updates.snapshot()
    let split = try #require(PriceBook.codedValuation(event, catalog: catalog).estimate)
    #expect(split.amount == Decimal(string: "0.0410")! && split.tierCode == "official")
    event.cacheWrite1h = nil
    let assumed = try #require(PriceBook.codedValuation(event, catalog: catalog).estimate)
    #expect(assumed.amount == Decimal(string: "0.03725")! && assumed.cacheWriteDefault == .fiveMinutes)
    event.cacheWrite1h = 0
    event.serviceMode = "us"
    #expect(PriceBook.codedValuation(event, catalog: catalog).estimate?.amount == Decimal(string: "0.040975")!)
    event.serviceMode = "fast"
    #expect(PriceBook.codedValuation(event, catalog: catalog).estimate?.amount == Decimal(string: "0.0745")!)
    let fable = UsageEvent(id: "f", source: .claude, sessionID: "s", model: "claude-fable-5-1", provider: "third-party",
                           timestamp: time, input: 1_000_000, output: 0, cacheRead: 1_000_000, cacheWrite: 0)
    #expect(PriceBook.codedValuation(fable, catalog: catalog).estimate?.amount == Decimal(string: "10.25")!)
  }

  @Test func forkedSessionsKeepEachMessageInTheEarliestSessionAndLedgerRoundTrips() async throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let original = "aaaaaaaa-0000-4000-8000-000000000001", fork = "ffffffff-0000-4000-8000-000000000002"
    let projects = root.appending(path: ".claude/projects/-synthetic-TokenDog")
    try write([assistant(fork, id: "msg_shared", time: "2026-11-10T01:00:00.000Z", output: 5, long: 0),
               assistant(fork, id: "msg_new", time: "2026-11-10T03:00:00.000Z", write: 40, short: 10, long: 30)],
              to: projects.appending(path: "\(fork).jsonl"))
    let source = LocalSource(kind: .claude, url: root.appending(path: ".claude"))
    let db = root.appending(path: "ledger.sqlite")
    let service = try TokenDogService(databaseURL: db)
    #expect(try await service.refresh(source).imported == 2)
    try write([#"{"type":"user","sessionId":"\#(original)","timestamp":"2026-11-10T00:30:00.000Z","cwd":"/synthetic/TokenDog"}"#,
               assistant(original, id: "msg_shared", time: "2026-11-10T01:00:00.000Z", long: 0)],
              to: projects.appending(path: "\(original).jsonl"))
    _ = try await service.refresh(source)
    var owners = Dictionary(uniqueKeysWithValues: try await service.events().map { ($0.id, $0.sessionID) })
    #expect(owners == ["msg_shared": original, "msg_new": fork])
    // A later change to the fork does not take the message back.
    try write([assistant(fork, id: "msg_shared", time: "2026-11-10T01:00:00.000Z", output: 5, long: 0),
               assistant(fork, id: "msg_new", time: "2026-11-10T03:00:00.000Z", write: 40, short: 10, long: 30),
               assistant(fork, id: "msg_more", time: "2026-11-10T03:05:00.000Z")],
              to: projects.appending(path: "\(fork).jsonl"))
    _ = try await service.refresh(source)
    let reopened = try TokenDogService(databaseURL: db)
    let events = try await reopened.events()
    owners = Dictionary(uniqueKeysWithValues: events.map { ($0.id, $0.sessionID) })
    #expect(owners == ["msg_shared": original, "msg_new": fork, "msg_more": fork])
    #expect(events.first { $0.id == "msg_new" }?.cacheWrite1h == 30)
    // A fork copied before the message finished streaming never lowers the reading.
    #expect(events.first { $0.id == "msg_shared" }?.output == 20)
  }

  @Test func ledgerKeepsMessagesAfterClaudeCodeCompactsOrDeletesTranscripts() async throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let session = "cccccccc-0000-4000-8000-000000000003"
    let file = root.appending(path: ".claude/projects/-synthetic-TokenDog/\(session).jsonl")
    try write([assistant(session, id: "msg_1", time: "2026-03-10T01:00:00.000Z"),
               assistant(session, id: "msg_2", time: "2026-03-10T01:05:00.000Z")], to: file)
    let source = LocalSource(kind: .claude, url: root.appending(path: ".claude"))
    let service = try TokenDogService(databaseURL: root.appending(path: "ledger.sqlite"))
    _ = try await service.refresh(source)
    // Compaction rewrites the transcript in place without earlier turns.
    try write([assistant(session, id: "msg_3", time: "2026-03-11T01:00:00.000Z")], to: file)
    _ = try await service.refresh(source)
    #expect(try await service.events().map(\.id).sorted() == ["msg_1", "msg_2", "msg_3"])
    try FileManager.default.removeItem(at: file)
    let report = try await service.refresh(source)
    #expect(report.missingPreviouslySeen == 1)
    #expect(try await service.events().count == 3)
  }

  @Test func statsCacheRestoresOnlyDaysWithoutTranscripts() async throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let home = root.appending(path: ".claude")
    let stats = #"{"version":4,"lastComputedDate":"2026-06-21","dailyModelTokens":[{"date":"2026-03-15","tokensByModel":{"claude-opus-4-6":1000,"claude-haiku-4-5-20251001":50}},{"date":"2026-04-12","tokensByModel":{"claude-opus-4-6":200}}],"modelUsage":{"claude-opus-4-6":{"inputTokens":100,"outputTokens":900,"cacheReadInputTokens":5000,"cacheCreationInputTokens":700},"claude-haiku-4-5-20251001":{"inputTokens":0,"outputTokens":0,"cacheReadInputTokens":0,"cacheCreationInputTokens":0}},"dailyActivity":[{"date":"2026-03-15","messageCount":9}]}"#
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try Data(stats.utf8).write(to: home.appending(path: "stats-cache.json"))
    try write([assistant("dddddddd-0000-4000-8000-000000000004", id: "msg_live", time: "2026-07-01T04:00:00.000Z")],
              to: home.appending(path: "projects/-synthetic-TokenDog/dddddddd-0000-4000-8000-000000000004.jsonl"))
    let service = try TokenDogService(databaseURL: root.appending(path: "ledger.sqlite"))
    #expect(try await service.refresh(LocalSource(kind: .claude, url: home)).filesRead == 2)
    let events = Dictionary(uniqueKeysWithValues: try await service.events().map { ($0.id, $0) })
    let opus = try #require(events["stats:2026-03-15:claude-opus-4-6"])
    #expect(opus.input == 100 && opus.output == 900 && opus.cacheRead == nil && opus.model == "claude-opus-4-6")
    #expect(Calendar.current.component(.hour, from: try #require(opus.timestamp)) == 12)
    #expect(events["stats:2026-03-15:claude-haiku-4-5-20251001"]?.total == 50)
    #expect(events["stats:2026-04-12:claude-opus-4-6"]?.input == 20 && events["stats:2026-04-12:claude-opus-4-6"]?.output == 180)
    let cache = try #require(events["stats:cache:claude-opus-4-6"])
    #expect(cache.timestamp == nil && cache.cacheRead == 5000 && cache.cacheWrite == 700 && cache.total == 5700)
    #expect(events["stats:cache:claude-haiku-4-5-20251001"] == nil && events["msg_live"] != nil)
    let ledger = try UsageLedger(url: root.appending(path: "ledger.sqlite"))
    let requests = try ledger.read { () -> Int in
      let q = try ledger.readDB.statement("SELECT sum(requests) FROM hourly WHERE source='claude'")
      _ = try q.next()
      return q.integer(0) ?? 0
    }
    #expect(requests == 1)

    // A day that still has transcripts is never restored again, and its cache totals are not trusted.
    let covered = try ClaudeStatsCache.read(home.appending(path: "stats-cache.json"), coveredDays: ["2026-04-12"])
    #expect(covered.events.map(\.id) == ["stats:2026-03-15:claude-haiku-4-5-20251001", "stats:2026-03-15:claude-opus-4-6"])
  }

  @Test func desktopAndXDGRootsFollowTheReferenceLayout() throws {
    let home = try folder()
    defer { try? FileManager.default.removeItem(at: home) }
    let fm = FileManager.default
    let support = home.appending(path: "Library/Application Support")
    for path in [".claude/projects", ".config/claude/projects",
                 "Claude/local-agent-mode-sessions/a/b/local_1/.claude/projects",
                 "Claude/local-agent-mode-sessions/a/b/agent/local_2/.claude/transcripts",
                 "Claude/local-agent-mode-sessions/a/b/local_1/outputs/x/.claude/projects",
                 "Claude-3p/claude-code-sessions/c/d/e/.claude/projects"] {
      let base = path.hasPrefix(".") ? home : support
      try fm.createDirectory(at: base.appending(path: path), withIntermediateDirectories: true)
    }
    let roots = ClaudeRoots.companions(for: home.appending(path: ".claude").resolvingSymlinksInPath(), home: home, environment: [:])
    #expect(roots.map { $0.path.replacingOccurrences(of: home.standardizedFileURL.path, with: "~") }.sorted() == [
      "~/.config/claude/projects",
      "~/Library/Application Support/Claude/local-agent-mode-sessions/a/b/agent/local_2/.claude/transcripts",
      "~/Library/Application Support/Claude/local-agent-mode-sessions/a/b/local_1/.claude/projects",
      "~/Library/Application Support/Claude-3p/claude-code-sessions/c/d/e/.claude/projects",
    ].sorted())
    #expect(ClaudeRoots.companions(for: home.appending(path: ".claude"), home: home, environment: ["CLAUDE_CONFIG_DIR": "/elsewhere"]).isEmpty)
    #expect(ClaudeRoots.companions(for: home.appending(path: "other"), home: home, environment: [:]).isEmpty)
  }

  @Test func subscriptionCandidatesExcludeThirdPartyInference() throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let ledger = try UsageLedger(url: root.appending(path: "ledger.sqlite"))
    let time = try Date.ISO8601FormatStyle().parse("2026-11-14T08:10:00Z")
    try ledger.upsert([
      UsageEvent(id: "a", source: .claude, sessionID: "s", model: "claude-opus-5", provider: "anthropic", timestamp: time,
                 input: 1, output: 2, cacheRead: 3, cacheWrite: 0),
      UsageEvent(id: "b", source: .claude, sessionID: "s", model: "claude-opus-5", provider: "third-party", timestamp: time,
                 input: 100, output: 200, cacheRead: 0, cacheWrite: 0),
    ])
    let usage = try ledger.subscriptionUsage(plan: .claude, interval: DateInterval(start: time.addingTimeInterval(-3600), duration: 7200))
    #expect(usage.primary.tokens == 6 && usage.primary.requests == 1 && usage.status == .unattributable)
  }

  @Test func usageResponseMapsWindowsExtraUsageAndPlan() throws {
    let at = Date(timeIntervalSince1970: 1_790_000_000)
    let body = Data(#"{"five_hour":{"utilization":37.5,"resets_at":"2026-11-14T10:00:00Z"},"seven_day":{"utilization":12,"resets_at":"2026-11-18T00:00:00Z"},"seven_day_opus":null,"seven_day_sonnet":{"utilization":3,"resets_at":null},"limits":[{"kind":"weekly_scoped","percent":61,"resets_at":"2026-11-18T00:00:00Z","scope":{"model":{"display_name":"Fable"}}},{"kind":"weekly_scoped","percent":3,"scope":{"model":{"display_name":"Sonnet"}}}],"extra_usage":{"is_enabled":true,"monthly_limit":5000,"used_credits":1234,"utilization":24.68}}"#.utf8)
    let snap = try ClaudeUsageDecoder.decode(body, at: at, plan: "Claude Max 20x")
    #expect(snap.windowSamples?.map(\.windowKey) == ["five_hour", "seven_day", "seven_day_sonnet", "scoped/fable"])
    #expect(snap.windowSamples?.map(\.cycle) == [.fiveHours, .weekly, .weekly, .weekly])
    #expect(snap.windowSamples?.allSatisfy { $0.plan == .claude && $0.pool == .plan } == true)
    #expect(snap.metrics.map(\.label) == ["5 小时", "本周", "本周 · Sonnet", "本周 · Fable", "额外用量", "额外用量月上限"])
    #expect(snap.metrics.map(\.value) == [37.5, 12, 3, 61, 12.34, 50])
    #expect(snap.metrics[0].reset == (try Date.ISO8601FormatStyle().parse("2026-11-14T10:00:00Z")))
    let samples = SubscriptionWindowSample.sourceSamples(snap, provider: "claude", scope: "scope")
    #expect(samples.count == 4 && samples.allSatisfy { $0.scope == "scope" && $0.origin == .provider })
    #expect(ClaudeUsageDecoder.planLabel(subscription: "max", tier: "default_claude_max_5x", organizationType: nil) == "Claude Max 5x")
    #expect(ClaudeUsageDecoder.planLabel(subscription: nil, tier: nil, organizationType: "claude_pro") == "Claude Pro")
    #expect(throws: ClaudeQuotaIssue.incompatible) { try ClaudeUsageDecoder.decode(Data(#"{"other":1}"#.utf8), at: at, plan: nil) }
    #expect(throws: ClaudeQuotaIssue.unavailable) {
      try ClaudeUsageDecoder.decode(Data(#"{"five_hour":null,"extra_usage":{"is_enabled":false}}"#.utf8), at: at, plan: nil)
    }
    let keychain = Data(#"{"claudeAiOauth":{"accessToken":"sk-ant-oat01-synthetic","refreshToken":"must-not-be-read","expiresAt":1800000000000,"subscriptionType":"pro","rateLimitTier":"default_claude_ai"}}"#.utf8)
    let token = try #require(try ClaudeAccessToken.parse(keychain))
    #expect(token.token == "sk-ant-oat01-synthetic" && token.expiresAt == Date(timeIntervalSince1970: 1_800_000_000))
    #expect(!String(decoding: try JSONEncoder().encode(token), as: UTF8.self).contains("must-not-be-read"))
  }

  private final class Transport: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [Int]
    private(set) var requests: [URLRequest] = []
    init(_ statuses: [Int]) { queue = statuses }
    func next(_ request: URLRequest) -> ClaudeQuotaResponse {
      lock.withLock {
        requests.append(request)
        let status = queue.isEmpty ? 200 : queue.removeFirst()
        return .init(status: status, body: Data(#"{"five_hour":{"utilization":20,"resets_at":"2026-11-14T10:00:00Z"}}"#.utf8), retryAfter: nil)
      }
    }
  }

  @Test func clientReusesTheVaultTokenAndFallsBackToClaudeCodeCache() async throws {
    let root = try folder()
    defer { try? FileManager.default.removeItem(at: root) }
    let vault = CredentialDatabase(directory: root.appending(path: "Credentials"))
    let now = Date(timeIntervalSince1970: 1_790_000_000)
    let stale = ClaudeAccessToken(token: "old", expiresAt: now.addingTimeInterval(3600), subscriptionType: "pro", rateLimitTier: nil)
    let fresh = ClaudeAccessToken(token: "new", expiresAt: now.addingTimeInterval(3600), subscriptionType: "max", rateLimitTier: "default_claude_max_20x")
    try vault.cacheClaudeToken(stale)
    let transport = Transport([401, 200])
    let reads = Transport([])
    let client = ClaudeQuotaClient(
      keychain: { _ in _ = reads.next(URLRequest(url: URL(string: "keychain:")!)); return fresh },
      account: { ClaudeLocalAccount(accountID: "acct", organizationID: "org", organizationType: "claude_max", cachedUsage: nil, cachedAt: nil) },
      scopeDirectory: root, vault: vault, now: { now }, send: { transport.next($0) })
    let reading = try await client.fetch()
    #expect(reading.snapshot.plan == "Claude Max 20x" && !reading.fromClaudeCodeCache && reads.requests.count == 1)
    #expect(transport.requests.map { $0.value(forHTTPHeaderField: "Authorization") } == ["Bearer old", "Bearer new"])
    #expect(transport.requests.allSatisfy {
      $0.httpMethod == "GET" && $0.url?.absoluteString == "https://api.anthropic.com/api/oauth/usage"
        && $0.value(forHTTPHeaderField: "anthropic-beta") == "oauth-2025-04-20"
    })
    #expect(try vault.claudeAccessToken() == fresh)
    _ = try await client.fetch()
    #expect(reads.requests.count == 1 && transport.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer new")

    // The same rejected token from the keychain is not retried; Claude Code's cached response is shown instead.
    let rejected = Transport([401, 401])
    let cache = Data(#"{"five_hour":{"utilization":55,"resets_at":"2026-11-14T10:00:00Z"}}"#.utf8)
    let offline = ClaudeQuotaClient(
      keychain: { _ in fresh },
      account: { ClaudeLocalAccount(accountID: "acct", organizationID: "org", organizationType: "claude_pro", cachedUsage: cache, cachedAt: now.addingTimeInterval(-300)) },
      scopeDirectory: root, vault: vault, now: { now }, send: { rejected.next($0) })
    let cached = try await offline.fetch()
    #expect(cached.fromClaudeCodeCache && cached.warning == .expired && cached.snapshot.metrics.first?.value == 55)
    #expect(cached.snapshot.observedAt == now.addingTimeInterval(-300) && cached.scope == reading.scope)
    #expect(try rejected.requests.count == 1 && vault.claudeAccessToken() == nil)

    let recent = ClaudeQuotaClient(
      keychain: { _ in Issue.record("A recent Claude Code reading must not read the keychain"); return fresh },
      account: { ClaudeLocalAccount(accountID: "acct", organizationID: "org", organizationType: "claude_pro", cachedUsage: cache, cachedAt: now.addingTimeInterval(-60)) },
      scopeDirectory: root, vault: vault, now: { now }, send: { rejected.next($0) })
    let shared = try await recent.fetch()
    #expect(shared.fromClaudeCodeCache && shared.warning == nil && shared.snapshot.plan == "Claude Pro" && rejected.requests.count == 1)

    let locked = ClaudeQuotaClient(keychain: { _ in throw ClaudeQuotaIssue.keychainLocked }, account: { nil },
                                   scopeDirectory: root, vault: vault, now: { now }, send: { rejected.next($0) })
    await #expect(throws: ClaudeQuotaFailure.self) { try await locked.fetch() }
  }
}
