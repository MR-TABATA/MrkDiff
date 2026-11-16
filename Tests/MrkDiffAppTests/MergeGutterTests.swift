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

    func testSpineIsAlwaysShownSideBySideButArrowsOnlyWhenMergeable() throws {
        _ = NSApplication.shared
        let t = table()
        XCTAssertEqual(gutterColumn(t)?.isHidden, false, "左右の境の線と帯は、書き込めなくても出す（履歴のプレビューなど）")
        let col = t.tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("gutter"))
        let row = try XCTUnwrap(t.rows.hunks.first?.row)
        func arrows() -> Bool {
            (t.tableView.view(atColumn: col, row: row, makeIfNecessary: true) as? MergeGutterCell)?.subviews.contains { !$0.isHidden } ?? false
        }
        XCTAssertFalse(arrows(), "書き込めない表示では、矢印を出さない")
        t.isMergeable = true
        XCTAssertTrue(gutterColumn(t)?.isHidden == false)
        t.tableView.reloadData()
        XCTAssertTrue(arrows())
        t.isMergeable = false
        t.tableView.reloadData()
        XCTAssertFalse(arrows())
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

    func testTappingChecksThatHunkAndDirectionAndTappingAgainUnchecks() throws {
        _ = NSApplication.shared
        let t = table()
        t.isMergeable = true
        var counts: [Int] = []
        t.onChecksChanged = { counts.append($0) }
        let second = try XCTUnwrap(t.rows.hunks.last?.row)
        let col = t.tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("gutter"))
        func cell() throws -> MergeGutterCell {
            try XCTUnwrap(t.tableView.view(atColumn: col, row: second, makeIfNecessary: true) as? MergeGutterCell)
        }
        try cell().onRight?()
        XCTAssertEqual(t.checks, [1: .right], "2 つ目の違い（添字 1）を、右へ")
        try cell().onLeft?()
        XCTAssertEqual(t.checks, [1: .left], "別の向きを押すと、向きが替わる（両方にはならない）")
        try cell().onLeft?()
        XCTAssertTrue(t.checks.isEmpty, "同じ向きをもう一度押すと外れる")
        XCTAssertEqual(counts, [1, 1, 0])
    }

    func testOnlyTheCheckedArrowRemainsVisible() throws {
        _ = NSApplication.shared
        let t = table()
        t.isMergeable = true
        let row = try XCTUnwrap(t.rows.hunks.first?.row)
        let col = t.tableView.column(withIdentifier: NSUserInterfaceItemIdentifier("gutter"))
        func visibleButtons() throws -> Int {
            let c = try XCTUnwrap(t.tableView.view(atColumn: col, row: row, makeIfNecessary: true) as? MergeGutterCell)
            return c.subviews.filter { !$0.isHidden }.count
        }
        XCTAssertEqual(try visibleButtons(), 2, "未チェックは、両方の向きを出す")
        t.toggleCheck(hunk: 0, target: .right)
        XCTAssertEqual(try visibleButtons(), 1, "チェックしたら、その向きだけ残す")
        t.clearChecks()
        XCTAssertEqual(try visibleButtons(), 2)
    }

    func testChecksAreIgnoredWhenNotMergeableOrOutOfRange() {
        _ = NSApplication.shared
        let t = table()
        t.toggleCheck(hunk: 0, target: .right)
        XCTAssertTrue(t.checks.isEmpty, "書き込めない表示では、チェックを入れない")
        t.isMergeable = true
        t.toggleCheck(hunk: 99, target: .right)
        XCTAssertTrue(t.checks.isEmpty)
    }
}
