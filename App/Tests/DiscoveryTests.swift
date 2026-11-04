import XCTest
import TokenDogCore
@testable import TokenDog

@MainActor final class DiscoveryTests: XCTestCase {
    func testMergedProjectCanBeRenamedAndRestored() {
        var aliases: [String:String] = [:]
        XCTAssertEqual(DesktopStore.editAliases(&aliases, project: "A", name: "B"), "alias:B")
        XCTAssertEqual(DesktopStore.editAliases(&aliases, project: "A2", name: "B"), "alias:B")
        XCTAssertEqual(DesktopStore.editAliases(&aliases, project: "alias:B", name: "C"), "alias:C")
        XCTAssertEqual(aliases, ["A":"C", "A2":"C"])
        XCTAssertNil(DesktopStore.editAliases(&aliases, project: "alias:C", name: nil))
        XCTAssertTrue(aliases.isEmpty)
    }
    func testDiscoveryDisablesMissingSourcesAndLiveFileArrivesWithinTenSeconds() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "TokenDog-scan-test-\(UUID())")
        let logRoot = root.appending(path: "codex/sessions")
        try FileManager.default.createDirectory(at: logRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let name = "TokenDog-discovery-\(UUID())"
        let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        var paths = Dictionary(uniqueKeysWithValues: SourceKind.allCases.map { ($0, root.appending(path: "missing/\($0.rawValue)")) })
        paths[.codex] = root.appending(path: "codex")
        func write(_ id: String, _ count: Int) throws {
            let content = """
            {"type":"session_meta","payload":{"id":"\(id)","cwd":"/synthetic"}}
            {"type":"event_msg","timestamp":"2026-11-05T00:00:00Z","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\(count),"cached_input_tokens":0,"output_tokens":0,"total_tokens":\(count)},"last_token_usage":{"input_tokens":\(count),"output_tokens":0,"total_tokens":\(count)}}}}
            """
            try Data(content.utf8).write(to: logRoot.appending(path: "rollout-\(id).jsonl"))
        }
        try write("first", 10)
        let service = try TokenDogService(databaseURL: root.appending(path: "ledger.sqlite"))
        let scanner = ScanCoordinator(defaults: prefs, paths: paths)
        defer { scanner.stop() }
        var completions = 0
        scanner.start(scanner: service) { completions += 1 }
        scanner.discover()
        XCTAssertTrue(scanner.busy)
        scanner.enable(.codex, false)
        XCTAssertTrue(scanner.enabled.contains(.codex))
        let clock = ContinuousClock()
        let initialDeadline = clock.now.advanced(by: .seconds(8))
        while scanner.busy, clock.now < initialDeadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(scanner.busy)
        XCTAssertEqual(scanner.enabled, [.codex])
        XCTAssertFalse(scanner.needsSetup)
        XCTAssertEqual(scanner.statuses[.dsh], "未找到数据，已关闭")
        let previous = completions
        let start = clock.now
        try write("new", 17)
        while completions == previous, clock.now < start.advanced(by: .seconds(10)) { try await Task.sleep(for: .milliseconds(100)) }
        let total = try await service.totals()
        XCTAssertEqual(total.tokens, 27)
        XCTAssertGreaterThan(completions, previous)
        XCTAssertLessThan(start.duration(to: clock.now), .seconds(10))
        print("R1 live Codex file → queryable total: \(start.duration(to: clock.now))")
    }
}
