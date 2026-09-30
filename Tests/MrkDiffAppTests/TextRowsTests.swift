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
}
