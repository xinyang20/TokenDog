import Foundation
import Testing
@testable import TokenDogCore

struct SubscriptionWindowTests {
    private let epoch = Date(timeIntervalSince1970: 1_780_000_000)

    private func sample(_ second: TimeInterval = 0, end: TimeInterval? = 600, start: TimeInterval? = nil,
                        cycle: SubscriptionCycle = .fiveHours, percent: Double? = 25,
                        cap: Double? = nil, used: Double? = nil, remaining: Double? = nil,
                        unit: String? = nil, scope: String = "account", pool: SubscriptionPool = .plan,
                        origin: SubscriptionObservationOrigin = .provider) -> SubscriptionWindowSample {
        SubscriptionWindowSample(plan: .openCodeGo, pool: pool, scope: scope, windowKey: "meter", label: "额度",
            cycle: cycle, observedAt: epoch.addingTimeInterval(second), startsAt: start.map(epoch.addingTimeInterval),
            resetsAt: end.map(epoch.addingTimeInterval), percentUsed: percent, cap: cap, used: used,
            remaining: remaining, unit: unit, origin: origin)
    }

    @Test func sparseSamplesKeepFirstLatestCapAndNativeUnits() throws {
        let first = sample(-300, percent: 0, cap: 80, unit: "请求")
        let recent = sample(-10, percent: 25)
        let newest = try #require(SubscriptionWindowRecord.group([recent, first, recent, first]).first)
        #expect(newest.first == first && newest.latest == recent && newest.observationCount == 2)
        #expect(newest.start == epoch.addingTimeInterval(600 - 5 * 3600))
        #expect(newest.boundarySource == .duration && newest.end == epoch.addingTimeInterval(600))
        #expect(newest.resolvedCap?.isDerived == false && newest.resolvedCap?.value == 80)
        #expect(newest.resolvedUsed?.isDerived == true && newest.resolvedUsed?.value == 20)
        #expect(newest.resolvedRemaining?.value == 60 && newest.resolvedRemaining?.unit == "请求")
        #expect(first.resolvedUsed?.value == 0)
        #expect(sample(percent: 100).resolvedCap == nil)
        #expect(sample(percent: 0).resolvedRemaining == nil)
        #expect(sample(percent: nil, cap: 100, remaining: 12, unit: "credits").resolvedUsed?.value == 88)
        #expect(sample(percent: nil, used: 45, remaining: 15, unit: "credits").resolvedCap?.isDerived == true)
        let wrongUnit = try #require(SubscriptionWindowRecord.group([first, sample(percent: 32, unit: "USD")]).first)
        #expect(wrongUnit.resolvedCap == nil && wrongUnit.resolvedUsed == nil)
        let nativeLeft = try #require(SubscriptionWindowRecord.group([first, sample(percent:nil, remaining:12, unit:"请求")]).first)
        #expect(nativeLeft.resolvedCap?.value == 80 && nativeLeft.resolvedUsed?.value == 68)
        let updatedCapacity = try #require(SubscriptionWindowRecord.group([first, sample(percent:50, remaining:12, unit:"请求")]).first)
        #expect(updatedCapacity.resolvedCap?.isDerived == true && updatedCapacity.resolvedCap?.value == 24)
        #expect(SubscriptionWindowRecord.group([sample(percent: nil, cap: 100)]).isEmpty)
    }

    @Test func staleAndUnknownAreNotBillableAndScopesStaySeparate() {
        let stale = sample(600), a = sample(-100), b = sample(scope: "other"), c = sample(pool: .shared)
        let withoutDates = [sample(-1, end: nil), sample(-5, end: nil)]
        let rows = SubscriptionWindowRecord.group([stale, a, b, c] + withoutDates)
        #expect(rows.count == 6)
        #expect(rows.first(where: { $0.latest == stale })?.isOutsideWindow == true)
        #expect(rows.filter { $0.interval != nil }.count == 3)
        #expect(rows.filter { $0.end == nil && $0.interval == nil }.count == 2)
    }

