import Foundation
import TokenDogCore
import XCTest

@testable import TokenDog

@MainActor final class RecoveryStateTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  private func item(_ label: String, percent: Double? = 0, at: Date? = nil) -> QuotaDisplayLine {
    QuotaDisplayLine(
      id: label, label: label, usedPercent: percent, value: percent.map { "\($0)%" } ?? "未知",
      reset: nil, observedAt: at ?? now)
  }
  private func state(
    _ lines: [QuotaDisplayLine], key: String = "go", error: Error? = nil, refreshing: Bool = false
  ) -> QuotaCardPresentation {
    QuotaCardPresentation(
      key: key, lines: lines, snapshot: nil, refreshing: refreshing,
      failed: error.map(QuotaProblem.init),
      connected: true, configured: true, minutes: 5, now: now)
  }

  func testZeroPartialStaleAndRefreshingAreIndependent() {
    let zero = item("5 小时")
    XCTAssertEqual(zero.usedPercent, 0)
    XCTAssertEqual(state([zero, item("本周")]).label, "正常")
    XCTAssertEqual(state([zero, item("本周"), item("本月")]).label, "正常")
    XCTAssertEqual(state([item("本周", at: now.addingTimeInterval(-3600))]).label, "正常")
    XCTAssertEqual(state([zero], refreshing: true).label, "正在刷新")
    XCTAssertEqual(state([item("主窗口", percent: nil)], key: "codex").label, "部分可用")
    XCTAssertEqual(state([zero], error: QuotaFailure.forbidden).label, "保留的旧值")
    XCTAssertEqual(state([], error: QuotaFailure.credential).label, "凭据失效")
    let sourced = QuotaCardPresentation(
      key: "antigravity", lines: [zero], snapshot: nil, refreshing: false, failed: nil,
      connected: true, configured: false, minutes: 5, now: now, origin: "agy")
    XCTAssertEqual(sourced.label, "正常")
  }

  func testUntrustedErrorsNeverDisplaySensitiveText() {
    let error = NSError(
      domain: NSURLErrorDomain, code: NSURLErrorTimedOut,
      userInfo: [NSLocalizedDescriptionKey: "PRIVATE_ENDPOINT_WITH_TOKEN"])
    let problem = QuotaProblem(error)
    XCTAssertFalse((problem.label + problem.action).contains("PRIVATE"))
    XCTAssertFalse(PriceUpdateView.previewError(error).contains("PRIVATE"))
    XCTAssertTrue(PriceUpdateView.previewError(error).contains("重试"))
  }

  func testEmptyLedgerIsNotAnEmptySuccessfulCursorPage() async {
    let store = DesktopStore()
    do {
      _ = try await store.pendingCursorRows(page: 4, limit: 50)
      XCTFail("未开始读取账本时，应区别于已确认无待核对行")
    } catch { XCTAssertEqual(error as? ImportError, .noSource) }
    XCTAssertEqual(CursorReviewPage(rows: [], total: 101, page: 2, size: 50).last, 2)
  }

  func testCursorPagesDoNotOmitOrRepeatAmbiguousRows() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appending(path: "ledger.sqlite")
    let ledger = try UsageLedger(url: url)
    let rows = (0..<101).map {
      UsageEvent(id: "legacy-\($0)", source: .cursor, sessionID: "example",
        timestamp: Date(timeIntervalSince1970: Double($0)), input: 1, output: 2)
    }
    try ledger.upsert(rows)
    let service = try TokenDogService(databaseURL: url)
    let first = try await CursorReviewPage.read(service,page:0,limit:50)
    let second = try await CursorReviewPage.read(service,page:1,limit:50)
    let last = try await CursorReviewPage.read(service,page:99,limit:50)
    XCTAssertEqual(first.total, 101)
    XCTAssertEqual(first.rows.count, 50)
    XCTAssertEqual(second.rows.count, 50)
    XCTAssertEqual(last.page, 2)
    XCTAssertEqual(last.rows.count, 1)
    XCTAssertEqual(Set((first.rows + second.rows + last.rows).map(\.id)).count, 101)
  }
}
