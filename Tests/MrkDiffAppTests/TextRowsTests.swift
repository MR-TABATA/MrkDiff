import XCTest
import MrDiffCore
@testable import MrkDiffApp

/// 「左右にどの行を並べるか」を縛る。diff の判定そのものは公開コアのテストが持つ。
final class TextRowsTests: XCTestCase {

    private func rows(_ a: String, _ b: String) -> TextRows {
        TextRows(diff: compareText(a, b))
    }

    func testEqualLinesSitSideBySide() {
        let r = rows("a\nb\n", "a\nb\n")
        XCTAssertEqual(r.rows, [TextRows.Row(kind: .equal, left: 0, right: 0),
                                TextRows.Row(kind: .equal, left: 1, right: 1)])
        XCTAssertTrue(r.hunks.isEmpty)
    }

    /// 1 行消して 2 行足した置き換え: 1 対 1 のぶんだけ「置き換え」、余りは行ごと。
    func testReplacePairsThenLeftovers() {
        let r = rows("one\ntwo\n", "one\nthree\nfour\n")
        XCTAssertEqual(r.rows.map(\.kind), [.equal, .changed, .added])
        XCTAssertEqual(r.rows[1], TextRows.Row(kind: .changed, left: 1, right: 1))
        XCTAssertEqual(r.rows[2], TextRows.Row(kind: .added, left: nil, right: 2))
        XCTAssertEqual(r.hunks, [TextRows.Hunk(row: 1, rows: 2, kind: .changed)])
        XCTAssertNil(r.leftText(r.rows[2]))
        XCTAssertEqual(r.rightText(r.rows[2]), "four")
    }

    func testDeleteAndInsertAreOwnHunks() {
        let r = rows("a\nb\nc\n", "a\nc\nd\n")
        XCTAssertEqual(r.rows.map(\.kind), [.equal, .removed, .equal, .added])
        XCTAssertEqual(r.hunks.map(\.kind), [.removed, .added])
        XCTAssertEqual(r.hunk(after: -1)?.row, 1)
        XCTAssertEqual(r.hunk(after: 1)?.row, 3)
        XCTAssertNil(r.hunk(after: 3))
        XCTAssertEqual(r.hunk(before: 3)?.row, 1)
        XCTAssertNil(r.hunk(before: 1))
    }

    /// 大容量のログ想定: ほとんど同じで、途中の数行だけ違う。畳まないと GUI 側だけ
    /// 全行ぶんの Row を組んで NSTableView に渡すことになる（roadmap の「大容量対応」。
    /// CLI は行を String にしないので同じ問題を持たない ── ここが GUI 固有の穴だった）。
    func testLargeEqualRunsCollapse() {
        let lines = 20_000
        let a = (0..<lines).map { "line \($0)" }
        var bLines = a
        bLines[10_000] = "changed"
        let r = rows(a.joined(separator: "\n") + "\n", bLines.joined(separator: "\n") + "\n")
        // 変更は 1 か所だけ。畳んでいれば「文脈 + 畳んだ 1 行」の桁に収まる
        // ── 畳んでいなければ 20,000 前後になっているはず。
        XCTAssertLessThan(r.rows.count, 20)
        XCTAssertEqual(r.rows.filter { $0.collapsedCount != nil }.count, 2)
        XCTAssertEqual(r.hunks.count, 1)
        // 畳んだ行の中身は聞かれても nil（表示する行が無い）。
        let collapsed = r.rows.first { $0.collapsedCount != nil }!
        XCTAssertNil(r.leftText(collapsed))
        XCTAssertNil(r.rightText(collapsed))
    }

    /// 完全に同じ内容の短いファイルは畳まない ── 畳んでも得が無い小ささでは、
    /// そのまま並べたほうが素直（testEqualLinesSitSideBySide と同じ確認を大きめの塊で）。
    func testShortIdenticalRunDoesNotCollapse() {
        let r = rows("a\nb\nc\n", "a\nb\nc\n")
        XCTAssertEqual(r.rows.count, 3)
        XCTAssertTrue(r.rows.allSatisfy { $0.collapsedCount == nil })
    }

