import XCTest
import TokenDogCore
@testable import TokenDog

final class OfficialWindowEntryTests: XCTestCase {
    @MainActor func testQuotaCardShowsAbsoluteCapacityBeforeOpeningHistory() throws {
        let center = QuotaCenter(demoState: .empty)
        let raw = #"{"data":{"limits":[{"type":"CREDIT_LIMIT","unit":3,"number":5,"usage":900,"currentValue":0,"remaining":900}]}}"#
        let snap = try QuotaDecoder.decode(Data(raw.utf8), for: .glmCN)
        try center.keep(snap, key: "glmCN")
        let line = try XCTUnwrap(center.lines(for: "glmCN").first)
        XCTAssertTrue(line.value.contains("900") && line.value.contains("积分"))
        XCTAssertNil(line.usedPercent)
    }

    func testVerifiedFieldsAndUnitSurviveWithoutInventingCapacity() throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        var entry = VisibleWindowDraft()
        entry.label = "本周用量"
        entry.observed = now
        entry.percent = "28.5"
        let percentage = try entry.sample(now: now)
        XCTAssertEqual(percentage.percentUsed, 28.5)
        XCTAssertNil(percentage.cap)
        XCTAssertNil(percentage.resetsAt)
        entry.cap = "120"
        XCTAssertThrowsError(try entry.sample(now: now))
        entry.unit = "credits"
        entry.used = "80"
        entry.remaining = "40"
        entry.start = now.addingTimeInterval(-1200)
        entry.end = now.addingTimeInterval(3600)
        entry.percent = ""
        let original = try entry.sample(now: now)
        XCTAssertEqual(original.cap, 120)
        XCTAssertEqual(original.remaining, 40)
        entry.percent = "20"
        XCTAssertThrowsError(try entry.sample(now: now))
        entry.percent = "67"
        _ = try entry.sample(now: now)
        entry.percent = ""
        entry.remaining = "55"
        XCTAssertThrowsError(try entry.sample(now: now))
        entry.remaining = "40"
        entry.end = now
        XCTAssertThrowsError(try entry.sample(now: now))
    }

    func testPoolsCannotCrossPlans() throws {
        var entry = VisibleWindowDraft()
        entry.label = "旧版月额度"
        entry.percent = "50"
        entry.plan = .xSubscription
        entry.pool = .otherModels
        XCTAssertThrowsError(try entry.sample())
        entry.pool = .shared
        XCTAssertEqual(try entry.sample().pool, .shared)
    }
}
