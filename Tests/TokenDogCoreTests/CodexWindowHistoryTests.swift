import Foundation
import Testing
@testable import TokenDogCore

struct CodexWindowHistoryTests {
    @Test func v3UpgradeKeepsUnscopedObservationsOutOfSelectedProfiles() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "ledger.sqlite")
        do {
            let old = try UsageLedger(url: file)
            let window = CodexQuotaWindow(limitID: "coding", label: nil, slot: "secondary",
                usedPercent: 29, windowMinutes: 10080, resetsAt: nil, observedAt: .now)
            try old.upsert([], fileKey: "codex:legacy", stamp: "older", quotas: [window])
            try old.db.execute("""
                CREATE TABLE legacy (limit_id TEXT,slot TEXT,observed_at REAL,snapshot TEXT,PRIMARY KEY(limit_id,slot,observed_at)) WITHOUT ROWID;
                INSERT INTO legacy SELECT limit_id,slot,observed_at,snapshot FROM codex_quota_windows;
                DROP TABLE codex_quota_windows;
                ALTER TABLE legacy RENAME TO codex_quota_windows;
                PRAGMA user_version=3;
                """)
        }
        let migrated = try UsageLedger(url: file)
        #expect(try migrated.codexQuotaWindows().compactMap(\.usedPercent) == [29])
        #expect(try migrated.codexQuotaWindows(sourceRoot: root).isEmpty)
        #expect(try migrated.codexQuotaHistory(sourceRoot: root).isEmpty)
    }

    @Test func periodsSurviveLongRolloutsRetriesAndLegacyUpgrade() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let sessions = root.appending(path: "sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let stamp = Date(timeIntervalSince1970: 1_780_000_000)
        let reset = stamp.addingTimeInterval(7200)
        func observation(_ at: TimeInterval, end: Date, percent: Int) -> String {
            let date = stamp.addingTimeInterval(at).formatted(.iso8601)
            return """
            {"type":"event_msg","timestamp":"\(date)","payload":{"type":"token_count","rate_limits":{"limit_id":"main","primary":{"window_minutes":300,"used_percent":\(percent),"resets_at":\(Int(end.timeIntervalSince1970))}}}}
            """
        }
        let first = observation(0, end: reset, percent: 20)
        let middle = observation(50, end: reset, percent: 33)
        let last = observation(100, end: reset, percent: 45)
        let invalid = observation(7300, end: reset, percent: 1)
        let next = observation(8000, end: reset.addingTimeInterval(18000), percent: 2)
        let header = #"{"type":"session_meta","payload":{"id":"mine","model_provider":"openai"}}"#
        let rows = [header, last, first, middle, first, invalid, next]
        let file = sessions.appending(path: "rollout-periods.jsonl")
        try Data(rows.joined(separator: "\n").utf8).write(to: file)

        let db = root.appending(path: "meter.sqlite")
        let service = try TokenDogService(databaseURL: db)
        let source = LocalSource(kind: .codex, url: root)
        let report = try await service.refresh(source)
        #expect(report.filesRead == 1)
        #expect(try await service.codexQuotaHistory().compactMap(\.usedPercent) == [20, 45, 1, 2])
        #expect(try await service.codexQuotaWindows().compactMap(\.usedPercent) == [2])
        #expect(try await service.refresh(source).filesSkipped == 1)

        // Old installations have valid token rows but only the last sample from each rollout.
        let store = try UsageLedger(url: db), key = "codex:" + file.resolvingSymlinksInPath().path
        let current = try #require(try store.stamp(for: key))
        try store.db.execute("DELETE FROM codex_quota_windows WHERE observed_at < (SELECT max(observed_at) FROM codex_quota_windows)")
        #expect(try await service.codexQuotaHistory().compactMap(\.usedPercent) == [2])
        let event = UsageEvent(id: "existing", source: .codex, sessionID: "mine", input: 13, output: 3)
        let fingerprint = current.prefix(while: { $0 != "|" }).dropFirst("quota-v5:".count)
        try store.upsert([event], fileKey: key, stamp: "v2:" + fingerprint)
        let backfill = try await service.refresh(source)
        #expect(backfill.filesRead == 1 && backfill.imported == 0)
        #expect(try await service.totals().tokens == 16)
        #expect(try await service.codexQuotaHistory().compactMap(\.usedPercent) == [20, 45, 1, 2])
        try store.upsert([],fileKey:key,stamp:"quota-v1:" + fingerprint + "|" + root.path,sourceRoot:root)
        #expect(try await service.codexLatestQuota(sourceRoot:root) == nil)
        let migrated = try await service.refresh(source)
        #expect(migrated.filesRead == 1 && migrated.imported == 0)
        #expect(try await service.codexLatestQuota(sourceRoot:root)?.windows.compactMap(\.usedPercent) == [2])
        #expect(try await service.codexQuotaHistory(sourceRoot: sessions).isEmpty)
        #expect(try await service.codexQuotaWindows(sourceRoot: sessions).isEmpty)
        let sameFileInAnotherScope = try await service.refresh(LocalSource(kind: .codex, url: sessions))
        #expect(sameFileInAnotherScope.filesRead == 1 && sameFileInAnotherScope.imported == 0)
        #expect(try await service.codexQuotaHistory(sourceRoot: sessions).compactMap(\.usedPercent) == [20, 45, 1, 2])
        #expect(try await service.codexQuotaHistory(sourceRoot: root).count == 4)
        #expect(try await service.totals().tokens == 16)
        try await service.clear(source: .codex)
        #expect(try await service.codexQuotaHistory().isEmpty)
    }

    @Test func sparseSamplesKeepMeasuredValuesAndExcludeOtherBackends() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "rollout-sparse.jsonl")
        let ledger = try TokenDogService(databaseURL: root.appending(path: "meter.sqlite"))
        let source = LocalSource(kind: .codex, url: file)
        let date = Date(timeIntervalSince1970: 1_780_000_000)
        func log(_ provider: String) throws {
            var rows = [#"{"type":"session_meta","payload":{"id":"sparse","model_provider":"\#(provider)"}}"#]
            for (seconds, measurement) in [(0, ""), (1, ",\"used_percent\":45"), (2, "")] {
                let time = date.addingTimeInterval(Double(seconds)).formatted(.iso8601)
                rows.append("""
                    {"type":"event_msg","timestamp":"\(time)","payload":{"type":"token_count","rate_limits":{"primary":{"window_minutes":300,"resets_at":1780003600\(measurement)}}}}
                    """)
            }
            rows.append("""
                {"type":"event_msg","timestamp":"\(date.addingTimeInterval(3).formatted(.iso8601))","payload":{"type":"token_count","rate_limits":{"primary":{"window_minutes":300,"used_percent":53}}}}
                """)
            try Data(rows.joined(separator: "\n").utf8).write(to: file, options: .atomic)
        }
        try log("openai")
        _ = try await ledger.refresh(source)
        #expect(try await ledger.codexQuotaHistory().compactMap(\.usedPercent) == [45, 53])
        try await ledger.clear(source: .codex)
        try log("custom-api")
        _ = try await ledger.refresh(source)
        #expect(try await ledger.codexQuotaHistory().isEmpty)
    }
}