    @Test func resetsCorrectInterleavedForecastsAndSimultaneousConflicts() {
        let points = [sample(-100, end: 600), sample(-80, end: 610), sample(-60, end: 600), sample(-40, end: 610)]
        let corrected = SubscriptionWindowRecord.group(points.reversed())
        #expect(corrected.count == 1 && corrected[0].observationCount == 4)
        #expect(corrected[0].end == epoch.addingTimeInterval(610))
        for drift in [1.0, 119, 121] {
            let rows = SubscriptionWindowRecord.group([sample(-20,end:600),sample(-10,end:600+drift)])
            #expect(rows.count == (drift <= 120 ? 1 : 2))
            if drift > 120 {
                #expect(rows[1].endedEarly && rows[1].end == rows[0].start)
                #expect(rows.allSatisfy { $0.interval != nil })
            }
        }
        let tie = SubscriptionWindowRecord.group([sample(end: 600), sample(end: 800)])
        #expect(tie.count == 2 && tie.allSatisfy { $0.isSupersededForecast && $0.interval == nil })
    }

    @Test func codexLogResetJitterNeedsBridgingReadingsAndCannotDriftIndefinitely() {
        func log(_ at: Double, _ reset: Double) -> SubscriptionWindowSample {
            .init(plan: .chatGPT, pool: .plan, scope: "one", windowKey: "codex/primary", label: "7 天", cycle: .weekly,
                  observedAt: epoch.addingTimeInterval(at), resetsAt: epoch.addingTimeInterval(reset),
                  durationMinutes: 10080, percentUsed: 12, origin: .localLog)
        }
        let a = log(0, 600), b = log(1, 699), c = log(2, 763), d = log(3, 617)
        let same = SubscriptionWindowRecord.group([c, a, d, b])
        #expect(same.count == 1 && same.first?.observationCount == 4)
        #expect(SubscriptionWindowRecord.group([a, c]).count == 2)
        #expect(SubscriptionWindowRecord.group([a, b, c, log(3, 850)]).count == 2)
        #expect(SubscriptionWindowRecord.group([a, b, c, log(3, 485)]).count == 2)
        #expect(SubscriptionWindowRecord.group([a, b, c, log(900, 600 + 604800)]).count == 2)
    }

    @Test func bankedResetIgnoresDelayedReadingsOfTheReplacedWindow() throws {
        let week = 604_800.0
        func codex(_ at: Double, _ reset: Double, _ percent: Double, _ origin: SubscriptionObservationOrigin = .localLog) -> SubscriptionWindowSample {
            .init(plan: .chatGPT, pool: .plan, scope: "one", windowKey: "codex/primary", label: "7 天", cycle: .weekly,
                  observedAt: epoch.addingTimeInterval(at), resetsAt: epoch.addingTimeInterval(reset),
                  durationMinutes: 10080, percentUsed: percent, origin: origin)
        }
        let old = 3 * 86_400.0, fresh = 10 + week
        let points = [codex(-600, old, 98, .codexRPC), codex(-1, old, 100), codex(10, fresh, 0, .codexRPC), codex(11, old, 100),
                      codex(26, fresh + 1, 0), codex(42, old, 100), codex(57, old, 100), codex(63, fresh, 0), codex(400, fresh, 3, .codexRPC)]
        let rows = SubscriptionWindowRecord.group(points.reversed())
        #expect(rows.count == 2)
        let current = try #require(rows.first), previous = try #require(rows.last)
        #expect(current.start == epoch.addingTimeInterval(10) && current.boundarySource == .duration)
        #expect(current.observationCount == 4 && !current.endedEarly)
        #expect(previous.end == epoch.addingTimeInterval(10) && previous.endedEarly && previous.latest.percentUsed == 100)
        // A newer reset with no later reading is not confirmed and cannot hide the active window.
        let spurious = SubscriptionWindowRecord.group([codex(-600, old, 40), codex(10, fresh, 0), codex(20, old, 41)])
        #expect(spurious.count == 1 && spurious.first?.latest.percentUsed == 41 && spurious.first?.end == epoch.addingTimeInterval(old))
        #expect(spurious.first?.start == epoch.addingTimeInterval(old - week) && spurious.first?.endedEarly == false)
    }

