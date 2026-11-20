import Foundation
import SQLite3
import Testing

@testable import TokenDogCore

@Suite("持久化估值、小时汇总与分页查询")
struct LedgerQueryTests {
  private func fixture(_ work: (UsageLedger, URL) throws -> Void) throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appending(path: "ledger.sqlite")
    try work(UsageLedger(url: url), url)
  }

  @Test func menuChoicesRespectThePeriodAndFamilySelectionIncludesAllEfforts() throws {
    try fixture { ledger, _ in
      let t = Date(timeIntervalSince1970: 1_793_836_800)
      let period = DateInterval(start: t, duration: 3600)
      func event(_ id: String, _ model: String, _ seconds: Double, _ project: String) -> UsageEvent {
        UsageEvent(id: id, source: .openCode, sessionID: id, project: project, model: model,
                   timestamp: t.addingTimeInterval(seconds), input: 10, output: 5)
      }
      try ledger.upsert([event("a","claude-opus-5-5-medium",0,"/new"), event("b","claude-opus-5-5-thinking-high",10,"/new"),
                         event("c","gpt-6-astra",3600,"/old"), event("d","claude-opus-5-5",-1,"/old")])
      let menu = try ledger.filterChoices(in: period)
      #expect(menu[.model]?.map(\.key) == ["claude-opus-5-5"])
      #expect(menu[.model]?.first?.lastActive == t.addingTimeInterval(10))
      #expect(menu[.project]?.count == 1)
      #expect(try ledger.filterChoices(in: nil)[.project]?.count == 2)
      #expect(try ledger.totals(.init(interval: period, modelFamily: "claude-opus-5-5")).tokens == 30)
      #expect(try ledger.totals(.init(modelFamily: "claude-opus-5-5")).events == 3)
      #expect(try ledger.totals(.init(model: "claude-opus-5-5-medium")).events == 1)
      #expect(FilterModel.family("grok-4.7-high-fast") == "grok-4.7-fast")
      #expect(FilterModel.vendor("custom:gpt-6-astra-0") == "OpenAI")
    }
  }

  @Test func outcomesCountOnlyReportedResultsWithinTheSelection() throws {
    try fixture { ledger, _ in
      let t = Date(timeIntervalSince1970: 1_793_836_800)
      func event(_ id: String, _ source: SourceKind, _ seconds: Double, _ outcome: RequestOutcome?) -> UsageEvent {
        UsageEvent(id: id, source: source, sessionID: "s", model: "glm-5.3", timestamp: t.addingTimeInterval(seconds),
                   input: 10, output: 5, outcome: outcome)
      }
      try ledger.upsert([event("a", .openCode, 0, .completed), event("b", .openCode, 10, .failed), event("c", .zcode, 20, .cancelled),
                         event("d", .zcode, 30, .failed), event("e", .codex, 40, nil), event("f", .openCode, 7200, .failed)])
      let hour = try ledger.outcomes(.init(interval: DateInterval(start: t, duration: 3600)))
      #expect(hour == LedgerOutcomeCounts(completed: 1, failed: 2, cancelled: 1))
      #expect(hour.reported == 4)
      #expect(try ledger.outcomes(.init(source: .openCode)) == LedgerOutcomeCounts(completed: 1, failed: 2))
      #expect(try ledger.outcomes(.init(source: .codex)).reported == 0)
    }
  }

  @Test func correctionMovesHourAndUnknownDoesNotBecomeZero() throws {
    try fixture { ledger, _ in
      let at = Date(timeIntervalSince1970: 1_793_836_800)
      func row(_ id: String, _ delta: Double?, _ tokens: Int?, _ project: String) -> UsageEvent {
        UsageEvent(
          id: id, source: .codex, sessionID: "s", project: project, model: "gpt-6.1-sol",
          timestamp: delta.map { at.addingTimeInterval($0) }, input: tokens, output: tokens,
          cacheRead: 0, cacheWrite: 0,
          durationMS: 1000, firstTokenMS: 80)
      }
      try ledger.upsert([
        row("a", 0, 10, "/original"), row("b", 10, 0, "/original"),
        row("unknown", nil, nil, "/unknown"),
      ])
      try ledger.upsert([row("a", 3600, 20, "/new")])
      let all = try ledger.totals()
      #expect(all.events == 3 && all.known == 2 && all.tokens == 40)
      #expect(all.pricedEvents == 2 && all.pricedTokens == 40 && all.usd > 0)
      let hourly = try ledger.series(bucket: .hour)
      #expect(hourly.count == 2 && hourly.map(\.totals.tokens) == [0, 40])
      let partial = LedgerFilter(
        interval: DateInterval(start: at.addingTimeInterval(2), end: at.addingTimeInterval(3600)))
      #expect(try ledger.totals(partial).events == 1)
      #expect(try ledger.series(partial, bucket: .hour).count == 1)
      let dashboard = try ledger.dashboard()
      #expect(
        dashboard.totals.tokens == 40 && dashboard.sessionCount == 1 && dashboard.projectCount == 3)
      #expect(dashboard.medianFirstTokenMS == 80)
      #expect(try ledger.groups(.project).map(\.totals.tokens).reduce(0, +) == 40)
      #expect(try ledger.details(source: .codex, sessionID: "s", limit: 1).first?.event.id == "a")
      #expect(
        try ledger.details(source: .codex, sessionID: "s", limit: 1, offset: 1).first?.event.id
          == "b")
      #expect(try ledger.details(source: .codex, sessionID: "s", limit: 1).first?.estimate != nil)
      try ledger.clear(source: .codex)
      #expect(try ledger.totals().events == 0)
      #expect(try ledger.sessions().isEmpty)
    }
  }

  @Test func metadataBackfillsWithoutOverwritingMeasuredModels() throws {
    try fixture { ledger, _ in
      let t = Date(timeIntervalSince1970: 1_793_836_800)
      try ledger.upsert([
        UsageEvent(
          id: "a", source: .codex, sessionID: "s", timestamp: t, input: 10, output: 5, cacheRead: 0),
        UsageEvent(
          id: "b", source: .codex, sessionID: "s", model: "other", timestamp: t, input: 4,
          output: 1, cacheRead: 0),
      ])
      let m = SessionMetadata(
        source: .codex, id: "s", title: "示例任务", project: "git:test/sample", projectName: "示例项目",
        parentID: "parent", role: "subagent", model: "gpt-6.1-sol")
      try ledger.syncSessions([m], source: .codex)
      try ledger.syncSessions([m], source: .codex)
      let groups = try ledger.groups(.project)
      #expect(
        groups.count == 1 && groups[0].key == "git:test/sample" && groups[0].displayName == "示例项目")
      let session = try #require(ledger.sessions(search: "示例任务").first)
      #expect(session.metadata.parentID == "parent" && session.totals.tokens == 20)
      let rows = try ledger.details(source: .codex, sessionID: "s")
      #expect(rows.first { $0.event.id == "a" }?.priceStatus == .priced)
      #expect(rows.first { $0.event.id == "b" }?.priceStatus == .unpriced)
      #expect(try ledger.totals().pricedTokens == 15)
      let raw = try ledger.events()
      #expect(raw.first { $0.id == "a" }?.model == nil)
      try ledger.setProjectAliases(["git:test/sample": "别名"])
      #expect(try ledger.groups(.project).first?.displayName == "别名")
    }
  }

  @Test func devinToolCombinesSourcesAfterDeduplicationAndKeepsSessionAndPriceRoutes() throws {
    try fixture { ledger, _ in
      let start = Date(timeIntervalSince1970: 1_793_836_800)
      let period = DateInterval(start: start, duration: 3600)
      func row(_ source: SourceKind, _ session: String, _ input: Int) -> UsageEvent {
        UsageEvent(id: source.rawValue + "/" + session, source: source, sessionID: session,
                   model: "gpt-6-sol", provider: source == .devinCLI ? "devin" : nil,
                   timestamp: start.addingTimeInterval(Double(input)), input: input, output: 0, cacheRead: 0, cacheWrite: 0)
      }
      try ledger.upsert([row(.devinDesktop, "shared", 90), row(.devinCLI, "shared", 20),
                         row(.devinDesktop, "desktop", 30), row(.devinCLI, "cli", 10), row(.codex, "other", 100)])
      let filter = LedgerFilter(interval: period, source: .devinCLI, includesToolSources: true)
      let groups = try ledger.groups(.source, filter: filter)
      let group = try #require(groups.first)
      #expect(groups.count == 1 && group.key == SourceKind.devinCLI.rawValue)
      #expect(group.sources == [.devinCLI] && group.sessionCount == 3)
      #expect(group.totals.events == 3 && group.totals.tokens == 60)
      #expect(group.lastActive == start.addingTimeInterval(30))
      #expect(try ledger.totals(.init(source: .devinDesktop)).tokens == 30)
      let choices = try ledger.filterChoices(in: period)
      #expect(Set(choices[.source, default: []].map(\.key)) == ["devinCLI", "codex"])
      let series = try ledger.series(filter, bucket: .hour, by: .source)
      #expect(series.map(\.key) == ["devinCLI"] && series.first?.totals.tokens == 60)
      let matrix = try ledger.sourceModels(filter)
      let model = try #require(matrix.first)
      #expect(matrix.count == 1 && model.source == .devinCLI && model.totals.tokens == 60)
      #expect(model.routes.map(\.source) == [.devinCLI, .devinDesktop])
      #expect(model.routes.map(\.provider) == ["devin", nil])
      #expect(model.routes.map(\.lastActive) == [start.addingTimeInterval(20), start.addingTimeInterval(30)])
      #expect(try ledger.session(source: .devinDesktop, id: "desktop", filter: filter)?.totals.tokens == 30)
      #expect(try ledger.details(filter: filter).map(\.event.source).filter { $0 == .devinDesktop }.count == 1)
      let window = try ledger.subscriptionUsage(plan: .devin, interval: period)
      #expect(window.tools.count == 1 && window.tools["devinCLI"]?.tokens == 60)
      #expect(window.unattributed.tokens == 60)
    }
  }

  @Test func devinPriorityAndCursorReviewAreReflectedInAllAggregates() throws {
    try fixture { ledger, url in
      let d = UsageEvent(id: "d", source: .devinDesktop, sessionID: "session", input: 20, output: 5)
      let zero = UsageEvent(id: "c", source: .devinCLI, sessionID: "session", input: 0, output: 0)
      try ledger.upsert([d, zero])
      #expect(try ledger.totals().tokens == 25)
      try ledger.upsert([
        UsageEvent(id: "c", source: .devinCLI, sessionID: "session", input: 15, output: 3)
      ])
      #expect(try ledger.totals().tokens == 18)
      #expect(try ledger.totals(.init(source: .devinDesktop)).events == 0)
      try ledger.clear(source: .devinCLI)
      #expect(try ledger.totals().tokens == 25)
      let dir = url.deletingLastPathComponent()
      let cache = dir.appending(path: "usage.json")
      let csv = dir.appending(path: "usage.csv")
      try
        #"{"usageEventsDisplay":[{"usageEventId":"a","timestamp":1767225600500,"conversationId":"c","model":"default","tokenUsage":{"inputTokens":4,"outputTokens":2}}]}"#
        .write(to: cache, atomically: true, encoding: .utf8)
      try "Date,Model,Total Tokens\n2026-01-01T00:00:00Z,auto,19\n".write(
        to: csv, atomically: true, encoding: .utf8)
      for file in [cache, csv] {
        try ledger.upsert(CursorReader.read(file), fileKey: "cursor:" + file.path, stamp: "1")
      }
      #expect(
        try ledger.totals(.init(source: .cursor)).tokens == 6 && ledger.cursorPendingCount() == 1)
      try ledger.configureCursor(
        userDirectory: nil, preferredCSV: csv,
        coverage: .init(start: Date(timeIntervalSince1970: 1_767_225_600), duration: 60))
      #expect(
        try ledger.totals(.init(source: .cursor)).tokens == 19 && ledger.cursorPendingCount() == 1)
    }
  }

  @Test func earlierLedgerMigratesIdempotentlyWithRawRecordsIntact() throws {
    try fixture { fresh, url in
      try fresh.upsert(
        [UsageEvent(id: "id", source: .dsh, sessionID: "s", reportedTotal: 23)],
        fileKey: "dsh:/log", stamp: "ok")
      let legacy = try SQLiteConnection(url, flags: SQLITE_OPEN_READWRITE)
      try legacy.execute(
        """
        DROP TABLE hourly; DROP TABLE event_facts; DROP TABLE query_settings; DROP TABLE sessions;
        DROP TABLE cursor_pending; DROP INDEX raw_by_session; PRAGMA user_version=2;
        """)
      for _ in 0..<2 {
        let reopened = try UsageLedger(url: url)
        #expect(
          try reopened.events().count == 1 && reopened.totals().tokens == 23
            && reopened.stamp(for: "dsh:/log") == "ok")
      }
    }
  }

  @Test func readerSeesCommittedReportDuringAnotherWriteTransaction() throws {
    try fixture { ledger, _ in
      try ledger.upsert([UsageEvent(id: "original", source: .codex, sessionID: "thread", reportedTotal: 12)])
      try ledger.db.execute("BEGIN IMMEDIATE")
      defer { try? ledger.db.execute("ROLLBACK") }
      try ledger.db.execute("UPDATE hourly SET tokens=1000")
      #expect(try ledger.totals().tokens == 12)
      #expect(try ledger.dashboard().totals.tokens == 12)
    }
  }
}