    /// 行内差分は置き換えの行だけ。消えた行・足された行には無い。
    func testInlineRangesOnlyForChangedRows() {
        let r = rows("status=200 ok\nx\n", "status=500 ok\n")
        let changed = r.rows[0]
        XCTAssertEqual(changed.kind, .changed)
        let (l, rr) = r.inlineRanges(changed)
        XCTAssertFalse(l.isEmpty)
        XCTAssertFalse(rr.isEmpty)
        let removed = r.rows[1]
        XCTAssertEqual(removed.kind, .removed)
        XCTAssertEqual(r.inlineRanges(removed).left, [])
    }

    /// 統合表示: 置き換えは「左 → 右」の 2 行に開き、それ以外は 1 行のまま。
    func testUnifiedOpensChangedIntoTwoLines() {
        let r = rows("one\ntwo\n", "one\nthree\nfour\n")   // equal, changed, added
        let u = r.unified
        XCTAssertEqual(u.lines, [
            TextRows.UnifiedLine(row: 0, side: .both),
            TextRows.UnifiedLine(row: 1, side: .left),
            TextRows.UnifiedLine(row: 1, side: .right),
            TextRows.UnifiedLine(row: 2, side: .right),
        ])
        XCTAssertEqual(u.firstLine, [0, 1, 3])
    }

    func testUnifiedKeepsRemovedAndAddedAsSingleLines() {
        let r = rows("a\nb\nc\n", "a\nc\nd\n")   // equal, removed, equal, added
        XCTAssertEqual(r.unified.lines.map(\.side), [.both, .left, .both, .right])
        XCTAssertEqual(r.unified.firstLine, [0, 1, 2, 3])
    }

    /// マージで違いが無くなった画面が空に見えないよう、完全に同じなら（上限までは）全部並べる。
    func testIdenticalFileShowsAllLines() {
        let text = (0..<50).map { "line \($0)" }.joined(separator: "\n") + "\n"
        let r = rows(text, text)
        XCTAssertEqual(r.rowCount, 50)
        XCTAssertTrue(r.rows.allSatisfy { $0.collapsedCount == nil })
        XCTAssertTrue(r.hunks.isEmpty)
    }

    func testHugeIdenticalFileStillCollapses() {
        let text = (0..<(TextRows.showAllWhenIdentical + 1)).map { "l\($0)" }.joined(separator: "\n") + "\n"
        let r = rows(text, text)
        XCTAssertEqual(r.rows.map(\.collapsedCount), [TextRows.showAllWhenIdentical + 1])
    }

    private func numbered(_ changed: Set<Int> = []) -> String {
        (1...100).map { changed.contains($0) ? "line \($0) X" : "line \($0)" }.joined(separator: "\n") + "\n"
    }

    /// マージで持ってきた行は、もう同じ行になって畳まれやすい。目印があれば文脈つきで残す。
    func testMarkedLinesStayVisibleInsideEqualRun() {
        // 1 行目だけ違う（＝全体が同じではない）ので、残りは長い「同じ」の塊になる。
        let mark = TextRows.Mark(onLeft: false, lines: 49..<51)   // 右の 50・51 行目
        let r = TextRows(diff: compareText(numbered(), numbered([1])), marks: [mark])
        let shown = r.rows.compactMap(\.right)
        XCTAssertTrue(shown.contains(49) && shown.contains(50))
        XCTAssertTrue(r.rows.contains { $0.collapsedCount != nil })   // 他は畳んだまま
        XCTAssertLessThan(r.rowCount, 100)
    }

    func testWithoutMarkEqualRunStillCollapses() {
        let a = numbered(), b = numbered([1])
        let r = TextRows(diff: compareText(a, b))
        XCTAssertEqual(r.rows.filter { $0.collapsedCount != nil }.count, 1)
    }

