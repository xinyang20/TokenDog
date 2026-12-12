import Foundation
import Testing
@testable import TokenDogCore

@Suite("Factory Droid 累计账本与订阅")
struct FactoryDroidTests {
    private let epoch = Date(timeIntervalSince1970: 1_800_000_000)
    private let fm = FileManager.default

    private func directory() throws -> URL {
        let folder = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.resolvingSymlinksInPath()
    }

    private func write(_ json: [String: Any], to file: URL, at date: Date) throws {
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: json).write(to: file, options: .atomic)
        try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    }

    private func sample(_ value: Int, extra: [String: Int] = [:]) -> [String: Any] {
        var meter: [String: Any] = ["inputTokens": value, "outputTokens": 0, "thinkingTokens": 0,
            "cacheReadTokens": 0, "cacheCreationTokens": 0, "factoryCredits": Double(value) / 8]
        for (key, amount) in extra { meter[key] = amount }
        return ["tokenUsage": meter, "model": "auto"]
    }

    @Test func movingCopiesResetsAndConcurrentScansPreserveTotals() async throws {
        let root = try directory()
        defer { try? fm.removeItem(at: root) }
        let db = root.appending(path: "ledger.sqlite")
        let service = try TokenDogService(databaseURL: db)
        let second = try TokenDogService(databaseURL: db)
        let source = LocalSource(kind: .droid, url: root)
        let file = root.appending(path: "sessions/a/s.settings.json")
        for (i, value) in [100, 130, 130, 0, 150].enumerated() {
            try write(sample(value), to: file, at: epoch.addingTimeInterval(Double(i)))
            async let one = service.refresh(source)
            async let two = second.refresh(source)
            let reports = try await [one, two]
            #expect(reports.allSatisfy { $0.filesFailed == 0 && $0.activity.isEmpty })
            if i == 3 { #expect(reports.allSatisfy { $0.counterConflicts == 1 }) }
        }
        let duplicate = root.appending(path: "sessions/moved/s.settings.json")
        try write(sample(150), to: duplicate, at: epoch.addingTimeInterval(100))
        _ = try await service.refresh(source)
        try fm.removeItem(at: file)
        let rerun = try await service.refresh(source)
        #expect(rerun.imported == 0)
        let rows = try await service.details(source: .droid)
        #expect(rows.compactMap(\.event.total).sorted() == [20, 30, 100])
        let all = try await service.totals()
        #expect(all.tokens == 150 && all.factoryCredits == 18.75 && all.speedSamples == 0)
        let sessions = try await service.sessions()
        #expect(sessions.count == 1 && sessions.first?.metadata.id == "s")
        let old = root.appending(path: "sessions-index.json")
        try write(["entries": [["sessionId": "s", "title": "旧索引"]]], to: old, at: epoch)
        _ = try await service.refresh(source)
        #expect(try await service.sessions().first?.metadata.title == "旧索引")
        let current = root.appending(path: "cache/session-discovery-index.json")
        try write(["entries": ["s": ["id": "s", "title": "新索引", "cwd": "/synthetic/new"]]], to: current, at: epoch)
        _ = try await service.refresh(source, changedFiles: [current])
        #expect(try await service.sessions().first?.metadata.title == "新索引")
        #expect(try await service.totals().tokens == 150)
    }

    @Test func crossDayAndMixedModelsKeepOnlySupportedAttribution() async throws {
        let root = try directory()
        defer { try? fm.removeItem(at: root) }
        let service = try TokenDogService(databaseURL: root.appending(path: "ledger.sqlite"))
        let src = LocalSource(kind: .droid, url: root)
        let file = root.appending(path: "sessions/ambiguous-path/s.settings.json")
        let start = epoch.addingTimeInterval(-90_000)
        try write(sample(100), to: file, at: epoch)
        let log = file.deletingLastPathComponent().appending(path: "s.jsonl")
        let rows: [[String: Any]] = [
            ["type": "session_start", "id": "s", "timestamp": start.ISO8601Format(), "cwd": "/synthetic/my-project"],
            ["type": "message", "message": ["role": "user", "content": "合成问题"]],
            ["type": "message", "message": ["role": "assistant", "modelId": "gpt-5", "content": "合成回复"]],
            ["type": "message", "message": ["role": "assistant", "modelId": "custom:test", "content": "第二条回复"]]
        ]
        let data = try rows.map { try JSONSerialization.data(withJSONObject: $0) + Data([10]) }.reduce(Data(), +)
        try data.write(to: log)
        let first = try await service.refresh(src)
        #expect(first.filesFailed == 0 && first.imported == 1 && first.activity.isEmpty)
        let end = epoch.addingTimeInterval(60)
        try write(sample(126), to: file, at: end)
        _ = try await service.refresh(src)
        let recent = DateInterval(start: epoch, end: end.addingTimeInterval(1))
        #expect(try await service.totals(.init(interval: recent)).tokens == 26)
        #expect(try await service.series(bucket: .day).reduce(0) { $0 + $1.totals.tokens } == 26)
        let period = try await service.subscriptionUsage(plan: .factory, pool: .factoryCore, interval: recent)
        // This session mixes hosted and custom models; its delta stays local.
        #expect(period.unattributed.records == 0 && period.confirmed.records == 0)
        let all = try await service.totals()
        #expect(all.tokens == 126 && all.events == 2 && all.pricedEvents == 2 && all.pricedTokens == 126)
        #expect(all.money.map(\.tier) == [LedgerVocabulary.tierLabel("free")] && all.money.allSatisfy { $0.usd == 0 })
        let details = try await service.details(source: .droid)
        #expect(details.allSatisfy { $0.event.model == nil && $0.event.contextTokens == nil })
        #expect(details.allSatisfy { $0.estimate?.amount == 0 && $0.estimate?.tierCode == "free" })
        let transcript = try await SessionTranscript.read(source: src, sessionID: "s")
        #expect(transcript.messages.map(\.role) == ["user", "assistant", "assistant"])
        try Data("{".utf8).write(to: file)
        #expect(try await service.refresh(src).filesFailed == 1)
        #expect(try await service.totals().tokens == 126)
    }

    @Test func toolEchoesDoNotHideTheModelAndLegacyRowsAreRepairedOnce() async throws {
        let root = try directory()
        defer { try? fm.removeItem(at: root) }
        let database = root.appending(path: "ledger.sqlite")
        let service = try TokenDogService(databaseURL: database)
        let source = LocalSource(kind: .droid, url: root)
        let file = root.appending(path: "sessions/test/s.settings.json")
        try write(sample(40), to: file, at: epoch)
        let transcript = file.deletingLastPathComponent().appending(path: "s.jsonl")
        let reply = #"{"type":"message","message":{"role":"assistant","modelId":"custom:test"}}"#
        let echo = #"{"type":"message","id":"repl-tool-call:example","message":{"role":"assistant","visibility":"user_only"}}"#
        let unnamed = #"{"type":"message","id":"ordinary","message":{"role":"assistant"}}"#
        try Data([reply, echo].joined(separator: "\n").utf8).write(to: transcript)
        #expect(try await service.refresh(source).imported == 1)
        #expect(try await service.details(source: .droid).first?.event.model == "custom:test")

        let legacy = try UsageLedger(url: database)
        try legacy.db.execute("""
            UPDATE events SET model=NULL;
            UPDATE sessions SET model=NULL;
            UPDATE scan_progress SET stamp=substr(stamp,length('droid-v3|')+1);
            """)
        try legacy.rebuildAllFacts()
        #expect(try await service.details(source: .droid).first?.event.model == nil)
        #expect(try await service.refresh(source).imported == 0)
        #expect(try await service.sessions().first?.metadata.model == "custom:test")
        let repaired = try await service.details(source: .droid)
        #expect(repaired.count == 1 && repaired.first?.event.model == "custom:test")
        #expect(try await service.totals().tokens == 40)
        #expect(try await service.refresh(source).filesSkipped == 1)

        try Data([reply, echo, unnamed].joined(separator: "\n").utf8).write(to: transcript)
        try write(sample(50), to: file, at: epoch.addingTimeInterval(5))
        #expect(try await service.refresh(source).imported == 1)
        #expect(try await service.sessions().first?.metadata.model == nil)
        #expect(try await service.details(source: .droid).first { $0.event.total == 10 }?.event.model == nil)
    }

    @Test func switchedModelsAreAttributedPerObservedIntervalAndOldDeltasAreRepaired() async throws {
        let root = try directory()
        defer { try? fm.removeItem(at: root) }
        let database = root.appending(path: "ledger.sqlite")
        let service = try TokenDogService(databaseURL: database)
        let source = LocalSource(kind: .droid, url: root)
        let file = root.appending(path: "sessions/test/s.settings.json")
        let transcript = file.deletingLastPathComponent().appending(path: "s.jsonl")
        try fm.createDirectory(at: transcript.deletingLastPathComponent(), withIntermediateDirectories: true)
        let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        var lines = [#"{"type":"session_start","id":"s","timestamp":"\#(stamp.format(epoch))","cwd":"/synthetic/project"}"#]
        // Droid saves the meter a few milliseconds after the reply it counts.
        func turn(_ models: [(String, Double)], meter: Int) async throws {
            for (model, offset) in models {
                lines.append(#"{"type":"message","timestamp":"\#(stamp.format(epoch.addingTimeInterval(offset)))","message":{"role":"assistant","modelId":"\#(model)"}}"#)
            }
            try Data(lines.joined(separator: "\n").utf8).write(to: transcript)
            try write(sample(meter), to: file, at: epoch.addingTimeInterval(models.last!.1 + 0.004))
            #expect(try await service.refresh(source).imported == 1)
        }
        try await turn([("claude-opus-5-5", 10)], meter: 100)
        try await turn([("claude-opus-5-5-fast", 20)], meter: 160)
        // One reading that spans a switch cannot say which model used its tokens.
        try await turn([("claude-opus-5-5", 30), ("claude-opus-5-5-fast", 40)], meter: 200)
        func models() async throws -> [Int: String] {
            Dictionary(uniqueKeysWithValues: try await service.details(source: .droid).compactMap { row in
                row.event.total.map { ($0, row.event.model ?? "") }
            })
        }
        let expected = [100: "claude-opus-5-5", 60: "claude-opus-5-5-fast", 40: ""]
        #expect(try await models() == expected)
        #expect(try await service.sessions().first?.metadata.model == "多个模型")
        let fast = try #require(try await service.details(source: .droid).first { $0.event.total == 60 })
        #expect(fast.estimate?.speedDefault == false)

        let legacy = try UsageLedger(url: database)
        try legacy.db.execute("UPDATE events SET model=NULL; UPDATE scan_progress SET stamp='droid-v2|old'")
        try legacy.rebuildAllFacts()
        #expect(try await models().values.allSatisfy(\.isEmpty))
        #expect(try await service.refresh(source).imported == 0)
        #expect(try await models() == expected)
    }

    @Test func divergentCopiesAreHeldUntilTheyAgree() async throws {
        let root = try directory()
        defer { try? fm.removeItem(at: root) }
        let service = try TokenDogService(databaseURL: root.appending(path: "ledger.sqlite"))
        let source = LocalSource(kind: .droid, url: root)
        let a = root.appending(path: "sessions/a/s.settings.json")
        let b = root.appending(path: "sessions/b/s.settings.json")
        try write(sample(40), to: a, at: epoch)
        _ = try await service.refresh(source)
        let next = epoch.addingTimeInterval(20)
        try write(sample(55), to: a, at: next)
        try write(sample(66), to: b, at: next)
        #expect(try await service.refresh(source, changedFiles: [b]).counterConflicts == 2)
        #expect(try await service.droidReading(sessionID: "s")?.conflict == true)
        #expect(try await service.totals().tokens == 40)
        try write(sample(66), to: a, at: next)
        _ = try await service.refresh(source, changedFiles: [a])
        #expect(try await service.droidReading(sessionID: "s")?.conflict == false)
        #expect(try await service.totals().tokens == 66)
    }

    @Test func versionSevenLedgerKeepsOtherSourcesWhenDroidIsImported() async throws {
        let root = try directory()
        defer { try? fm.removeItem(at: root) }
        let db = root.appending(path: "ledger.sqlite")
        do {
            let old = try UsageLedger(url: db)
            try old.upsert([UsageEvent(id: "other", source: .dsh, sessionID: "other", timestamp: epoch, reportedTotal: 932)])
            try old.db.execute("DROP INDEX droid_facts_time; DROP TABLE droid_baselines")
            for table in ["events", "event_facts"] {
                for column in ["factory_credits", "observation_start", "observation_end"] {
                    try old.db.execute("ALTER TABLE \(table) DROP COLUMN \(column)")
                }
            }
            try old.db.execute("ALTER TABLE hourly DROP COLUMN fsc_count; ALTER TABLE hourly DROP COLUMN fsc_sum; PRAGMA user_version=7")
        }
        let service = try TokenDogService(databaseURL: db)
        let src = LocalSource(kind: .droid, url: root)
        let file = root.appending(path: "sessions/test/s.settings.json")
        try write(sample(0), to: file, at: epoch)
        let excluded = root.appending(path: "outside/other.settings.json")
        try write(sample(500), to: excluded, at: epoch)
        let linked = file.deletingLastPathComponent().appending(path: "linked.settings.json")
        try fm.createSymbolicLink(at: linked, withDestinationURL: excluded)
        let report = try await service.refresh(src)
        #expect(report.filesRead == 1 && report.activity.isEmpty)
        #expect(try await service.totals().tokens == 932)
        #expect(try await service.totals(.init(source: .dsh)).events == 1)
        let sample = try #require(try await service.sessions(.init(source: .droid)).first)
        #expect(sample.totals.tokens == 0 && sample.totals.factoryCredits == 0)
        try await service.clear(source: .droid)
        #expect(try await service.droidReading(sessionID: "s") == nil)
        #expect(try await service.totals().tokens == 932)
    }

    @Test func factoryHTTPFailuresAndUnexpectedBillingShape() async throws {
        for status in [401, 402, 403, 429] {
            do {
                try QuotaClient.check(status, provider: .factory, data: Data(), retryAfter: "120")
                Issue.record("Expected HTTP failure")
            } catch let error as QuotaFailure {
                switch (status, error) {
                case (401, .credential), (403, .forbidden), (402, .noPlan): break
                case (429, .rateLimited(let until)): #expect(until != nil)
                default: Issue.record("Wrong Factory HTTP classification")
                }
            }
        }
        let request = try QuotaClient.request(.factory, key: "manual-key", org: "")
        do {
            _ = try await FactoryQuota.fetch(Data(#"{"unexpected":true}"#.utf8), request: request) { _ in
                Issue.record("Unexpected fallback to additional route")
                return Data()
            }
            Issue.record("Expected malformed response")
        } catch QuotaFailure.invalidFormat {}
        do {
            _ = try await FactoryQuota.fetch(Data(#"{"hasActiveSubscription":false,"extraUsageBalanceCents":0}"#.utf8), request: request) { _ in
                Issue.record("Unexpected request after the subscription lapsed")
                return Data()
            }
            Issue.record("Expected missing subscription")
        } catch QuotaFailure.noPlan {}
    }

    @Test func newCounterCannotDoubleCountHistoricalUsage() async throws {
        let root = try directory()
        defer { try? fm.removeItem(at: root) }
        let service = try TokenDogService(databaseURL: root.appending(path: "index.sqlite"))
        let file = root.appending(path: "sessions/a/s.settings.json")
        let src = LocalSource(kind: .droid, url: root)
        for (i, body) in [sample(100), sample(101, extra: ["thinkingTokens": 4]),
                          sample(102, extra: ["totalTokens": 106, "thinkingTokens": 4])].enumerated() {
            try write(body, to: file, at: epoch.addingTimeInterval(Double(i)))
            _ = try await service.refresh(src)
        }
        let all = try await service.totals()
        #expect(all.tokens == 106 && all.reasoning == 4)
        let details = try await service.details(source: .droid)
        #expect(details.compactMap(\.event.total).sorted() == [1, 5, 100])
        #expect(details.first { $0.event.total == 1 }?.event.observationStart == epoch.addingTimeInterval(1))
        #expect(all.output == 4)
    }

    @Test func v10DeltasAreRepairedInPlaceAndTheNextScanOnlyAddsGrowth() async throws {
        let root = try directory()
        defer { try? fm.removeItem(at: root) }
        let db = root.appending(path: "index.sqlite")
        let src = LocalSource(kind: .droid, url: root)
        let file = root.appending(path: "sessions/a/s.settings.json")
        func reading(_ input: Int) -> [String: Any] {
            sample(input, extra: ["outputTokens": 7, "cacheReadTokens": 400, "thinkingTokens": 3])
        }
        do {
            let service = try TokenDogService(databaseURL: db)
            try write(reading(10), to: file, at: epoch)
            let transcript = file.deletingLastPathComponent().appending(path: "s.jsonl")
            try Data(#"{"type":"session_start","id":"s","timestamp":"2026-11-13T00:00:00Z"}\#n{"type":"message","message":{"role":"assistant","modelId":"claude-opus-5-5"}}"#.utf8).write(to: transcript)
            _ = try await service.refresh(src)
            try write(reading(15), to: file, at: epoch.addingTimeInterval(5))
            _ = try await service.refresh(src)
            let legacy = try UsageLedger(url: db)
            try legacy.db.execute("""
                UPDATE events SET reported_total=NULL WHERE source='droid';
                UPDATE droid_baselines SET payload=json_remove(payload,'$.accountedTotal');
                PRAGMA user_version=10;
                """)
            try legacy.rebuildAllFacts()
            #expect(try await service.totals().tokens == 0)
        }
        let migrated = try TokenDogService(databaseURL: db)
        let retained = try await migrated.details(source: .droid)
        #expect(retained.compactMap(\.event.total).sorted() == [5, 420])
        let snapshot = try #require(retained.first { $0.event.total == 420 })
        #expect(snapshot.event.output == 10 && snapshot.event.reasoning == 3 && snapshot.event.promptTokens == 410)
        #expect(snapshot.estimate?.amount == Decimal(320) / 1_000_000)
        #expect(try await migrated.refresh(src).imported == 0)
        try write(reading(21), to: file, at: epoch.addingTimeInterval(10))
        #expect(try await migrated.refresh(src).imported == 1)
        let reopened = try TokenDogService(databaseURL: db)
        #expect(try await reopened.totals().tokens == 431)
        let recent = DateInterval(start: epoch, end: epoch.addingTimeInterval(11))
        let window = try await reopened.subscriptionUsage(plan: .factory, pool: .factoryStandard, interval: recent)
        #expect(window.unattributed.tokens == 11 && window.crossingRecords == 1)
    }

    @Test func customSlotKeepsTokensAndAPIValueOutsideTheFactoryWindow() async throws {
        let root = try directory()
        defer { try? fm.removeItem(at: root) }
        let service = try TokenDogService(databaseURL: root.appending(path: "index.sqlite"))
        let file = root.appending(path: "sessions/a/s.settings.json")
        var settings = sample(100, extra: ["outputTokens": 20, "thinkingTokens": 5, "cacheReadTokens": 50])
        settings["model"] = "custom:gpt-6-astra-0"
        try write(settings, to: file, at: epoch)
        let log = file.deletingLastPathComponent().appending(path: "s.jsonl")
        let start = epoch.addingTimeInterval(-10)
        let header = #"{"type":"session_start","id":"s","timestamp":"\#(start.ISO8601Format())"}"#
        try Data([header, #"{"type":"message","message":{"role":"assistant","modelId":"gpt-6-astra"}}"#].joined(separator: "\n").utf8).write(to: log)
        _ = try await service.refresh(.init(kind: .droid, url: root))
        let row = try #require(try await service.details(source: .droid).first)
        #expect(row.event.model == "custom:gpt-6-astra-0" && row.event.total == 175)
        #expect(row.estimate?.amount == Decimal(2300) / 1_000_000)
        let window = try await service.subscriptionUsage(plan: .factory, pool: .factoryStandard, interval: DateInterval(start: start, end: epoch.addingTimeInterval(1)))
        #expect(window.unattributed.records == 0 && window.confirmed.records == 0)
    }

    @Test func defaultCacheWriteRatesSurviveReopenAndCustomValueStaysOutsideSubscription() throws {
        let root = try directory()
        defer { try? fm.removeItem(at: root) }
        let path = root.appending(path: "ledger.sqlite")
        let claude = "claude-opus-5-5", custom = "custom:gpt-6-astra-0"
        func reading(_ id: String, model: String, writes: Int) -> UsageEvent {
            UsageEvent(id: id, source: .droid, sessionID: "s", model: model, timestamp: epoch, input: 100,
                output: 10, cacheRead: 10, cacheWrite: writes, reportedTotal: 120 + writes,
                observationStart: epoch.addingTimeInterval(-10), observationEnd: epoch)
        }
        try UsageLedger(url: path).upsert([reading("hosted", model: claude, writes: 20),
                                          reading("byok", model: custom, writes: 20),
                                          reading("no-write", model: claude, writes: 0)])
        let reopened = try UsageLedger(url: path)
        let rows = try reopened.details(source: .droid)
        let hosted = try #require(rows.first { $0.event.id == "hosted" }?.estimate)
        let byok = try #require(rows.first { $0.event.id == "byok" }?.estimate)
        #expect(hosted.cacheWriteDefault == .fiveMinutes && hosted.cacheWritePerMillion == 5)
        #expect(hosted.amount == Decimal(702) / 1_000_000)
        #expect(byok.cacheWriteDefault == .thirtyMinutes && byok.cacheWritePerMillion == 12.5)
        #expect(byok.amount == Decimal(1760) / 1_000_000)
        #expect(rows.first { $0.event.id == "no-write" }?.estimate?.tier == "官方价目")
        let window = try reopened.subscriptionUsage(plan: .factory, pool: .factoryStandard,
            interval: DateInterval(start: epoch.addingTimeInterval(-15), end: epoch.addingTimeInterval(1)))
        #expect(Set(window.models.keys) == [claude] && window.primary.pricedRecords == 2)
        #expect(CacheWriteDefault.notes(in: window.primary.money) == [CacheWriteDefault.fiveMinutes.label])
    }

    @Test func factoryRatesPreserveZeroMissingAndIndependentPools() throws {
        let pool: LogFields = ["fiveHour": ["usedPercent": 0, "secondsRemaining": 120],
            "weekly": ["usedPercent": 29, "windowEnd": epoch.addingTimeInterval(-10).ISO8601Format()],
            "monthly": ["secondsRemaining": 300]]
        let snap = try FactoryQuota.snapshot(["limits": ["standard": pool, "core": pool], "usesTokenRateLimitsBilling": true,
            "extraUsageBalanceCents": 0], at: epoch)
        let points = try #require(snap.windowSamples)
        #expect(points.count == 6 && Set(points.map(\.pool)) == [.factoryStandard, .factoryCore])
        #expect(points[0].percentUsed == 0 && points[0].resetsAt == epoch.addingTimeInterval(120))
        #expect(points[1].resetsAt! < epoch && points[2].percentUsed == nil && points[2].durationMinutes == 43_200)
        #expect(points.allSatisfy { $0.resolvedUsed == nil && $0.resolvedCap == nil })
        #expect(snap.metrics.last == QuotaMetric("Extra Usage 余额", 0, "USD"))
        let standard = try FactoryQuota.snapshot(["limits": ["standard": pool], "usesTokenRateLimitsBilling": true], at: epoch)
        #expect(standard.windowSamples?.count == 3 && !standard.metrics.contains { $0.unit == "USD" })
    }

    @Test func legacyPlainBearerUsesOnlyPermittedRoutes() async throws {
        let request = try QuotaClient.request(.factory, key: "synthetic", org: "")
        #expect(request.url?.absoluteString == "https://api.factory.ai/api/billing/limits")
        var routes = [String]()
        let snap = try await FactoryQuota.fetch(Data(#"{"usesTokenRateLimitsBilling":false}"#.utf8), request: request) { req in
            #expect(req.url?.host == "api.factory.ai" && req.httpMethod == "GET")
            #expect(req.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic")
            #expect(req.value(forHTTPHeaderField: "x-factory-client") == nil && req.value(forHTTPHeaderField: "Cookie") == nil)
            routes.append(req.url!.absoluteString)
            if req.url?.path == "/api/app/auth/me" {
                return Data(#"{"organization":{"id":"org","subscription":{"factoryTier":"Pro"}},"userProfile":{"id":"user"}}"#.utf8)
            }
            return Data(#"{"usage":{"startDate":"2026-11-01T00:00:00Z","endDate":"2026-12-01T00:00:00Z","standard":{"userTokens":30,"totalAllowance":120},"premium":{"userTokens":2,"usedRatio":0.4}}}"#.utf8)
        }
        #expect(routes == ["https://api.factory.ai/api/organization/subscription/usage?useCache=true", "https://api.factory.ai/api/app/auth/me"])
        #expect(snap.plan == "Pro" && snap.factoryIdentity == ["org", "user"])
        let points = try #require(snap.windowSamples)
        #expect(points.count == 2 && points[0].percentUsed == 25 && points[1].percentUsed == nil)
        #expect(points[1].resolvedUsed?.value == 2 && points[1].resolvedCap == nil)
    }
}
