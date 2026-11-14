import XCTest
import AppKit
import MrDiffCore
@testable import MrkDiffApp

/// 編集画面：左右の行数がそろい、片側にしか無い行の反対側はゴースト（空）になる。
@MainActor
final class TextEditPaneTests: XCTestCase {

    private func pane(_ a: String, _ b: String) -> TextEditPane {
        _ = NSApplication.shared
        return TextEditPane(rows: TextRows(diff: compareText(a, b), collapseIdentical: false))
    }

    private func lines(_ s: String) -> [String] {
        var parts = s.components(separatedBy: "\n")
        if parts.last == "" { parts.removeLast() }
        return parts
    }

    func testBothSidesHaveTheSameNumberOfLinesWithGhostsOnTheMissingSide() {
        let p = pane("a\nb\nc\nd\n", "a\nX\nb\nd\n")      // X を足し、c を消す
        let l = lines(p.leftString), r = lines(p.rightString)
        XCTAssertEqual(l.count, r.count, "行数がそろう（そろわないと、左右の行が、ずれる）")
        XCTAssertEqual(l.count, p.lineCountForTesting)
        XCTAssertEqual(zip(p.leftGhost, l).filter { $0.0 }.map(\.1), [""], "ゴースト行は空")
        XCTAssertEqual(p.leftGhost.filter { $0 }.count, 1)
        XCTAssertEqual(p.rightGhost.filter { $0 }.count, 1)
    }

    func testRealLinesKeepTheirTextAndGhostsAreNotRealLines() {
        let p = pane("one\ntwo\nthree\n", "one\nthree\n")
        let real = zip(lines(p.leftString), p.leftGhost).filter { !$0.1 }.map(\.0)
        XCTAssertEqual(real, ["one", "two", "three"], "ゴーストを除くと、元のファイルの行そのまま")
        let realRight = zip(lines(p.rightString), p.rightGhost).filter { !$0.1 }.map(\.0)
        XCTAssertEqual(realRight, ["one", "three"])
    }

    func testIdenticalFilesHaveNoGhosts() {
        let p = pane("x\ny\n", "x\ny\n")
        XCTAssertFalse(p.leftGhost.contains(true))
        XCTAssertFalse(p.rightGhost.contains(true))
        XCTAssertEqual(p.spotTitles.count, 0)
    }

    func testEmptyRealLineIsNotAGhost() {
        // 空行は、本物の行。ゴーストと取り違えると、保存で消してしまう。
        let p = pane("a\n\nb\n", "a\n\nb\n")
        XCTAssertEqual(p.leftGhost, [false, false, false])
    }

    func testSpotTitlesMatchTheTable() {
        let rows = TextRows(diff: compareText("a\nb\nc\n", "a\nB\nc\n"), collapseIdentical: false)
        XCTAssertEqual(TextEditPane(rows: rows).spotTitles, TextTable.spotTitles(rows: rows, structuredLabels: nil))
    }
}
