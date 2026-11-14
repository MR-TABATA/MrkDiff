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

/// 打つ → 止まる → 比較がやり直される。
@MainActor
final class TextEditPaneTypingTests: XCTestCase {

    private func pane(_ a: String, _ b: String) -> TextEditPane {
        _ = NSApplication.shared
        return TextEditPane(rows: TextRows(diff: compareText(a, b), collapseIdentical: false))
    }

    /// 段落 `index` の先頭の文字位置。
    private func start(_ tv: NSTextView, _ index: Int) -> Int {
        TextEditPane.scan(tv.textStorage!)[index].start
    }

    /// 本物の入力経路（カーソルを置いて、`insertText`）で打つ。直前の文字の属性ではなく、
    /// 入力用の属性が使われる（ゴースト行の目印を引き継がないことの確認にもなる）。
    private func type(_ text: String, into tv: NSTextView, at location: Int, replacing length: Int = 0) {
        tv.setSelectedRange(NSRange(location: location, length: length))
        tv.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }

    func testTypingAChangeProducesADifferenceAfterSettling() {
        let p = pane("a\nb\nc\n", "a\nb\nc\n")
        XCTAssertEqual(p.rows.hunks.count, 0)
        type("X", into: p.leftTextView, at: start(p.leftTextView, 1) + 1)   // b → bX
        p.settle()
        XCTAssertEqual(p.rows.hunks.count, 1)
        XCTAssertEqual(TextEditPane.realText(of: p.leftTextView), "a\nbX\nc\n")
        XCTAssertEqual(TextEditPane.realText(of: p.rightTextView), "a\nb\nc\n", "反対側は変わらない")
    }

    func testInsertingALineGivesTheOtherSideAGhost() {
        let p = pane("a\nb\n", "a\nb\n")
        type("NEW\n", into: p.leftTextView, at: start(p.leftTextView, 1))
        p.settle()
        XCTAssertEqual(p.leftGhost, [false, false, false])
        XCTAssertEqual(p.rightGhost, [false, true, false], "右の同じ位置にゴースト行が入る")
        XCTAssertEqual(TextEditPane.realText(of: p.rightTextView), "a\nb\n", "ゴーストは、本文に入らない")
    }

    func testTypingIntoAGhostLineMakesItARealLine() {
        let p = pane("a\nb\nc\n", "a\nc\n")
        XCTAssertEqual(p.rightGhost, [false, true, false])
        type("b", into: p.rightTextView, at: start(p.rightTextView, 1))
        p.settle()
        XCTAssertEqual(TextEditPane.realText(of: p.rightTextView), "a\nb\nc\n")
        XCTAssertEqual(p.rows.hunks.count, 0, "同じになった")
        XCTAssertFalse(p.rightGhost.contains(true))
    }

    func testAnEmptyLineTypedWithEnterIsRealNotAGhost() {
        // ゴースト行のすぐ後ろで Enter を押して作った空行は、本物（保存で消してはいけない）。
        let p = pane("a\nb\nc\n", "a\nc\n")
        let tv = p.rightTextView
        type("\n", into: tv, at: start(tv, 2))          // c の前に空行
        p.settle()
        XCTAssertEqual(TextEditPane.realText(of: tv), "a\n\nc\n")
    }

    func testCaretStaysOnTheSameRealLineAndColumnAcrossSettling() {
        let p = pane("a\nb\nc\nd\n", "a\nc\nd\n")        // 右の 1 行目（b の位置）がゴースト
        let right = p.rightTextView
        let target = start(right, 3) + 1                // 右の d の行の 2 文字目（"d" の後ろ）
        right.setSelectedRange(NSRange(location: target, length: 0))
        type("X", into: p.leftTextView, at: start(p.leftTextView, 0))   // 左を打つ → 比較がやり直される
        p.settle()
        let paragraphs = TextEditPane.scan(right.textStorage!)
        let loc = right.selectedRange().location
        let line = paragraphs.lastIndex { $0.start <= loc }!
        let text = (right.string as NSString).substring(with: NSRange(location: paragraphs[line].start, length: 1))
        XCTAssertEqual(text, "d", "カーソルは、d の行のまま")
        XCTAssertEqual(loc - paragraphs[line].start, 1, "同じ桁")
    }

    func testSettleWaitsWhileComposing() {
        // 変換中（marked text）は、組み直さない。直接は確かめにくいので、組み直しが同じ内容を返すこと（べき等）を確かめる。
        let p = pane("a\nb\n", "a\nB\n")
        let before = (p.leftString, p.rightString, p.leftGhost, p.rightGhost)
        p.settle()
        XCTAssertEqual(p.leftString, before.0)
        XCTAssertEqual(p.rightString, before.1)
        XCTAssertEqual(p.leftGhost, before.2)
        XCTAssertEqual(p.rightGhost, before.3)
    }

    func testRealTextOfAPaneWithoutEditsEqualsTheOriginalLines() {
        let a = "one\n\ntwo\nthree\n", b = "one\nX\ntwo\n"
        let p = pane(a, b)
        XCTAssertEqual(TextEditPane.realText(of: p.leftTextView), a)
        XCTAssertEqual(TextEditPane.realText(of: p.rightTextView), b)
    }
}