    @Test func unstartedRollingWindowsDoNotBecomeHistory() throws {
        let hours = 5 * 3600.0
        let idle = [0.0, 300, 600, 605].map { sample($0, end: $0 + hours - 1, percent: 0) }
        let used = [sample(900, end: 900 + hours, percent: 2), sample(1200, end: 900 + hours, percent: 6)]
        let rows = SubscriptionWindowRecord.group(idle + used)
        #expect(rows.count == 1 && rows[0].observationCount == 2 && !rows[0].isUnstarted)
        #expect(rows[0].start == epoch.addingTimeInterval(900) && rows[0].boundarySource == .duration)
        let waiting = SubscriptionWindowRecord.group(idle)
        #expect(waiting.count == 1 && waiting[0].isUnstarted && waiting[0].latest == idle[3])
        let day = 86_400.0
        let quietDays = [sample(-day + 600, end: 0, cycle: .daily, percent: 0), sample(600, end: day, cycle: .daily, percent: 0)]
        let calendar = SubscriptionWindowRecord.group(quietDays)
        #expect(calendar.count == 2 && calendar.allSatisfy { !$0.isUnstarted })
    }

    @Test func idleCarryOverAfterResetIsDroppedWhenTheMeterStartsRolling() throws {
        let hours = 5 * 3600.0
        let used = [sample(0, end: hours, percent: 10), sample(hours - 60, end: hours, percent: 15)]
        let carried = [sample(hours + 210, end: 2 * hours, percent: 0), sample(hours + 1800, end: 2 * hours, percent: 0)]
        let rolling = [2100.0, 2400].map { sample(hours + $0, end: 2 * hours + $0 - 1, percent: 0) }
        let rows = SubscriptionWindowRecord.group(used + carried + rolling)
        let history = rows.filter { !$0.isUnstarted }
        #expect(rows.count == 2 && history.count == 1)
        #expect(history[0].end == epoch.addingTimeInterval(hours) && !history[0].endedEarly && history[0].observationCount == 2)
        // Without a rolling reading the carried window is still the provider's current answer.
        let waiting = SubscriptionWindowRecord.group(used + carried)
        #expect(waiting.count == 2 && waiting[0].latest == carried[1] && !waiting[0].endedEarly)
    }

    @Test func idleReadingInsideAStartedWindowDoesNotSplitIt() throws {
        let hours = 5 * 3600.0
        let points = [sample(0, end: hours, percent: 0.6), sample(300, end: 300 + hours - 1, percent: 0),
                      sample(600, end: hours, percent: 1), sample(900, end: 900 + hours - 1, percent: 0),
                      sample(1200, end: 1200 + hours - 1, percent: 0), sample(3600, end: 3600 + hours, percent: 1)]
        let rows = SubscriptionWindowRecord.group(points)
        #expect(rows.count == 2)
        let current = try #require(rows.first), earlier = try #require(rows.last)
        #expect(current.start == epoch.addingTimeInterval(3600) && current.observationCount == 1)
        #expect(earlier.start == epoch && earlier.observationCount == 2 && earlier.latest.percentUsed == 1)
        #expect(earlier.end == epoch.addingTimeInterval(899) && earlier.endedEarly)
    }

