import Darwin
import Foundation
import Testing

@testable import TokenDogCore

struct CodexLiveQuotaTests {
  let now = Date(timeIntervalSince1970: 1_800_000_000)

  @Test func authoritativeSetReplacesRemovedLimitsAndSeparatesUnknownFromExpired() throws {
    let json = #"""
      {"result":{"rateLimits":{"limitId":"retired","primary":{"usedPercent":80}},
         "rateLimitsByLimitId":{
           "current":{"limitName":"Current","primary":{"usedPercent":0,"windowDurationMins":480,"resetsAt":1800003600},
                      "secondary":{"usedPercent":75,"windowDurationMins":45,"resetsAt":1800000000}},
           "new":{"otherWindow":{"usedPercent":null,"windowDurationMins":47}}}}}
      """#
    let reply = try CodexLiveQuota.decode(Data(json.utf8), observedAt: now)
    #expect(reply.windows.count == 3)
    #expect(reply.windows.map(\.limitID) == ["current", "current", "new"])
    #expect(reply.windows[0].displayName == "Current · 8 小时")
    #expect(reply.windows[0].currentPercent(at: now) == 0)
    #expect(reply.windows[1].hasReset(at: now) && reply.windows[1].currentPercent(at: now) == nil)
    #expect(reply.windows[2].usedPercent == nil && !reply.windows[2].hasReset(at: now))
    #expect(reply.snapshot.metrics.map(\.value) == [0])
    #expect(
      reply.snapshot.windowSamples?.allSatisfy { $0.origin == .provider && $0.cap == nil } == true)
    let empty = try CodexLiveQuota.decode(
      Data(#"{"result":{"rateLimitsByLimitId":{}}}"#.utf8), observedAt: now)
    #expect(empty.windows.isEmpty && empty.snapshot.metrics.isEmpty)
    let noSlots = try CodexLiveQuota.decode(
      Data(#"{"result":{"rateLimits":{"primary":null,"secondary":null}}}"#.utf8), observedAt: now)
    #expect(noSlots.windows.isEmpty)
    #expect(throws: CodexRPCFailure.incompatible) {
      try CodexLiveQuota.decode(Data(#"{"result":{"future":42}}"#.utf8), observedAt: now)
    }
  }

  private func stub(_ script: String) throws -> (URL, URL) {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    let file = dir.appending(path: "codex")
    try Data(("#!/bin/sh\n" + script).utf8).write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
    return (dir, file)
  }

  private var handshake: String {
    #"""
    [ "$*" = "-s read-only -a never app-server" ] || exit 17
    IFS= read -r init || exit 18
    case "$init" in *'"method":"initialize"'*) ;; *) exit 19;; esac
    printf '%s\n' '{"id":1,"result":{"userAgent":"stub"}}'
    IFS= read -r notification || exit 20
    case "$notification" in *'"method":"initialized"'*) ;; *) exit 21;; esac
    IFS= read -r quota || exit 22
    case "$quota" in *'"method":"account/rateLimits/read"'*) ;; *) exit 23;; esac
    """# + "\n"
  }

  @Test func RPCRequestsOnlyInitializedRateLimitsAndHandlesAuthAndProtocolErrors() async throws {
    let (dir, cli) = try stub(
      handshake + #"""
        case "$RESPONSE" in
        auth) echo '{"id":2,"error":{"code":-32000,"message":"not logged in: PRIVATE"}}';;
        method) echo '{"id":2,"error":{"code":-32601,"message":"unsupported"}}';;
        normal) echo '{"method":"notice","params":{}}'; echo '{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":2,"windowDurationMins":71}}}}';;
        esac
        """#)
    defer { try? FileManager.default.removeItem(at: dir) }
    let result = try await CodexLiveQuota.fetch(
      executable: cli, environment: ["RESPONSE": "normal"], timeout: 2)
    #expect(result.windows.first?.windowMinutes == 71)
    await #expect(throws: CodexRPCFailure.notLoggedIn) {
      try await CodexLiveQuota.fetch(executable: cli, environment: ["RESPONSE": "auth"], timeout: 2)
    }
    await #expect(throws: CodexRPCFailure.incompatible) {
      try await CodexLiveQuota.fetch(
        executable: cli, environment: ["RESPONSE": "method"], timeout: 2)
    }
    await #expect(throws: CodexRPCFailure.missingExecutable) {
      try await CodexLiveQuota.fetch(
        executable: dir.appending(path: "absent"), environment: [:], timeout: 1)
    }
  }

  @Test(arguments: [true, false]) func timeoutAndCancellationReapWholeProcessGroup(cancel: Bool)
    async throws
  {
    let (dir, cli) = try stub(
      handshake + #"""
        trap '' TERM
        /bin/sleep 30 &
        echo "$$ $!" > "$PID_NOTE"
        wait
        """#)
    defer { try? FileManager.default.removeItem(at: dir) }
    let note = dir.appending(path: "pids")
    let task = Task {
      try await CodexLiveQuota.fetch(
        executable: cli, environment: ["PID_NOTE": note.path], timeout: cancel ? 15 : 0.45)
    }
    for _ in 0..<60 where !FileManager.default.fileExists(atPath: note.path) {
      try await Task.sleep(for: .milliseconds(10))
    }
    let pids = try String(contentsOf: note, encoding: .utf8).split(whereSeparator: \.isWhitespace)
      .compactMap { Int32($0) }
    #expect(pids.count == 2)
    if cancel {
      task.cancel()
      await #expect(throws: CancellationError.self) { try await task.value }
    } else {
      await #expect(throws: CodexRPCFailure.timedOut) { try await task.value }
    }
    for _ in 0..<80 where pids.contains(where: { kill($0, 0) == 0 }) {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(pids.allSatisfy { kill($0, 0) < 0 && errno == ESRCH })
  }

  @Test func latestLocalPacketCanBeEmptyAndCannotMixSlotsRootsOrSameTimestampEvents() async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appending(path: "rollout-a.jsonl")
    let other = dir.appending(path: "rollout-b.jsonl")
    let service = try TokenDogService(databaseURL: dir.appending(path: "ledger.sqlite"))
    let header = #"{"type":"session_meta","payload":{"id":"a","model_provider":"openai"}}"#
    func row(_ second: Int, _ limits: String) -> String {
      let stamp = now.addingTimeInterval(Double(second)).formatted(.iso8601)
      return
        #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"token_count","rate_limits":\#(limits)}}"#
    }
    let both = row(
      0, #"{"limit_id":"first","primary":{"used_percent":41},"secondary":{"used_percent":8}}"#)
    let single = row(0, #"{"limit_id":"second","primary":{"used_percent":0}}"#)
    try Data([header, both, single].joined(separator: "\n").utf8).write(to: file)
    try Data([header, both].joined(separator: "\n").utf8).write(to: other)
    _ = try await service.refresh(LocalSource(kind: .codex, url: file))
    _ = try await service.refresh(LocalSource(kind: .codex, url: other))
    let a = try #require(try await service.codexLatestQuota(sourceRoot: file))
    #expect(a.windows.map(\.limitID) == ["second"])
    #expect(try await service.codexLatestQuota(sourceRoot: other)?.windows.count == 2)
    #expect(try await service.codexLatestQuota(sourceRoot: dir) == nil)
    try Data(
      [header, both, single, row(10, #"{"limit_id":"second","primary":null,"secondary":null}"#)]
        .joined(separator: "\n").utf8
    ).write(to: file)
    _ = try await service.refresh(LocalSource(kind: .codex, url: file))
    let empty = try #require(try await service.codexLatestQuota(sourceRoot: file))
    #expect(empty.windows.isEmpty && empty.observedAt == now.addingTimeInterval(10))
    #expect(try await service.codexQuotaWindows(sourceRoot: file).isEmpty)
    #expect(try await service.codexQuotaHistory(sourceRoot: file).count == 3)
    #expect(try await service.codexLatestQuota(sourceRoot: other)?.windows.count == 2)
    try await service.clear(source: .codex)
    #expect(try await service.codexLatestQuota(sourceRoot: file) == nil)
  }
}
