import Foundation
import Testing
@testable import TokenDogCore

struct QuotaForecastTests {
    let t = Date(timeIntervalSince1970: 1_800_000_000)
    func sample(_ used: Double?, elapsed: Double = 3600, duration: Double = 18000,
                cap: Double? = nil, absolute: Double? = nil, pool: SubscriptionPool = .factoryStandard) -> SubscriptionWindowSample {
        .init(plan: .factory, pool: pool, scope: "synthetic", windowKey: "pool", label: "", cycle: .reported,
              observedAt: t, startsAt: t.addingTimeInterval(-elapsed), resetsAt: t.addingTimeInterval(duration - elapsed),
              percentUsed: used, cap: cap, used: absolute, unit: "tokens")
    }
    func test(_ s: SubscriptionWindowSample, delay: Double = 0, retained: Bool = false, recent: [ForecastPoint] = []) -> QuotaForecast {
        .calculate(sample: s, now: t.addingTimeInterval(delay), refreshMinutes: 5, retained: retained, history: .init(recent: recent))
    }
    @Test func averageAndBoundary() throws {
        for (used, endRemaining) in [(10.0, 50.0), (20.0, 0.0), (40.0, 0.0)] {
            let s = sample(used)
            guard case .pace(let p) = test(s, delay: 600) else { Issue.record("expected pace"); continue }
            #expect(p.expected == 20 && p.deviation == used - 20)
            #expect(p.average.hourlyRate == used)
            #expect(p.average.remainingAtReset == endRemaining)
            #expect((try #require(p.average.exhaustion) < p.reset) == (used > 20))
            #expect(p.dailyAllowance == nil)
        }
        guard case .pace(let weekly) = test(sample(nil, elapsed: 86400, duration: 7 * 86400, cap: 200, absolute: 20)) else {
            Issue.record("weekly absolute"); return
        }
        #expect(weekly.observation.used == 10 && weekly.dailyAllowance == 15)
    }
    @Test func startsWhenElapsedTimeOrUsageReachesThreePercent() {
        #expect(test(sample(2.99, elapsed: 539)) == .unavailable(.starting))
        #expect(test(sample(10, elapsed: 0)) == .unavailable(.starting))

        guard case .pace = test(sample(1, elapsed: 540)) else {
            Issue.record("expected forecast at the elapsed-time threshold"); return
        }
        let early = sample(nil, elapsed: 120, cap: 200, absolute: 6)
        guard case .pace(let pace) = test(early) else {
            Issue.record("expected forecast at the usage threshold"); return
        }
        #expect(pace.average.hourlyRate == 90)
    }

    @Test func exclusionsAndFreshness() {
        #expect(test(sample(0)) == .unavailable(.unused))
        #expect(test(sample(100)) == .unavailable(.exhausted))
        #expect(test(sample(nil, absolute: 9)) == .unavailable(.unknownCap))
        #expect(test(sample(10), delay: 901) == .unavailable(.stale))
        #expect(test(sample(10), retained: true) == .unavailable(.stale))
        #expect(test(sample(10), delay: 14400) == .unavailable(.expired))
        #expect(test(sample(10, pool: .prepaid)) == .unavailable(.nonPeriodic))
    }

    @Test func recentRateAndCorrections() {
        func point(_ age: Double, _ used: Double) -> ForecastPoint { .init(t.addingTimeInterval(-age), used) }
        for (points, result) in [([point(1199, 28)], QuotaForecast.Recent.insufficient),
                                 ([point(2400, 26), point(1800, 25)], .decreased),
                                 ([point(4000, 24)], .insufficient)] {
            guard case .pace(let pace) = test(sample(30), recent: points) else { Issue.record(); continue }
            #expect(pace.recent == result)
        }
        guard case .pace(let pace) = test(sample(30), recent: [point(2400, 20)]),
              case .estimate(let recent) = pace.recent else { Issue.record(); return }
        #expect(recent == 15 && pace.blended && pace.forecast.hourlyRate == 15)
    }

    @Test func forecastBlendsRecentPaceIntoWindowAverage() throws {
        func point(_ age: Double, _ used: Double) -> ForecastPoint { .init(t.addingTimeInterval(-age), used) }
        let decayHours: Double = 2 / log(2)
        guard case .pace(let plain) = test(sample(30)) else { Issue.record(); return }
        #expect(!plain.blended && plain.forecast == plain.average)

        guard case .pace(let slower) = test(sample(30), recent: [point(2400, 20)]) else { Issue.record(); return }
        let end = try #require(slower.forecast.exhaustion)
        #expect(end > (try #require(slower.average.exhaustion)) && end < slower.reset)
        #expect(abs(slower.forecast.used(at: end) - 100) < 1e-6)
        #expect(abs(slower.forecast.used(at: t.addingTimeInterval(36)) - 30.15) < 1e-3)
        let twoHours: Double = 30 + 30 * 2 - 15 * decayHours / 2
        #expect(abs(slower.forecast.used(at: t.addingTimeInterval(7200)) - twoHours) < 1e-6)

        let weekly = sample(10, elapsed: 86400, duration: 7 * 86400)
        guard case .pace(let busy) = test(weekly, recent: [point(3600, 5)]) else { Issue.record(); return }
        #expect(busy.average.remainingAtReset == 30 && busy.forecast.exhaustion == nil)
        let extra: Double = (5 - 10.0 / 24) * decayHours
        #expect(abs(busy.average.remainingAtReset - busy.forecast.remainingAtReset - extra) < 1e-6)
    }

    @Test func archiveBoundsSamplingAndInvalidation() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let archive = SubscriptionWindowArchive(directory: folder)
        let start = t.addingTimeInterval(-7200)
        func row(_ i: Int, _ value: Double, pool: SubscriptionPool = .factoryCore) -> SubscriptionWindowSample {
            .init(plan: .factory, pool: pool, scope: "example", windowKey: "5h", label: "", cycle: .fiveHours,
                  observedAt: start.addingTimeInterval(Double(i * 10)), startsAt: start, resetsAt: t.addingTimeInterval(10800), percentUsed: value)
        }
        let latest = row(720, 72)
        try await archive.add((0...720).map { row($0, Double($0) / 10) } + [row(719, 99, pool: .factoryStandard)])
        let loaded = try await archive.forecastHistory(for: latest, since: start)
        #expect(loaded.curve.count == 300 && loaded.curve.first?.date == start && loaded.curve.last?.date == t)
        #expect(loaded.recent.count == 361 && loaded.recent.map(\.used).max() == 72)
        try await archive.add([row(719, 98)])
        let corrected = try await archive.forecastHistory(for: latest, since: start)
        #expect(corrected.recent.contains { $0.used == 98 })
        let other = SubscriptionWindowArchive(directory: folder)
        try await other.add([row(719, 93)])
        let external = try await archive.forecastHistory(for: latest, since: start)
        #expect(external.recent.contains { $0.used == 93 })
        #expect(!external.recent.contains { $0.used == 98 })
    }
}
