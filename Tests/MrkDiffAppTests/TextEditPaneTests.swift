import XCTest
import AppKit
import MrDiffCore
@testable import MrkDiffApp

/// 試験用：左右の中身から、編集できる画面を作る（保存先は仮の URL。書き込みはしない）。
@MainActor
func makeEditPane(_ a: String, _ b: String) -> TextEditPane {
    _ = NSApplication.shared
    return makeEditPane(data: (Data(a.utf8), Data(b.utf8)))
}

@MainActor
func makeEditPane(data: (Data, Data), localA: Bool = true, localB: Bool = true) -> TextEditPane {
    _ = NSApplication.shared
    let l = TextSource(data: data.0), r = TextSource(data: data.1)
    let rows = TextRows(diff: compareText(l, r), collapseIdentical: false)
    let dir = FileManager.default.temporaryDirectory
    return TextEditPane(rows: rows,
                        left: EditSource.make(url: dir.appendingPathComponent("mrkdiff-a.txt"), source: l, isLocalFile: localA),
                        right: EditSource.make(url: dir.appendingPathComponent("mrkdiff-b.txt"), source: r, isLocalFile: localB))
}

/// 編集画面：左右の行数がそろい、片側にしか無い行の反対側はゴースト（空）になる。
@MainActor
final class TextEditPaneTests: XCTestCase {

    private func pane(_ a: String, _ b: String) -> TextEditPane { makeEditPane(a, b) }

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
        let p = pane("a\nb\nc\n", "a\nB\nc\n")
        XCTAssertEqual(p.spotTitles, TextTable.spotTitles(rows: p.rows, structuredLabels: nil))
    }
}

/// 打つ → 止まる → 比較がやり直される。
@MainActor
final class TextEditPaneTypingTests: XCTestCase {

    private func pane(_ a: String, _ b: String) -> TextEditPane { makeEditPane(a, b) }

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


/// 保存の門・改行の保持・未保存・取り消し。
@MainActor
final class TextEditSaveTests: XCTestCase {

    private func type(_ text: String, into tv: NSTextView, at location: Int) {
        tv.setSelectedRange(NSRange(location: location, length: 0))
        tv.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    }
    private func start(_ tv: NSTextView, _ i: Int) -> Int { TextEditPane.scan(tv.textStorage!).map(\.start)[i] }

    func testGateAllowsOnlyWhatRoundTrips() {
        func make(_ d: Data, local: Bool = true) -> EditSource {
            EditSource.make(url: URL(fileURLWithPath: "/x"), source: TextSource(data: d), isLocalFile: local)
        }
        XCTAssertTrue(make(Data("a\nb\n".utf8)).editable)
        XCTAssertTrue(make(Data("a\r\nb\r\n".utf8)).editable, "CRLF は元のまま戻せる")
        XCTAssertTrue(make(Data("a\nb".utf8)).editable, "末尾に改行が無いファイル")
        XCTAssertTrue(make(Data()).editable, "空のファイル")
        XCTAssertFalse(make(Data("a\r\nb\n".utf8)).editable, "改行が混在なら、戻せない")
        XCTAssertFalse(make(Data([0x61, 0xFF, 0xFE, 0x0A])).editable, "UTF-8 でない")
        XCTAssertFalse(make(Data("a\n".utf8), local: false).editable, "手元のファイルでない")
        XCTAssertNotNil(make(Data("a\r\nb\n".utf8)).note)
    }

    func testSavedBytesKeepCRLFAndMissingFinalNewline() throws {
        let p = makeEditPane(data: (Data("a\r\nb\r\nc".utf8), Data("a\r\nb\r\nc".utf8)))
        XCTAssertFalse(p.isDirty)
        let tv = p.leftTextView
        type("X", into: tv, at: start(tv, 1))                    // b → Xb
        p.settle()
        XCTAssertTrue(p.isDirty)
        let write = try XCTUnwrap(p.pendingWrites().first)
        XCTAssertEqual(String(decoding: write.data, as: UTF8.self), "a\r\nXb\r\nc", "CRLF のまま、末尾の改行なしのまま")
        XCTAssertTrue(write.left)
        XCTAssertEqual(p.pendingWrites().count, 1, "変えていない側は書かない")
    }

    func testTypingBackToTheOriginalIsNotDirty() {
        let p = makeEditPane("a\nb\n", "a\nb\n")
        let tv = p.leftTextView
        type("X", into: tv, at: start(tv, 1) + 1)
        p.settle()
        XCTAssertTrue(p.isDirty)
        tv.setSelectedRange(NSRange(location: start(tv, 1) + 1, length: 1))
        tv.insertText("", replacementRange: NSRange(location: NSNotFound, length: 0))
        p.settle()
        XCTAssertFalse(p.isDirty, "元に戻ったら、未保存ではない")
    }

