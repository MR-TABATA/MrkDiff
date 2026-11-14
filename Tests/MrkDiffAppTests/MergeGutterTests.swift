import XCTest
import AppKit
import MrDiffCore
@testable import MrkDiffApp

/// 差分の横の [→][←]。生の中身のときだけ列が出て、押すと「その違い・その向き」が窓へ渡る。
@MainActor
final class MergeGutterTests: XCTestCase {

    private func table() -> TextTable {
        let a = (1...50).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let b = (1...50).map { $0 == 10 || $0 == 40 ? "line \($0) CHANGED" : "line \($0)" }.joined(separator: "\n") + "\n"
        let t = TextTable(rows: TextRows(diff: compareText(a, b)))
        t.scrollView.frame = NSRect(x: 0, y: 0, width: 900, height: 400)
        t.scrollView.layoutSubtreeIfNeeded()
        return t
    }

    private func gutterColumn(_ t: TextTable) -> NSTableColumn? {
        t.tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("gutter"))
    }

    func testColumnIsHiddenUnlessTheContentIsMergeable() {
        _ = NSApplication.shared
        let t = table()
        XCTAssertEqual(gutterColumn(t)?.isHidden, true, "既定は出さない（整形し直した表示などは書き戻せない）")
        t.isMergeable = true
        XCTAssertEqual(gutterColumn(t)?.isHidden, false)
        t.isMergeable = false
        XCTAssertEqual(gutterColumn(t)?.isHidden, true)
    }

    func testArrowsAppearOnlyOnTheFirstRowOfEachHunk() throws {
        _ = NSApplication.shared
        let t = table()
        t.isMergeable = true
        let hunkRows = Set(t.rows.hunks.map(\.row))
        XCTAssertEqual(hunkRows.count, 2)
        let col = try XCTUnwrap(t.tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("gutter")) as Int?)
        var withArrows = Set<Int>()
        for row in 0..<t.rows.rowCount {
            guard let cell = t.tableView.view(atColumn: col, row: row, makeIfNecessary: true) as? MergeGutterCell else { continue }
            if cell.subviews.contains(where: { !$0.isHidden }) { withArrows.insert(row) }
        }
        XCTAssertEqual(withArrows, hunkRows)
    }

    func testTappingReportsThatHunkAndDirection() throws {
        _ = NSApplication.shared
        let t = table()
        t.isMergeable = true
        var got: [(Int, TextRows.MergeTarget)] = []
        t.onApply = { got.append(($0, $1)) }
        let second = try XCTUnwrap(t.rows.hunks.last?.row)
        let col = t.tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("gutter"))
        let cell = try XCTUnwrap(t.tableView.view(atColumn: col, row: second, makeIfNecessary: true) as? MergeGutterCell)
        cell.onRight?()
        cell.onLeft?()
        XCTAssertEqual(got.map(\.0), [1, 1], "2 つ目の違い（添字 1）")
        XCTAssertEqual(got.map { $0.1 == .right }, [true, false])
    }
}
