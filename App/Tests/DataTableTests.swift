import SwiftUI
import XCTest
@testable import TokenDog

@MainActor final class DataTableTests: XCTestCase {
    func testColumnsShareTheWidthAndTheLowestRankLeavesFirst() throws {
        let least: [CGFloat] = [100, 100, 80, 80], ideal: [CGFloat] = [120, 200, 100, 100]
        func widths(_ available: CGFloat) -> [CGFloat?] {
            ColumnFit.widths(min: least, ideal: ideal, rank: [nil, nil, 2, 1], spacing: 10, available: available)
        }
        // With room to spare every column is shown and grows in proportion to its ideal width.
        let wide = widths(1070)
        XCTAssertEqual(wide.compactMap { $0 }.reduce(0, +), 1040, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(wide[1]) / XCTUnwrap(wide[0]), 200.0 / 120, accuracy: 0.01)
        // Between the minimum and the ideal widths no column is narrower than its minimum.
        let tight = widths(430)
        XCTAssertEqual(tight.compactMap { $0 }.reduce(0, +), 400, accuracy: 0.01)
        for (width, floor) in zip(tight, least) { XCTAssertGreaterThanOrEqual(try XCTUnwrap(width), floor) }
        // Below the minimum widths the lowest rank is hidden first, and columns without a rank stay.
        XCTAssertEqual(widths(380).map { $0 != nil }, [true, true, true, false])
        XCTAssertEqual(widths(380).compactMap { $0 }.reduce(0, +), 360, accuracy: 0.01)
        XCTAssertEqual(widths(250).map { $0 != nil }, [true, true, false, false])
        XCTAssertEqual(widths(150), [100, 100, nil, nil])
    }

    func testChoosingAColumnNameSetsItsFirstDirectionThenReverses() {
        var sort = TableSort(key: "time")
        XCTAssertFalse(sort.ascending)
        sort.choose(ColumnTitle("模型", "model", ascendingFirst: true))
        XCTAssertEqual(sort, TableSort(key: "model", ascending: true))
        sort.choose(ColumnTitle("模型", "model", ascendingFirst: true))
        XCTAssertEqual(sort, TableSort(key: "model", ascending: false))
        sort.choose(ColumnTitle("Token", "tokens"))
        XCTAssertEqual(sort, TableSort(key: "tokens", ascending: false))
        sort.choose(ColumnTitle<String>("价目"))
        XCTAssertEqual(sort, TableSort(key: "tokens", ascending: false))
    }

    func testInspectorWidthFollowsThePageBetweenItsBounds() {
        XCTAssertEqual(RequestInspector.width(in: 600), RequestInspector.minimumWidth)
        XCTAssertEqual(RequestInspector.width(in: 1100), 352, accuracy: 0.01)
        XCTAssertEqual(RequestInspector.width(in: 2400), RequestInspector.maximumWidth)
        XCTAssertLessThan(RequestInspector.minimumWidth, RequestInspector.maximumWidth)
    }
}
