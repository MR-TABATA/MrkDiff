import XCTest
import AppKit
import MrDiffCore
@testable import MrkDiffApp

/// マージのあとに表を作り直しても、画面の位置は動かない。選ぶ違いは呼び出し側が決める。
@MainActor
final class TextTablePositionTests: XCTestCase {

    private func text(changing lines: Set<Int>) -> String {
        (1...400).map { lines.contains($0) ? "line \($0) CHANGED" : "line \($0)" }.joined(separator: "\n") + "\n"
    }

    private func table(_ changed: Set<Int>) -> TextTable {
        let t = TextTable(rows: TextRows(diff: compareText(text(changing: []), text(changing: changed))))
        t.scrollView.frame = NSRect(x: 0, y: 0, width: 800, height: 400)
        t.scrollView.layoutSubtreeIfNeeded()
        return t
    }

    func testRestoreKeepsTopRow() throws {
        _ = NSApplication.shared
        let before = table([61, 121, 181, 241, 301, 361])
        before.reveal(spot: 2)
        before.scrollView.layoutSubtreeIfNeeded()
        let top = try XCTUnwrap(before.topLine(onLeft: true))
        let topRow = before.tableView.topVisibleRow

        // 181 行目を適用したあと（右だけ直る）。表を作り直して、控えた行へ戻す。
        let after = table([61, 121, 241, 301, 361])
        after.restore(line: top, onLeft: true)
        after.scrollView.layoutSubtreeIfNeeded()

        XCTAssertEqual(after.tableView.topVisibleRow, topRow)
        XCTAssertNil(after.currentHunkIndex)          // restore 自体は違いを選ばない

        // 適用した違い（添字 2）の「次」＝同じ添字を、画面を動かさずに選ぶ。
        XCTAssertEqual(after.selectSpot(2), 2)
        after.scrollView.layoutSubtreeIfNeeded()
        XCTAssertEqual(after.currentHunkIndex, 2)
        XCTAssertEqual(after.tableView.topVisibleRow, topRow)
        // 範囲の外は端の違い。
        XCTAssertEqual(after.selectSpot(99), 4)
    }

    /// 表の違いの行をクリックすると、その違いが選ばれる（適用アイコンが押せる）。違いの外なら選ばれない。
    func testClickingRowSelectsItsHunk() {
        _ = NSApplication.shared
        let t = table([61, 121, 181])
        var notified: [Int?] = []
        t.onSpotSelected = { notified.append($0) }
        let hunkRow = t.rows.hunks[1].row
        t.tableView.selectRowIndexes(IndexSet(integer: hunkRow), byExtendingSelection: false)
        XCTAssertEqual(t.currentHunkIndex, 1)
        XCTAssertEqual(notified, [1])
        t.tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)   // 違いの外
        XCTAssertNil(t.currentHunkIndex)
    }
}
