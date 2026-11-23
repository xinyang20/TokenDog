import Foundation
import SQLite3
import Testing
@testable import TokenDogCore

@Suite struct GoogleUsageTests {
    @Test func cookieOnlyTravelsToGeminiUsage() throws {
        let request = try QuotaClient.request(.geminiWeb, key: "Cookie: test=a=b; other=x", org: "")
        #expect(request.httpMethod == "GET")
        #expect(request.url?.scheme == "https")
        #expect(request.url?.host == "gemini.google.com")
        #expect(request.url?.path.hasSuffix("/GEMINI_WEB_GRAPHQL/executeQuery") == true)
        #expect(request.value(forHTTPHeaderField: "Cookie") == "test=a=b; other=x")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(!request.url!.absoluteString.contains("test=a"))
        for input in ["a=b\r\nX-Bad: x", "Bearer test", "Cookie: ", "test=x; broken", "a=b\n"] {
            #expect(throws: QuotaFailure.self) { try QuotaClient.normalizedKey(input, for: .geminiWeb) }
        }
    }

    @Test func independentPoolsPreserveZeroAndTime() throws {
        let json = #"[{"data":{"viewer":{"rpcs":{"getUsageInfo":{"subscriptionTier":"TIER1","pools":[{"poolType":"GXU_FIVE_HOURLY","percentageUsed":0.24,"gxu":{"windowRefreshesAt":"2026-11-23T04:05:06Z"}},{"poolType":"GXU_WEEKLY","percentageUsed":0},{"poolType":"UNKNOWN","percentageUsed":1}]}}}}}]"#
        let snapshot = try QuotaDecoder.decode(Data((")]}'\n" + json).utf8), for: .geminiWeb)
        #expect(snapshot.metrics.map(\.value) == [24, 0])
        #expect(snapshot.metrics.first?.reset != nil && snapshot.metrics.last?.reset == nil)
        #expect(snapshot.plan == "Google AI Pro")
        #expect(SubscriptionWindowSample.sourceSamples(snapshot, provider: "geminiWeb", scope: "sample").map(\.scope) == ["sample", "sample"])
        let partial = try QuotaDecoder.decode(Data(json.replacingOccurrences(of: "0.24", with: "1.01").utf8), for: .geminiWeb)
        #expect(partial.metrics.map(\.value) == [0])
        #expect(throws: QuotaFailure.self) { try QuotaDecoder.decode(Data(#"[{"data":{"viewer":null}}]"#.utf8), for: .geminiWeb) }
    }

