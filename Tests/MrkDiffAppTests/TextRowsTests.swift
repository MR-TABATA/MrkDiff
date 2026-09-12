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
}
