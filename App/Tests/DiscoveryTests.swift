import XCTest
import TokenDogCore
@testable import TokenDog

@MainActor final class DiscoveryTests: XCTestCase {
    func testManyDeepWatchRootsLeaveFileDescriptorsAvailableAndObserveRecreatedDirectory() async throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "TokenDog-watch-\(UUID())").resolvingSymlinksInPath()
        let roots = (0..<32).map { base.appending(path: "\($0)/local/source/sessions") }
        defer { try? FileManager.default.removeItem(at: base) }
        for url in roots { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }

        let watcher = SourceWatcher()
        defer { watcher.stop() }
        func openFiles() throws -> Int { try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count }
        let before = try openFiles()
        let eventFile = roots[0].appending(path: "new.jsonl")
        var observed = false
        watcher.observe(roots, interested: { $0.path == eventFile.path }) { paths in
            if paths == nil || paths?.contains(where: { $0.path == eventFile.path }) == true { observed = true }
        }
        XCTAssertLessThan(try openFiles() - before, 16)
        try FileManager.default.removeItem(at: roots[0])
        try FileManager.default.createDirectory(at: roots[0], withIntermediateDirectories: false)
        try Data("{}".utf8).write(to: eventFile)
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !observed && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(observed)
    }

    func testOpenRolloutAddsCreditUsageToModelAndCostWithoutFileNotification() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).resolvingSymlinksInPath()
        let sessions = root.appending(path: "sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = sessions.appending(path: "rollout-growing.jsonl")
        let header = """
        {"type":"session_meta","payload":{"id":"live","model_provider":"openai"}}
        {"type":"turn_context","payload":{"model":"gpt-4o"}}
        """
        func reading(_ second: Int, _ balance: Int) -> Data {
            Data("""
            {"type":"event_msg","timestamp":"2026-12-23T02:31:0\(second)Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":100,"cached_input_tokens":0,"output_tokens":10,"total_tokens":110}},"rate_limits":{"primary":{"used_percent":100},"credits":{"balance":"\(balance)"}}}}

            """.utf8)
        }
        try (Data((header + "\n").utf8) + reading(0, 50)).write(to: file)
        let name = "TokenDog-growth-\(UUID())"
        let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        prefs.set(true, forKey: "completedGlobalScan.r1")
        prefs.set(["codex"], forKey: "enabledSources")
        let service = try TokenDogService(databaseURL: root.appending(path: "usage.sqlite"))
        let scanner = ScanCoordinator(defaults: prefs, paths: [.codex:root])
        defer { scanner.stop() }
        var completions = 0
        scanner.start(scanner: service) { completions += 1 }
        func waitForScan() async throws {
            let end = ContinuousClock.now.advanced(by: .seconds(2))
            while scanner.busy && ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(scanner.busy)
        }
        try await waitForScan()
        let initial = try await service.totals()
        XCTAssertEqual(initial.tokens, 110)
        XCTAssertGreaterThan(initial.usd, 0)
        let writer = try FileHandle(forWritingTo: file)
        defer { try? writer.close() }
        try writer.seekToEnd()
        for i in 1...3 {
            try writer.write(contentsOf: reading(i, 50 - i))
            let unrelated = await service.changedCodexRollouts(in: sessions)
            XCTAssertTrue(unrelated.isEmpty)
            await scanner.checkOpenRollouts()
            try await waitForScan()
            let models = try await service.groups(.model)
            XCTAssertEqual(models.count, 1)
            XCTAssertEqual(models.first?.totals.tokens, (i + 1) * 110)
            XCTAssertEqual(models.first?.totals.usd ?? 0, initial.usd * Double(i + 1), accuracy: 0.0000001)
            let totals = try await service.totals()
            XCTAssertEqual(totals.tokens, models.first?.totals.tokens)
            XCTAssertEqual(totals.usd, models.first?.totals.usd)
        }
        await scanner.checkOpenRollouts()
        XCTAssertFalse(scanner.busy)
        XCTAssertEqual(completions, 4)
        let window = try await service.subscriptionUsage(plan: .chatGPT, interval: DateInterval(start: .distantPast, end: .distantFuture))
        XCTAssertEqual(window.primary.records, 0)
    }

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
