import XCTest
import MrDiffCore
@testable import MrkDiffApp

/// 「片方をもう片方へ適用する」merge が、実際のバイト列として正しいかを縛る。
/// 特に改行の有無（末尾・挿入点の前後）は目で見て気づきにくいので、ここで固定する。
final class MergeTests: XCTestCase {

    private func rows(_ a: String, _ b: String) -> TextRows {
        TextRows(diff: compareText(a, b))
    }
    private func text(_ data: Data?) -> String? {
        data.map { String(decoding: $0, as: UTF8.self) }
    }

    /// replace を左へ適用 ── 右の内容がそのまま左の末尾に来る。
    func testApplyReplaceToLeft() {
        let r = rows("one\ntwo\n", "one\nthree\nfour\n")
        XCTAssertEqual(text(r.merged(hunk: 0, into: .left)), "one\nthree\nfour\n")
    }

    /// 同じ違いを右へ適用 ── 左の内容で右が上書きされる。
    func testApplyReplaceToRight() {
        let r = rows("one\ntwo\n", "one\nthree\nfour\n")
        XCTAssertEqual(text(r.merged(hunk: 0, into: .right)), "one\ntwo\n")
    }

    /// delete を左へ適用 ── 右に無い行を左から消す。
    func testApplyDeleteToLeft() {
        let r = rows("a\nb\nc\n", "a\nc\nd\n")
        XCTAssertEqual(r.hunks.map(\.kind), [.removed, .added])
        XCTAssertEqual(text(r.merged(hunk: 0, into: .left)), "a\nc\n")
    }

    /// insert を左へ適用 ── 右にしか無い行を左へ足す（末尾への挿入）。
    func testApplyInsertToLeft() {
        let r = rows("a\nb\nc\n", "a\nc\nd\n")
        XCTAssertEqual(text(r.merged(hunk: 1, into: .left)), "a\nb\nc\nd\n")
    }

    /// insert を右へ適用（逆向き）── 左にしか無い行を右へ足す（真ん中への挿入）。
    func testApplyDeleteToRightInsertsInMiddle() {
        let r = rows("a\nb\nc\n", "a\nc\nd\n")
        // hunk 0 は「左だけの b」。右へ適用 ＝ 右にも b を足す。
        XCTAssertEqual(text(r.merged(hunk: 0, into: .right)), "a\nb\nc\nd\n")
    }

    /// 末尾に改行の無いファイル同士。置き換えても無いままにする。
    func testNoTrailingNewlinePreserved() {
        let r = rows("a\nb", "a\nc")
        XCTAssertEqual(text(r.merged(hunk: 0, into: .left)), "a\nc")
        XCTAssertEqual(text(r.merged(hunk: 0, into: .right)), "a\nb")
    }

    /// 改行の無い末尾へ、もう片方にしか無い行を足す ── 直前の行をまず閉じてから足す。
    func testInsertAtEndWithoutTrailingNewline() {
        let r = rows("a\nb", "a\nb\nc")
        XCTAssertEqual(r.hunks.map(\.kind), [.added])
        XCTAssertEqual(text(r.merged(hunk: 0, into: .left)), "a\nb\nc")
    }

    /// CRLF のファイルは、足す行も CRLF で挿す。
    func testCRLFDelimiterPreserved() {
        let r = rows("a\r\nb\r\n", "a\r\nc\r\n")
        XCTAssertEqual(text(r.merged(hunk: 0, into: .left)), "a\r\nc\r\n")
    }

    func testOutOfRangeHunkReturnsNil() {
        let r = rows("a\n", "a\n")
        XCTAssertNil(r.merged(hunk: 0, into: .left))
    }
}