    /// 適用の結果から、持ってきた行の範囲（書き換えたあとの行番号）が分かる。
    func testMergeResultReportsInsertedLines() throws {
        let r = TextRows(diff: compareText("a\nb\nc\n", "a\nX\nY\nc\n"))   // b → X,Y
        let right = try XCTUnwrap(r.mergeResult(hunk: 0, into: .right))
        XCTAssertEqual(right.mark, TextRows.Mark(onLeft: false, lines: 1..<2))       // 右へ b
        let left = try XCTUnwrap(r.mergeResult(hunk: 0, into: .left))
        XCTAssertEqual(left.mark, TextRows.Mark(onLeft: true, lines: 1..<3))         // 左へ X,Y
        let del = TextRows(diff: compareText("a\nb\n", "a\n"))
        XCTAssertNil(try XCTUnwrap(del.mergeResult(hunk: 0, into: .left)).mark)      // 左から b を消す ＝ 持ってきた行なし
        XCTAssertEqual(try XCTUnwrap(del.mergeResult(hunk: 0, into: .right)).mark,
                       TextRows.Mark(onLeft: false, lines: 1..<2))                    // 右へ b を足す
    }

    /// 同じファイルに続けて適用すると行が増減する。前の目印は、その後ろにあるものだけずらす。
    func testMarksShiftOnlyAfterTheEditOnTheSameSide() {
        let before = [TextRows.Mark(onLeft: false, lines: 2..<4),    // 右の 3・4 行目（編集より前）
                      TextRows.Mark(onLeft: false, lines: 10..<11),  // 右の 11 行目（編集より後ろ）
                      TextRows.Mark(onLeft: true, lines: 10..<11)]   // 左（別のファイル）
        // 右の 6〜7 行目（2 行）を 5 行に置き換えた → 後ろは +3
        let edit = TextRows.Edit(onLeft: false, replaced: 5..<7, newCount: 5)
        XCTAssertEqual(TextRows.shifting(before, by: edit), [
            TextRows.Mark(onLeft: false, lines: 2..<4),
            TextRows.Mark(onLeft: false, lines: 13..<14),
            TextRows.Mark(onLeft: true, lines: 10..<11),
        ])
        // 行を消しただけ（0 行に）なら後ろは詰まる。
        let del = TextRows.Edit(onLeft: false, replaced: 5..<7, newCount: 0)
        XCTAssertEqual(TextRows.shifting(before, by: del)[1], TextRows.Mark(onLeft: false, lines: 8..<9))
    }

    /// 目印が複数あっても、それぞれの周りが畳まれずに残る。
    func testSeveralMarksStayVisible() {
        let marks = [TextRows.Mark(onLeft: false, lines: 29..<30), TextRows.Mark(onLeft: false, lines: 69..<70)]
        let r = TextRows(diff: compareText(numbered(), numbered([1])), marks: marks)
        let shown = Set(r.rows.compactMap(\.right))
        XCTAssertTrue(shown.contains(29) && shown.contains(69))
        XCTAssertEqual(r.rows.filter { $0.collapsedCount != nil }.count, 3)   // 1 行目のあと・2 つの目印の間・末尾まで
    }

    /// collapseIdentical: false のときは一致行を畳まずにすべて展開する
    func testCollapseIdenticalFalseShowsAllRows() {
        let lines = 50
        let a = (0..<lines).map { "line \($0)" }
        var b = a
        b[25] = "changed line 25"
        let diff = compareText(a.joined(separator: "\n") + "\n", b.joined(separator: "\n") + "\n")

        // デフォルト (true): 畳まれる行が存在する
        let collapsed = TextRows(diff: diff, collapseIdentical: true)
        XCTAssertTrue(collapsed.rows.contains { $0.collapsedCount != nil })

        // false: 一切畳まれない（全50行がそのまま並ぶ）
        let expanded = TextRows(diff: diff, collapseIdentical: false)
        XCTAssertFalse(expanded.rows.contains { $0.collapsedCount != nil })
        XCTAssertEqual(expanded.rows.count, lines)
    }
}
