import Foundation
import Testing
import TokenDogCore

@Test func measuredDesktopUsageOutranksBlankCLIForSameSession() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "ledger.sqlite")
    let ledger = try UsageLedger(url: file)
    try ledger.upsert([UsageEvent(id: "cli", source: .devinCLI, sessionID: "shared", input: 0, output: 0),
                       UsageEvent(id: "desktop", source: .devinDesktop, sessionID: "shared", input: 10, output: 20)])
    let service = try TokenDogService(databaseURL: file)
    #expect(try await service.events().map(\.total) == [30])
    try ledger.upsert([UsageEvent(id: "cli", source: .devinCLI, sessionID: "shared", input: 12, output: 21)])
    #expect(try await service.events().map(\.total) == [33])
}

@Test func localServiceImportsResumesRetainsAndClears() async throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
    let data = root.appending(path: "opencode")
    let messages = data.appending(path: "storage/message/ses_example")
    try fm.createDirectory(at: messages, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let file = messages.appending(path: "msg_one.json")
    let content = #"{"id":"msg_one","sessionID":"ses_example","role":"assistant","modelID":"testing","providerID":"example","tokens":{"input":10,"output":3,"reasoning":2,"cache":{"read":8,"write":0},"total":23},"path":{"root":"/synthetic/TokenDog"},"time":{"created":1800000000000,"completed":1800000000100}}"#
    try Data(content.utf8).write(to: file)
    let source = LocalSource(kind: .openCode, url: data)
    let db = root.appending(path: "ledger.sqlite")
    let first = try TokenDogService(databaseURL: db)
    #expect(try await first.refresh(source).imported == 1)
    let resumed = try TokenDogService(databaseURL: db)
    #expect(try await resumed.refresh(source).filesSkipped == 1)
    let events = try await resumed.events()
    #expect(events.map(\.total) == [23])
    #expect(events.first?.output == 5)
    #expect(events.first?.durationMS == 100)
    try fm.removeItem(at: file)
    #expect(try await resumed.refresh(source).missingPreviouslySeen == 1)
    #expect(try await resumed.events() == events)
    try await resumed.clear(source: .openCode)
    #expect(try await resumed.events().isEmpty)
}

@Test func desktopOnlyAcceptsUsageAndDoesNotDistributeAWholeSessionIntoOneHour() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "synthetic.ndjson")
    let content = """
    {"notification":{"sessionUpdate":"agent_message_chunk","metadata":{"input_tokens":999}}}
    {"notification":{"sessionUpdate":"usage_update","_meta":{"cognition.ai/inputTokens":100,"cognition.ai/cachedReadTokens":20,"cognition.ai/outputTokens":5}}}
    {"notification":{"sessionUpdate":"usage_update","_meta":{"cognition.ai/inputTokens":120,"cognition.ai/cachedReadTokens":30,"cognition.ai/outputTokens":7}}}
    """
    try Data(content.utf8).write(to: file)
    let service = try TokenDogService(databaseURL: root.appending(path: "ledger.sqlite"))
    #expect(try await service.refresh(.init(kind: .devinDesktop, url: file)).imported == 1)
    let row = try #require(try await service.events().first)
    #expect(row.input == 90 && row.cacheRead == 30 && row.output == 12)
    #expect(row.total == 132 && row.timestamp == nil)
}