    @Test func adjacentMonthlyResetsNeedExactlyOneObservedPeriod() throws {
        let fmt = ISO8601DateFormatter()
        func month(_ observation: String, _ reset: String) throws -> SubscriptionWindowSample {
            try SubscriptionWindowSample(plan: .openCodeGo, pool: .plan, scope: "one", windowKey: "monthly",
                label: "每月", cycle: .monthly, observedAt: #require(fmt.date(from: observation)),
                resetsAt: #require(fmt.date(from: reset)), percentUsed: 1)
        }
        let a = try month("2026-02-22T00:00:00Z", "2026-02-28T00:00:00Z")
        let b = try month("2026-03-01T00:00:00Z", "2026-03-31T00:00:00Z")
        let c = try month("2026-05-01T00:00:00Z", "2026-05-31T00:00:00Z")
        let rows = SubscriptionWindowRecord.group([c, a, b])
        #expect(rows[1].start == a.resetsAt && rows[1].boundarySource == .previousReset)
        #expect(rows[0].boundarySource == .firstObservation && rows[2].boundarySource == .firstObservation)
        let day = 86_400.0
        let previous = sample(-100, end: 0, cycle: .daily)
        let now = sample(1000, end: day, cycle: .daily)
        let conflict = [sample(100, end: day, start: 0, cycle: .daily),
                        sample(200, end: day, start: -60, cycle: .daily)]
        #expect(SubscriptionWindowRecord.group([previous, now]).first?.boundarySource == .previousReset)
        #expect(SubscriptionWindowRecord.group([previous, now] + conflict).first?.start == epoch)
        let corrected = [sample(-150, end: 0, cycle: .daily), sample(-140, end: 600, cycle: .daily),
                         sample(100, end: day, cycle: .daily)]
        #expect(SubscriptionWindowRecord.group(corrected).first?.start == epoch.addingTimeInterval(100))
    }

    @Test func sourceCalendarHonorsDSTLeapMonthsAndClippedAnniversaries() throws {
        let fmt = ISO8601DateFormatter()
        func dated(_ reset: String, _ cycle: SubscriptionCycle, _ tz: String) throws -> SubscriptionWindowSample {
            let end = try #require(fmt.date(from: reset))
            return SubscriptionWindowSample(plan: .openCodeGo, pool: .plan, scope: "test", windowKey: "q",
                label: "", cycle: cycle, observedAt: end.addingTimeInterval(-600), resetsAt: end,
                timeZoneID: tz, percentUsed: 25)
        }
        let spring = try dated("2026-03-09T07:00:00Z", .daily, "America/Los_Angeles")
        #expect(SubscriptionWindowRecord.group([spring]).first?.interval?.duration == 82_800.0)
        let leap = try dated("2024-03-01T00:00:00Z", .monthly, "UTC")
        #expect(SubscriptionWindowRecord.group([leap]).first?.interval?.duration == 2_505_600.0)
        let clipped = try dated("2026-02-28T00:00:00Z", .monthly, "UTC")
        #expect(SubscriptionWindowRecord.group([clipped]).first?.start == clipped.observedAt)
    }

    private func directory() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions:0o700])
        return folder
    }

    @Test func archiveReopenMatchesAllSamplesAndSeparatesAccounts() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let other = sample(-20, scope: "other")
        var rows = (0..<240).map { sample(Double($0) - 300, end: $0.isMultiple(of: 2) ? 600 : 610) }
        rows += [sample(-175, end: 600, cap: 12, unit: "USD", origin: .manual), other]
        let archive = SubscriptionWindowArchive(directory: dir)
        try await archive.add(rows)
        try await archive.add(rows)
        let reopened = SubscriptionWindowArchive(directory: dir)
        #expect(try await reopened.records(scopes: ["account"]) == SubscriptionWindowRecord.group(rows.filter { $0.scope == "account" }))
        #expect(try await reopened.records(scopes: ["other"]) == SubscriptionWindowRecord.group([other]))
        #expect(try await reopened.records(scopes: ["absent"]).isEmpty)
    }

    @Test func legacyImportResumesNewAndPartialLinesAndSkipsCorruptRows() async throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let scope = UUID().uuidString, other = UUID().uuidString
        let archive = SubscriptionWindowArchive(directory: dir)
        func json(_ second: Double) throws -> Data {
            try JSONEncoder().encode(QuotaSnapshot(observedAt: epoch.addingTimeInterval(second),
                metrics: [QuotaMetric("5 小时", second, "%", epoch.addingTimeInterval(600))]))
        }
        let first = try json(5), second = try json(10), third = try json(15)
        let file = dir.appending(path: scope + ".jsonl")
        try (first + Data("\nbroken\n".utf8) + second).write(to: file)
        #expect(try await archive.migrateLegacy(provider: "go", scope: scope) == 1)
        #expect(try await archive.records(scopes: [scope]).first?.observationCount == 1)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([10]) + third + Data([10]))
        try handle.close()
        try (first + Data([10])).write(to: dir.appending(path: other + ".jsonl"))
        let reopened = SubscriptionWindowArchive(directory: dir)
        #expect(try await reopened.migrateLegacy(provider: "go", scope: scope) == 1)
        #expect(try await reopened.migrateLegacy(provider: "go", scope: other) == 0)
        #expect(try await reopened.records(scopes: [scope]).first?.observationCount == 3)
        #expect(try await reopened.records(scopes: [other]).first?.observationCount == 1)
        #expect(try await reopened.migrateLegacy(provider: "go", scope: scope) == 1)
        #expect(try await reopened.records(scopes: [scope]).first?.observationCount == 3)
    }
}
