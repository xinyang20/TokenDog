import Foundation
import TokenDogCore
import XCTest
@testable import TokenDog

@MainActor final class MenuOutputRateTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func reading(_ id: String, _ age: Double, _ tokens: Int?) -> HarnessActivity.OutputReading {
        .init(id: id, date: now.addingTimeInterval(-age), tokens: tokens)
    }

    func testRateUsesDistinctSamplesFromOneSessionAndExpiresAtFirstSample() throws {
        var rates = MenuOutputRates()
        let first = reading("a", 44, 9_999)
        let second = reading("b", 34, 300)
        rates.receive(source: .dsh, output: ["one": [first]], boundaries: [:], now: now)
        rates.receive(source: .dsh, output: ["another": [second]], boundaries: [:], now: now)
        XCTAssertTrue(rates.latestBySource().isEmpty)
        rates.receive(source: .dsh, output: ["one": [first, second, second]], boundaries: [:], now: now)
        XCTAssertEqual(rates.latestBySource()[.dsh]?.value, 30)
        XCTAssertEqual(rates.nextExpiry, now.addingTimeInterval(1))
        rates.prune(at: now.addingTimeInterval(1))
        XCTAssertTrue(rates.latestBySource().isEmpty)
    }

    func testScopeMissingValuesAndTaskEnd() {
        var rates = MenuOutputRates()
        let pair = [reading("a", 20, 100), reading("b", 10, 200)]
        rates.receive(source: .dsh, output: ["id": pair], boundaries: [:], now: now)
        rates.receive(source: .codex, output: ["id": [reading("a", 5, 100), reading("b", 1, 0)]],
                      boundaries: [:], now: now)
        XCTAssertEqual(rates.latestBySource()[.dsh]?.value, 20)
        XCTAssertEqual(rates.latestBySource()[.codex]?.value, 0)
        rates.receive(source: .dsh, output: ["id": [reading("missing", 3, nil)]], boundaries: [:], now: now)
        XCTAssertNil(rates.latestBySource()[.dsh])
        rates.receive(source: .codex, output: [:], boundaries: ["id": now], now: now)
        XCTAssertNil(rates.latestBySource()[.codex])
        rates.receive(source: .codex, output: ["id": pair], boundaries: [:], now: now)
        XCTAssertNil(rates.latestBySource()[.codex], "重新扫描旧记录不能恢复已结束任务的速率")
    }

    func testDSHStepsShareOneTurnButTurnEndAndNewTurnResetTheRate() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "TokenDog-menu-DSH-" + UUID().uuidString)
        let file = directory.appending(path: "session.jsonl")
        let service = try TokenDogService(databaseURL: directory.appending(path: "usage.sqlite"))
        removeFixture(directory, after: service)
        let source = LocalSource(kind: .dsh, url: file)
        let now = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
        func stamp(_ age: Int) -> Int { (Int(now.timeIntervalSince1970) - age) * 1000 }
        var log = """
        {"type":"session","id":"turn-test"}
        {"type":"turn/start","time":\(stamp(33)),"data":{"turn":1}}
        {"type":"step/start","time":\(stamp(30)),"data":{"turn":1,"step":1}}
        {"type":"assistant/message","time":\(stamp(26)),"data":{"turn":1,"step":1,"usage":{"outputTokens":40}}}
        {"type":"step/start","time":\(stamp(22)),"data":{"turn":1,"step":2}}
        {"type":"assistant/message","time":\(stamp(16)),"data":{"turn":1,"step":2,"usage":{"outputTokens":100}}}
        {"type":"step/start","time":\(stamp(15)),"data":{"turn":1,"step":3}}
        """
        var rates = MenuOutputRates()
        func ingest(collectMenuOutput: Bool = true) async throws -> ScanReport {
            try (log + "\n").write(to: file, atomically: true, encoding: .utf8)
            let report = try await service.refresh(source, collectMenuOutput: collectMenuOutput)
            XCTAssertEqual(report.filesRead, 1)
            rates.receive(source: .dsh, output: report.recentOutput, boundaries: report.taskBoundaries, now: now)
            return report
        }
        let islandOnly = try await ingest(collectMenuOutput: false)
        XCTAssertEqual(islandOnly.activity["turn-test"]?.phase, .running)
        XCTAssertTrue(islandOnly.recentOutput.isEmpty)
        XCTAssertTrue(islandOnly.taskBoundaries.isEmpty)
        log += "\n"
        let first = try await ingest()
        XCTAssertEqual(first.activity["turn-test"]?.phase, .running, "最新步骤仍显示为正在运行")
        XCTAssertEqual(first.taskBoundaries["turn-test"], now.addingTimeInterval(-33))
        XCTAssertEqual(rates.latestBySource()[.dsh]?.value, 10)
        log += "\n" + #"{"type":"turn/end","time":\#(stamp(10)),"data":{"turn":1}}"#
        let ended = try await ingest()
        XCTAssertEqual(ended.activity["turn-test"]?.phase, .ended)
        XCTAssertNil(rates.latestBySource()[.dsh])
        log += "\n" + """
        {"type":"turn/start","time":\(stamp(9)),"data":{"turn":2}}
        {"type":"step/start","time":\(stamp(8)),"data":{"turn":2,"step":1}}
        {"type":"assistant/message","time":\(stamp(7)),"data":{"turn":2,"step":1,"usage":{"outputTokens":1000}}}
        """
        _ = try await ingest()
        XCTAssertNil(rates.latestBySource()[.dsh], "上一回合的输出不可作为新回合的基线")
    }

    func testCursorCacheAndCSVUseOneReconciledSpeedAndInvalidateAmbiguousSession() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "TokenDog-menu-Cursor-" + UUID().uuidString)
        let service = try TokenDogService(databaseURL: directory.appending(path: "usage.sqlite"))
        removeFixture(directory, after: service)
        let now = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
        let first = now.addingTimeInterval(-25), last = now.addingTimeInterval(-15)
        let cache = directory.appending(path: "usage.json"), csv = directory.appending(path: "usage.csv")
        try """
        {"usageEventsDisplay":[
        {"usageEventId":"a","conversationId":"session","timestamp":\(Int(first.timeIntervalSince1970)*1000),"tokenUsage":{"outputTokens":40}},
        {"usageEventId":"b","conversationId":"session","timestamp":\(Int(last.timeIntervalSince1970)*1000),"tokenUsage":{"outputTokens":100}}
        ]}
        """.write(to: cache, atomically: true, encoding: .utf8)
        let cacheReport = try await service.refresh(.init(kind: .cursor, url: cache), collectMenuOutput: true)
        XCTAssertEqual(cacheReport.filesRead, 1)
        XCTAssertTrue(cacheReport.recentOutput.isEmpty)
        XCTAssertNotNil(cacheReport.activity["session"], "灵动岛保留原有活动")
        XCTAssertEqual(cacheReport.activity["session"]?.readings, [])
        let rows = """
        Date,Usage Event ID,Conversation ID,Model,Output Tokens,Total Tokens
        \(first.ISO8601Format()),a,session,auto,40,40
        \(last.ISO8601Format()),b,session,auto,100,100
        """
        var rates = MenuOutputRates()
        func readCSV(_ text: String) async throws {
            try (text + "\n").write(to: csv, atomically: true, encoding: .utf8)
            let report = try await service.refresh(.init(kind: .cursor, url: csv))
            XCTAssertEqual(report.filesRead, 1)
            rates.replaceCursor(with: try await service.recentCursorOutput(at: now), now: now)
        }
        try await readCSV(rows)
        XCTAssertEqual(rates.latestBySource()[.cursor]?.value, 10)
        try await readCSV(rows + "\n" + now.addingTimeInterval(-20).ISO8601Format() + ",,session,auto,300,300")
        let pending = try await service.cursorReviewCount()
        XCTAssertEqual(pending, 1)
        XCTAssertNil(rates.latestBySource()[.cursor], "待核对的重叠导出不能产生速度，也不能保留旧速度")
        try await readCSV(rows)
        XCTAssertEqual(rates.latestBySource()[.cursor]?.value, 10)
        let expired = try await service.recentCursorOutput(at: now.addingTimeInterval(46))
        XCTAssertTrue(expired.isEmpty)
    }

    func testMenuAndIslandShareObservationIndependently() {
        let defaults = DemoMode.defaults
        let keys = ["menuBarEnabled", "menuBar.configuration.v1", "islandEnabled", "enabledSources"]
        let previous = keys.map { defaults.object(forKey: $0) }
        defer { for (key, value) in zip(keys, previous) { defaults.set(value, forKey: key) } }
        defaults.set(["dsh", "codex"], forKey: "enabledSources")
        let store = DesktopStore()
        defer { store.scans.stop() }
        store.islandEnabled = false
        store.menuBarEnabled = true
        store.menuConfiguration = .init(first: .speed(.dsh))
        let stamp = Date.now
        let readings: [String: [HarnessActivity.OutputReading]] = ["test": [
            .init(id: "a", date: stamp.addingTimeInterval(-5), tokens: 10),
            .init(id: "b", date: stamp.addingTimeInterval(-1), tokens: 20)
        ]]
        store.scans.harnessMonitor.receive([:], source: .dsh, output: readings)
        XCTAssertEqual(store.scans.harnessMonitor.menuRates[.dsh]?.value, 5)
        store.islandEnabled = true
        let codex = HarnessActivity(source: .codex, sessionID: "active", observedAt: stamp, phase: .running)
        store.scans.harnessMonitor.receive(["active": codex], source: .codex, output: readings)
        XCTAssertEqual(store.scans.live.headline, "Codex · 任务进行中")
        XCTAssertNil(store.scans.harnessMonitor.menuRates[.codex])
        XCTAssertEqual(store.scans.harnessMonitor.menuRates[.dsh]?.value, 5)
        store.menuConfiguration = .init(first: .speed(.codex))
        XCTAssertTrue(store.scans.harnessMonitor.menuRates.isEmpty)
        store.scans.harnessMonitor.receive([:], source: .codex, output: readings)
        XCTAssertEqual(store.scans.harnessMonitor.menuRates[.codex]?.value, 5)
        store.menuBarEnabled = false
        store.scans.harnessMonitor.receive(["active": codex], source: .codex, output: readings)
        XCTAssertEqual(store.scans.live.headline, "Codex · 任务进行中")
        XCTAssertTrue(store.scans.harnessMonitor.menuRates.isEmpty)
        store.menuBarEnabled = true
        XCTAssertTrue(store.scans.harnessMonitor.menuRates.isEmpty)
        store.menuBarEnabled = false
        store.islandEnabled = false
        XCTAssertTrue(store.scans.harnessMonitor.menuRates.isEmpty)
    }
}
