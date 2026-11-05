import Foundation
import Testing
@testable import TokenDogCore

struct SessionProjectTests {
  @Test func expandedSessionListsOnlyContributingProjectsAndFiltersTheirRequests() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "usage.sqlite")
    let ledger = try UsageLedger(url: file)
    let start = Date(timeIntervalSince1970: 3600 * 500_000)
    func event(_ id: String, _ seconds: Double, _ project: String?, _ tokens: Int?,
               model: String = "selected", provider: String = "deepseek",
               source: SourceKind = .openCode, session: String = "shared") -> UsageEvent {
      UsageEvent(id: id, source: source, sessionID: session, project: project, model: model,
                 provider: provider, timestamp: start.addingTimeInterval(seconds), reportedTotal: tokens)
    }
    try ledger.upsert([
      event("before", 9, "A", 99), event("partial", 10, "A", 11),
      event("whole", 3600, "B", 20), event("unknown-project", 7200, nil, nil),
      event("end", 7230, "C", 499), event("wrong-model", 3601, "C", 55, model: "other"),
      event("wrong-channel", 3602, "C", 56, provider: "opencode-go"),
      event("same-id-other-source", 3600, "A", 999, source: .dsh),
      event("same-project-other-session", 3600, "B", 888, session: "another"),
    ])
    try ledger.setProjectAliases(["A": "别名"])
    let service = try TokenDogService(databaseURL: file)
    let range = DateInterval(start: start.addingTimeInterval(10), end: start.addingTimeInterval(7230))
    let filter = LedgerFilter(interval: range, model: "selected", provider: "DeepSeek API")
    let rows = try await service.sessionProjects(source: .openCode, id: "shared", filter: filter)
    #expect(rows.map(\.key) == ["B", "alias:别名", ""])
    #expect(rows.map(\.displayName) == ["B", "别名", "未归属"])
    #expect(rows.map(\.totals.tokens) == [20, 11, 0])
    #expect(rows.map(\.totals.known) == [1, 1, 0])
    #expect(rows.allSatisfy { $0.sessionCount == 1 && $0.sources == [.openCode] })
    let session = try #require(try await service.session(source: .openCode, id: "shared", filter: filter))
    #expect(rows.map(\.totals.tokens).reduce(0, +) == session.totals.tokens)
    let searched = try await service.sessions(filter, search: "别名")
    let matchingFolder = try #require(searched.first { $0.metadata.source == .openCode && $0.metadata.id == "shared" })
    #expect(matchingFolder.totals.tokens == session.totals.tokens)
    #expect(matchingFolder.totals.events == 3)
    var selected = filter
    for (row, expectedID) in zip(rows, ["whole", "partial", "unknown-project"]) {
      selected.project = row.key
      let details = try await service.details(source: .openCode, sessionID: "shared", filter: selected)
      #expect(details.map(\.event.id) == [expectedID])
      let selectedRows = try await service.sessionProjects(source: .openCode, id: "shared", filter: selected)
      #expect(selectedRows.map(\.key) == [row.key])
    }
    selected.project = nil
    selected.source = .dsh
    #expect(try await service.sessionProjects(source: .openCode, id: "shared", filter: selected).isEmpty)
    #expect(try await service.sessionProjects(source: .dsh, id: "shared").map(\.totals.tokens) == [999])
    #expect(try await service.sessionProjects(source: .openCode, id: "missing").isEmpty)
  }
}