    func testNotEditableSideCannotBeTypedInAndIsNotWritten() {
        let p = makeEditPane(data: (Data("a\n".utf8), Data("b\n".utf8)), localA: true, localB: false)
        XCTAssertTrue(p.leftTextView.isEditable)
        XCTAssertFalse(p.rightTextView.isEditable)
        XCTAssertNotNil(p.notEditableNote)
        XCTAssertTrue(p.pendingWrites().isEmpty)
    }

    func testUndoAndRedoRestoreTextAndDirtiness() {
        let p = makeEditPane("a\nb\nc\n", "a\nb\nc\n")
        let tv = p.leftTextView
        XCTAssertFalse(p.canUndo)
        type("X", into: tv, at: start(tv, 1))
        p.settle()
        XCTAssertTrue(p.canUndo)
        XCTAssertEqual(TextEditPane.realText(of: tv), "a\nXb\nc\n")
        p.undo()
        XCTAssertEqual(TextEditPane.realText(of: p.leftTextView), "a\nb\nc\n")
        XCTAssertFalse(p.isDirty)
        XCTAssertEqual(p.rows.hunks.count, 0, "取り消しで、差分も元に戻る")
        XCTAssertTrue(p.canRedo)
        p.redo()
        XCTAssertEqual(TextEditPane.realText(of: p.leftTextView), "a\nXb\nc\n")
        XCTAssertTrue(p.isDirty)
        XCTAssertFalse(p.canRedo)
    }

    func testNewEditAfterUndoDropsTheRedoBranch() {
        let p = makeEditPane("a\nb\n", "a\nb\n")
        type("1", into: p.leftTextView, at: start(p.leftTextView, 0)); p.settle()
        p.undo()
        type("2", into: p.leftTextView, at: start(p.leftTextView, 0)); p.settle()
        XCTAssertFalse(p.canRedo, "別の編集をしたら、やり直しの先は消える")
        XCTAssertEqual(TextEditPane.realText(of: p.leftTextView), "2a\nb\n")
    }

    func testUndoWhileTypingFlushesFirst() {
        // 入力が止まる前（反映待ち）に ⌘Z しても、直前の入力が取り消される。
        let p = makeEditPane("a\n", "a\n")
        type("X", into: p.leftTextView, at: start(p.leftTextView, 0))
        XCTAssertTrue(p.canUndo)
        p.undo()
        XCTAssertEqual(TextEditPane.realText(of: p.leftTextView), "a\n")
    }

    func testDidSaveClearsDirtyAndKeepsHistory() throws {
        let p = makeEditPane("a\n", "a\n")
        type("X", into: p.leftTextView, at: start(p.leftTextView, 0)); p.settle()
        let w = try XCTUnwrap(p.pendingWrites().first)
        p.didSave(left: w.left, data: w.data)
        XCTAssertFalse(p.isDirty)
        XCTAssertTrue(p.canUndo, "保存したあとも、取り消せる")
        p.undo()
        XCTAssertTrue(p.isDirty, "保存した内容より前に戻したら、未保存")
    }

    func testDiscardStopsFurtherPrompts() {
        let p = makeEditPane("a\n", "a\n")
        type("X", into: p.leftTextView, at: start(p.leftTextView, 0)); p.settle()
        XCTAssertTrue(p.isDirty)
        p.discardChanges()
        XCTAssertFalse(p.isDirty)
    }

    func testFirstDifferentLine() {
        XCTAssertEqual(TextEditPane.firstDifferentLine("a\nb\nc\n", "a\nX\nc\n"), 1)
        XCTAssertEqual(TextEditPane.firstDifferentLine("a\n", "a\nb\n"), 1)
    }

    func testReComparisonKeepsTheIgnoreWhitespaceSetting() {
        // 以前は、最初の打鍵・取り消し・適用のあと、設定が外れて、空白だけの違いが現れた。
        XCTAssertTrue(TextEditPane.compare("a b\n", "a  b\n", ignoreWhitespace: true).isIdentical)
        XCTAssertFalse(TextEditPane.compare("a b\n", "a  b\n", ignoreWhitespace: false).isIdentical)

        let key = "ignoreWhitespace"
        let old = UserDefaults.standard.object(forKey: key)
        defer { if let old { UserDefaults.standard.set(old, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) } }
        UserDefaults.standard.set(true, forKey: key)
        let l = TextSource(text: "a b\nx\n", ignoreWhitespace: true), r = TextSource(text: "a  b\nx\n", ignoreWhitespace: true)
        let dir = FileManager.default.temporaryDirectory
        let pane = TextEditPane(rows: TextRows(diff: compareText(l, r), collapseIdentical: false),
                                left: EditSource.make(url: dir.appendingPathComponent("mrkdiff-ws-a.txt"), source: l, isLocalFile: true),
                                right: EditSource.make(url: dir.appendingPathComponent("mrkdiff-ws-b.txt"), source: r, isLocalFile: true))
        XCTAssertEqual(pane.spotTitles.count, 0, "読み込んだときは、空白だけの違いは出ない")
        pane.settle()
        XCTAssertEqual(pane.spotTitles.count, 0, "比べ直したあとも、出ない")
    }