    @Test func geminiRedirectAndCredentialLifecycle() async throws {
        let request = try QuotaClient.request(.geminiWeb, key: "synthetic=fixture", org: "")
        let url = try #require(request.url)
        let target = URL(string: "https://example.invalid/")!
        let response = try #require(HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": target.absoluteString]))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let decision: URLRequest? = await withCheckedContinuation { continuation in
            NoQuotaRedirect().urlSession(session, task: session.dataTask(with: request),
                willPerformHTTPRedirection: response, newRequest: URLRequest(url: target)) { continuation.resume(returning: $0) }
        }
        #expect(decision == nil)
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let secret = Data("synthetic=fixture".utf8)
        let vault = CredentialDatabase(directory: dir)
        try vault.store(secret, for: .geminiWeb)
        #expect(try CredentialDatabase(directory: dir).read(.geminiWeb) == secret)
        #expect(try Data(contentsOf: dir.appending(path: "credentials.sqlite")).range(of: secret) == nil)
        try vault.remove(.geminiWeb)
        #expect(try CredentialDatabase(directory: dir).read(.geminiWeb) == nil)
    }

    @Test func agyVersionAndCommandBoundaries() throws {
        #expect(AgyReport.supportsReports("1.5.8\n"))
        #expect(AgyReport.supportsReports("1.1.11"))
        for bad in ["1.1.10", "", "1.5.8-beta", "-1.1.11"] { #expect(!AgyReport.supportsReports(bad)) }
        let json = #"{"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini","buckets":[{"id":"a","window":"5h","remaining_fraction":0.75},{"id":"b","window":"weekly","remaining_fraction":0}]},{"name":"Claude","buckets":[{"id":"c","window":"5h","remaining_fraction":1},{"id":"d","window":"weekly","remaining_fraction":0.5},{"id":"disabled","window":"5h","remaining_fraction":0,"disabled":true}]}]}}}"#
        let result = try AgyReport.decode(Data(json.utf8))
        #expect(result.key == "antigravity")
        #expect(result.snapshot.metrics.map(\.value) == [25, 100, 0, 50])
        #expect(result.snapshot.windowSamples?.map(\.windowKey) == ["a", "b", "c", "d"])
        #expect(throws: QuotaFailure.self) { try AgyReport.decode(Data(json.replacingOccurrences(of: #""num_turns":0"#, with: #""num_turns":1"#).utf8)) }
        let credits = try AgyReport.decode(Data(#"{"status":"SUCCESS","command":{"name":"credits","data":{"remaining_credits":0}}}"#.utf8))
        #expect(credits.key == "googleCredits" && credits.snapshot.metrics.first?.value == 0)
        let projection = #"{"product":"antigravity","plan_tier":"Pro","quota":{"gemini-weekly":{"remaining_fraction":0.75}},"observed_at":"2026-11-22T00:00:00Z"}"#
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let projected = try AgyReport.projection(Data(projection.utf8), now: now)
        #expect(projected.metrics.first?.value == 25 && projected.observedAt < now && projected.plan == "Pro")
        #expect(throws: QuotaFailure.self) { try AgyReport.projection(Data(projection.replacingOccurrences(of: #""Pro""#, with: #""Pro","email":"fake""#).utf8), now: now) }
    }

    @Test func executableRunsOnlyVersionGatedReport() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let executable = dir.appending(path: "agy")
        let script = """
        #!/bin/sh
        if [ "$1" = "--version" ]; then echo "$TEST_VERSION"; exit 0; fi
        [ "$*" = "-p /credits --output-format json" ] || exit 9
        [ "$AGY_CLI_DISABLE_AUTO_UPDATE" = true ] || exit 10
        [ "$BROWSER" -ef "$PWD/open" ] || exit 11
        echo called >> "$TEST_TRACE"
        echo '{"status":"SUCCESS","command":{"name":"credits","data":{"remaining_credits":42}}}'
        """
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let trace = dir.appending(path: "invocations")
        var env = ["PATH": "/usr/bin:/bin", "TEST_TRACE": trace.path, "TEST_VERSION": "1.1.10"]
        await #expect(throws: AgyReportFailure.self) { try await AgyReport.fetch(credits: true, executable: executable, environment: env) }
        #expect(!FileManager.default.fileExists(atPath: trace.path))
        env["TEST_VERSION"] = "1.5.8"
        let result = try await AgyReport.fetch(credits: true, executable: executable, environment: env)
        #expect(result.metrics.first?.value == 42)
        #expect(try String(contentsOf: trace, encoding: .utf8) == "called\n")
    }

    @Test func agyWindowUsageSeparatesGroupsSourcesAndWeb() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let ledger = try UsageLedger(url: folder.appending(path: "ledger.sqlite"))
        let start = Date(timeIntervalSince1970: 1_795_400_000)
        let interval = DateInterval(start: start, duration: 18_000)
        let names = ["google/gemini-4-neon", "gemini-4-argon-trial", "models/gemini-4-argon", "claude-sonnet-5", "auto"]
        var events = names.enumerated().map { index, name in
            UsageEvent(id: name, source: .antigravity, sessionID: "s", model: name, timestamp: start.addingTimeInterval(Double(index * 3600)),
                       input: 10 * (index + 1), output: 0, cacheRead: 0)
        }
        events.append(UsageEvent(id: "excluded", source: .antigravity, sessionID: "s", model: names[0], timestamp: interval.end,
                                 input: 100, output: 0, cacheRead: 0))
        events.append(UsageEvent(id: "other-tool", source: .openCode, sessionID: "s", model: names[0], timestamp: start,
                                 input: 100, output: 0, cacheRead: 0))
        try ledger.upsert(events)
        for (pool, tokens) in [(SubscriptionPool.agyGemini, 10), (.agyArgon, 50), (.agyOther, 40)] {
            let usage = try ledger.subscriptionUsage(plan: .googleAI, pool: pool, interval: interval)
            #expect(usage.primary.tokens == tokens && usage.confirmed.records == 0)
        }
        #expect(try ledger.subscriptionUsage(plan: .googleAI, interval: interval).primary.records == 0)
    }

    @Test func omittedCacheCounterAndConfirmedSubscriptionSurviveUpgradeAndReimport() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let input = folder.appending(path: UUID().uuidString + ".db")
        let source = try SQLiteConnection(input, flags: SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE)
        try source.execute("CREATE TABLE gen_metadata(idx INTEGER, data BLOB)")
        // One metered generation without field 5, one empty usage message.
        try source.execute("INSERT INTO gen_metadata VALUES(0,X'0a162204100a18079a010d67656d696e692d342d6e656f6e'),(1,X'0a022200')")
        let parsed = try AntigravityReader.read(input)
        let row = try #require(parsed.first)
        #expect(parsed.count == 1 && row.cacheRead == 0 && row.total == 17)
        let time = Date(timeIntervalSince1970: 1_795_430_000)
        func event(_ id: String, at stamp: Date, cache: Int?) -> UsageEvent {
            UsageEvent(id: id, source: .antigravity, sessionID: row.sessionID, model: row.model, timestamp: stamp,
                       input: row.input, output: row.output, cacheRead: cache)
        }
        let url = folder.appending(path: "ledger.sqlite")
        let interval = DateInterval(start: time, duration: 86_400)
        do {
            let old = try UsageLedger(url: url)
            try old.upsert([event(row.id, at: time, cache: nil), event(row.id + "later", at: interval.end, cache: 11)])
            try old.db.execute("PRAGMA user_version=13")
        }
        let ledger = try UsageLedger(url: url)
        #expect(try ledger.totals().pricedEvents == 2)
        #expect(try ledger.upsert([event(row.id, at: time, cache: 0)], fileKey: "antigravity:fixture", stamp: "next").isEmpty)
        try ledger.setAntigravityProPeriods([interval])
        let usage = try ledger.subscriptionUsage(plan: .googleAI, pool: .agyGemini, interval: interval)
        #expect(usage.confirmed.tokens == 17 && usage.primary.records == 1)
        let details = try ledger.details()
        #expect(details.first { $0.event.id == row.id }?.event.billingChannelCode == "google_ai_pro")
        #expect(details.first { $0.event.id != row.id }?.event.billingChannelCode == "unknown")
        #expect(try ledger.events().allSatisfy { $0.provider == nil })
        try ledger.rebuildAllFacts()
        #expect(try ledger.subscriptionUsage(plan: .googleAI, pool: .agyGemini, interval: interval).confirmed.tokens == 17)
        try ledger.setAntigravityProPeriods([])
        #expect(try ledger.details().allSatisfy { $0.event.billingChannelCode == "unknown" })
    }

    @Test func selectedDatabasesAndDuplicates() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let home = dir.appending(path: ".gemini")
        let roots = ["antigravity", "antigravity-cli"].map { home.appending(path: $0 + "/conversations") }
        for root in roots { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
        let id = UUID().uuidString.lowercased() + ".db"
        let file = roots[0].appending(path: id)
        // Embedded usage fields are uncached input 10, total output 7, cache read 3 and split output 5 + 2.
        let hex = "0a16220a100a18072803480550029a01076d6f64656c2d41"
        do {
            let db = try SQLiteConnection(file, flags: SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE)
            try db.execute("CREATE TABLE gen_metadata(idx INTEGER, data BLOB)")
            try db.execute("INSERT INTO gen_metadata VALUES(0, X'\(hex)')")
        }
        try FileManager.default.copyItem(at: file, to: roots[1].appending(path: id))
        let source = LocalSource(kind: .antigravity, url: home)
        #expect(try SourceLocator.files(for: source).count == 2)
        let service = try TokenDogService(databaseURL: dir.appending(path: "ledger.sqlite"))
        let scan = try await service.refresh(source)
        #expect(scan.filesFailed == 0 && scan.imported == 1)
        let events = try await service.events()
        #expect(events.count == 1)
        let event = try #require(events.first)
        #expect(event.model == "model-A")
        #expect(event.input == 10 && event.output == 7 && event.cacheRead == 3 && event.total == 20)
        #expect(event.reasoning == nil && event.timestamp == nil)
        #expect(try await service.refresh(source).filesSkipped == 2)
        let copy = roots[1].appending(path: id)
        let writer = try SQLiteConnection(copy, flags: SQLITE_OPEN_READWRITE)
        try writer.execute("PRAGMA journal_mode=WAL")
        try writer.execute("UPDATE gen_metadata SET data=X'0a16220a100b18072803480550029a01076d6f64656c2d41'")
        let conflicting = try await service.refresh(source)
        #expect(conflicting.filesFailed == 1 && conflicting.imported == 0)
        #expect(try await service.events() == events)
        withExtendedLifetime(writer) {}
    }
}
