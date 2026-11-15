import XCTest
import MrDiffCore
@testable import MrkDiffApp

/// 編集モードの [→][←]：保存せず、画面の本文だけを書き換える。⌘Z で戻せる。
@MainActor
final class EditApplyTests: XCTestCase {
    private func real(_ p: TextEditPane) -> (String, String) {
        (TextEditPane.realText(of: p.leftTextView), TextEditPane.realText(of: p.rightTextView))
    }

    func test_左を右へ適用すると右の本文が変わり_未保存になる() {
        let p = makeEditPane("a\nb\nc\n", "a\nX\nc\n")
        XCTAssertFalse(p.isDirty)
        XCTAssertTrue(p.applyHunk(0, into: .right))
        XCTAssertEqual(real(p).1, "a\nb\nc\n")
        XCTAssertEqual(real(p).0, "a\nb\nc\n")
        XCTAssertTrue(p.isDirty)
    }

    func test_右を左へ適用すると左の本文が変わる() {
        let p = makeEditPane("a\nb\nc\n", "a\nX\nc\n")
        XCTAssertTrue(p.applyHunk(0, into: .left))
        XCTAssertEqual(real(p).0, "a\nX\nc\n")
    }

    func test_追加と削除の適用() {
        let p = makeEditPane("a\nc\n", "a\nb\nc\n")
        XCTAssertTrue(p.applyHunk(0, into: .right))   // 左に無い行 → 右から消える
        XCTAssertEqual(real(p).1, "a\nc\n")
        p.undo()
        XCTAssertEqual(real(p).1, "a\nb\nc\n")
        XCTAssertTrue(p.applyHunk(0, into: .left))    // 右の行を左へ足す
        XCTAssertEqual(real(p).0, "a\nb\nc\n")
    }

    func test_取り消しで元に戻り_やり直しで再び適用される() {
        let p = makeEditPane("a\nb\n", "a\nX\n")
        p.applyHunk(0, into: .right)
        p.undo()
        XCTAssertEqual(real(p).1, "a\nX\n")
        XCTAssertFalse(p.isDirty)
        p.redo()
        XCTAssertEqual(real(p).1, "a\nb\n")
    }

    func test_適用の後も左右の行数はそろう() {
        let p = makeEditPane("a\nb\nc\nd\n", "a\nX\nY\nd\n")
        p.applyHunk(0, into: .right)
        let l = p.leftString.components(separatedBy: "\n").count
        XCTAssertEqual(l, p.rightString.components(separatedBy: "\n").count)
    }

    func test_書き込めない側へは適用しない() {
        let p = makeEditPane(data: (Data("a\nb\n".utf8), Data("a\nX\n".utf8)), localA: true, localB: false)
        XCTAssertFalse(p.canApply(into: .right))
        XCTAssertFalse(p.applyHunk(0, into: .right))
        XCTAssertEqual(real(p).1, "a\nX\n")
        XCTAssertTrue(p.canApply(into: .left))
    }

    func test_範囲外の違いは何もしない() {
        let p = makeEditPane("a\n", "a\n")
        XCTAssertFalse(p.applyHunk(0, into: .right))
        XCTAssertFalse(p.isDirty)
    }

    func test_打った直後の反映待ちのときは適用せず_反映だけする() {
        let p = makeEditPane("a\nb\nc\n", "a\nX\nc\n")
        let tv = p.rightTextView
        tv.insertText("Z", replacementRange: NSRange(location: 0, length: 0))   // 反映待ちのまま
        XCTAssertFalse(p.applyHunk(0, into: .left), "番号がずれているので、別の違いに当てない")
        XCTAssertEqual(real(p).0, "a\nb\nc\n")
        XCTAssertEqual(real(p).1, "Za\nX\nc\n")
        XCTAssertTrue(p.applyHunk(0, into: .left))   // 反映後の番号で押し直す（隣り合う 2 行は 1 つの違い）
        XCTAssertEqual(real(p).0, "Za\nX\nc\n")
    }
}