    // MARK: - レビューの指摘の回帰

    func testIsDirtyIsCurrentEvenBeforeTheIdleRecompare() {
        // 打ってすぐ（0.3 秒の反映待ちの間）でも、未保存と答える（⌘S・閉じる確認が、取りこぼさない）。
        let p = makeEditPane("a\nb\n", "a\nb\n")
        XCTAssertFalse(p.isDirty)
        p.leftTextView.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(p.isDirty, "反映待ちの間も、未保存")
        p.discardChanges()
        XCTAssertFalse(p.isDirty)
    }

    func testEveryInsertionPathNormalisesLineEndings() {
        // 「書式を合わせて貼り付け」・ドラッグ・サービスは、paste(_:) を通らず insertText に来る。
        for raw in ["x\r\ny", "x\ry", "x\u{2028}y", "x\u{2029}y"] {
            let p = makeEditPane("a\nb\n", "a\nb\n")
            let tv = p.leftTextView
            tv.insertText(raw, replacementRange: NSRange(location: 0, length: 0))
            let real = TextEditPane.realText(of: tv)
            XCTAssertFalse(real.utf8.contains(0x0D), "CR が残った: \(raw.debugDescription)")
            XCTAssertFalse(real.contains("\u{2028}") || real.contains("\u{2029}"))
            XCTAssertTrue(real.hasPrefix("x\ny"), "改行は LF 1 つ: \(real.debugDescription)")
        }
        XCTAssertEqual(TextEditPane.normalizeNewlines("a\r\nb\rc\u{2028}d"), "a\nb\nc\nd")
    }
}

/// 編集表示の、真ん中の矢印（▷ ◁）のチェックと、まとめて適用。
@MainActor
final class EditPaneCheckTests: XCTestCase {
    private static let filler = (1...12).map { "same \($0)" }.joined(separator: "\n")   // 違いが近いと 1 つにまとまるので、間を空ける
    private let left = "a\nb\n" + filler + "\ne\n" + filler + "\nz\n"
    private let right = "a\nB\n" + filler + "\nE\n" + filler + "\nz\nNEW\n"

    func testCheckingIsAToggleAndSwitchingDirectionReplacesIt() {
        let pane = makeEditPane(left, right)
        var counts: [Int] = []
        pane.onChecksChanged = { counts.append($0) }
        pane.toggleCheck(hunk: 0, target: .right)
        XCTAssertEqual(pane.checks, [0: .right])
        pane.toggleCheck(hunk: 0, target: .left)
        XCTAssertEqual(pane.checks, [0: .left], "別の向きを押すと替わる")
        pane.toggleCheck(hunk: 0, target: .left)
        XCTAssertTrue(pane.checks.isEmpty, "同じ向きでもう一度押すと外れる")
        XCTAssertEqual(counts, [1, 1, 0])
        pane.toggleCheck(hunk: 99, target: .right)
        XCTAssertTrue(pane.checks.isEmpty, "存在しない違いは無視")
    }

    func testApplyingAllCheckedHunksFromTheBackMakesBothSidesEqual() {
        let pane = makeEditPane(left, right)
        XCTAssertEqual(pane.rows.hunks.count, 3)
        pane.toggleCheck(hunk: 0, target: .right)   // b → B を、左の b へ戻す向き（左 → 右）
        pane.toggleCheck(hunk: 1, target: .left)    // 右の E を、左へ
        pane.toggleCheck(hunk: 2, target: .right)   // 左に無い NEW を、右から消す向き（左 → 右）
        pane.applyChecked()
        XCTAssertEqual(pane.rows.hunks.count, 0, "3 つとも適用して、違いが無くなる")
        let expected = "a\nb\n" + Self.filler + "\nE\n" + Self.filler + "\nz\n"
        XCTAssertEqual(pane.leftString, expected)
        XCTAssertEqual(pane.rightString, expected)
        XCTAssertTrue(pane.checks.isEmpty, "適用したら、チェックは空に戻る")
    }

    func testChecksAreDroppedWhenTheComparisonIsRebuilt() {
        let pane = makeEditPane(left, right)
        pane.toggleCheck(hunk: 1, target: .right)
        pane.settle()
        XCTAssertTrue(pane.checks.isEmpty, "比べ直すと違いの番号がずれるので、持ち越さない")
    }
}
