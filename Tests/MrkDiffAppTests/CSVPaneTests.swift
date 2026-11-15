import XCTest
import MrDiffCore
@testable import MrkDiffApp

@MainActor
final class CSVPaneTests: XCTestCase {
    private func pane(_ l: String, _ r: String) -> CSVPane {
        _ = NSApplication.shared
        let t = TableRows(left: CSV.parse(Data(l.utf8), delimiter: 44), right: CSV.parse(Data(r.utf8), delimiter: 44))
        return CSVPane(table: t, infoText: "", byteCount: l.utf8.count + r.utf8.count)
    }

    func test_左右の行数と列数がそろい_違いの一覧が出る() {
        let p = pane("a,b\n1,2\n3,4\n", "a,b\n1,X\n")
        XCTAssertEqual(p.leftTableForTesting.numberOfRows, p.rightTableForTesting.numberOfRows)
        XCTAssertEqual(p.leftTableForTesting.numberOfColumns, 2)
        XCTAssertEqual(p.spotTitles.count, p.table.hunks.count)
        XCTAssertFalse(p.summary.isEmpty)
    }

    func test_違いが無ければ違いなしの要約() {
        let p = pane("a,b\n", "a,b\n")
        XCTAssertEqual(p.summary, S.identical)
        XCTAssertTrue(p.spotTitles.isEmpty)
        XCTAssertNil(p.revealNextSpot())
    }

    func test_次の違い_前の違いへ飛べて_端では止まる() {
        let p = pane("1\n2\n3\n4\n5\n", "1\nX\n3\nY\n5\n")
        XCTAssertEqual(p.revealNextSpot(), 0)
        XCTAssertEqual(p.revealNextSpot(), 1)
        XCTAssertNil(p.revealNextSpot())
        XCTAssertEqual(p.revealPreviousSpot(), 0)
        XCTAssertNil(p.revealPreviousSpot())
    }

    func test_列の幅は上限と下限の内側() {
        let p = pane("a,\(String(repeating: "x", count: 500))\n", "a,b\n")
        XCTAssertTrue(p.columnWidthsForTesting.allSatisfy { $0 >= 48 && $0 <= 300 })
    }

    func test_空のファイルでも落ちない() {
        let p = pane("", "")
        XCTAssertEqual(p.summary, S.identical)
    }
}
