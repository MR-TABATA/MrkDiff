import XCTest
import MrDiffCore
@testable import MrkDiffApp

final class DiffMapTests: XCTestCase {
    typealias G = DiffMapView.Geometry

    func testRowToYAndBack() {
        XCTAssertEqual(G.y(forRow: 0, totalRows: 100, height: 200), 0)
        XCTAssertEqual(G.y(forRow: 50, totalRows: 100, height: 200), 100)
        XCTAssertEqual(G.y(forRow: 100, totalRows: 100, height: 200), 200)
        XCTAssertEqual(G.y(forRow: 999, totalRows: 100, height: 200), 200, "範囲の外は端")
        XCTAssertEqual(G.row(forY: 100, totalRows: 100, height: 200), 50)
        XCTAssertEqual(G.row(forY: 200, totalRows: 100, height: 200), 99, "下端は最後の行（範囲を超えない）")
        XCTAssertEqual(G.row(forY: -5, totalRows: 100, height: 200), 0)
    }

    func testEmptyAndZeroHeightDoNotCrash() {
        XCTAssertEqual(G.y(forRow: 3, totalRows: 0, height: 100), 0)
        XCTAssertEqual(G.row(forY: 10, totalRows: 0, height: 100), 0)
        XCTAssertEqual(G.row(forY: 10, totalRows: 10, height: 0), 0)
    }

    func testThinSpanKeepsMinimumHeightAndStaysInside() {
        let top = DiffMapView.Span(start: 0, end: 1, kind: .changed)
        let b1 = G.band(for: top, totalRows: 10_000_000, height: 400)
        XCTAssertEqual(b1.height, G.minimumSpanHeight)
        let last = DiffMapView.Span(start: 9_999_999, end: 10_000_000, kind: .added)
        let b2 = G.band(for: last, totalRows: 10_000_000, height: 400)
        XCTAssertLessThanOrEqual(b2.y + b2.height, 400, "最後の行の塊が、地図の外へはみ出さない")
    }

    func testViewportHasMinimumHeight() {
        let v = G.viewport(0..<3, totalRows: 1_000_000, height: 300)
        XCTAssertEqual(v.height, G.minimumViewportHeight)
    }

    @MainActor func testSpansFromHunksSkipEqualAndUseVisualStart() {
        let hunks = [
            TextRows.Hunk(row: 2, rows: 3, kind: .changed),
            TextRows.Hunk(row: 10, rows: 1, kind: .added),
        ]
        // 1 列表示のように、行が 2 倍に開く並び。
        let spans = DiffMapView.spans(from: hunks) { $0 * 2 }
        XCTAssertEqual(spans, [
            .init(start: 4, end: 10, kind: .changed),
            .init(start: 20, end: 22, kind: .added),
        ])
    }
}
