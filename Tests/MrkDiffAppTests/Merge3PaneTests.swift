import XCTest
import AppKit
@testable import MrkDiffApp

@MainActor
final class Merge3PaneTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        _ = NSApplication.shared
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-m3-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func pane(_ base: String, _ mine: String, _ theirs: String, output: URL? = nil, mineData: Data? = nil) throws -> Merge3Pane {
        let b = dir.appendingPathComponent("base.txt"), m = dir.appendingPathComponent("mine.txt"), t = dir.appendingPathComponent("theirs.txt")
        try Data(base.utf8).write(to: b); try (mineData ?? Data(mine.utf8)).write(to: m); try Data(theirs.utf8).write(to: t)
        return try Merge3Pane.load(mine: m, base: b, theirs: t, output: output).get()
    }

    private let base = "a\nb\nc\nd\ne\n"

    func test_自動マージの結果が出て_競合はマーカーで囲まれる() throws {
        let p = try pane(base, "a\nB\nc\nd\ne\n", "a\nb\nc\nD\nE\n")   // 離れた変更 → 競合なし（d,e は隣で、D と E は同じ側）
        XCTAssertEqual(p.merge.conflictCount, 0)
        XCTAssertEqual(p.resultString, "a\nB\nc\nD\nE\n")
        XCTAssertEqual(p.unresolvedCount, 0)

        let q = try pane(base, "a\nX\nc\nd\ne\n", "a\nY\nc\nd\ne\n")
        XCTAssertEqual(q.merge.conflictCount, 1)
        XCTAssertEqual(q.unresolvedCount, 1)
        XCTAssertEqual(q.resultString, "a\n<<<<<<< MINE #1\nX\n=======\nY\n>>>>>>> THEIRS #1\nc\nd\ne\n")
    }

    func test_競合を解決すると_結果が置き換わり_未解決が減り_取り消せる() throws {
        let p = try pane(base, "a\nX\nc\nd\ne\n", "a\nY\nc\nd\ne\n")
        let chunk = p.merge.conflictChunks[0]
        XCTAssertTrue(p.isUnresolved(chunk: chunk))
        XCTAssertTrue(p.resolve(chunk: chunk, as: .theirs))
        XCTAssertEqual(p.resultString, "a\nY\nc\nd\ne\n")
        XCTAssertEqual(p.unresolvedCount, 0)
        XCTAssertFalse(p.isUnresolved(chunk: chunk))
        p.undo()
        XCTAssertEqual(p.unresolvedCount, 1, "⌘Z で、競合に戻る")
        XCTAssertTrue(p.resolve(chunk: chunk, as: .both))
        XCTAssertEqual(p.resultString, "a\nX\nY\nc\nd\ne\n")
    }

    func test_解決の4通り() throws {
        for (r, expected) in [(Merge3.Resolution.mine, "a\nX\nc\n"), (.theirs, "a\nY\nc\n"), (.base, "a\nb\nc\n"), (.both, "a\nX\nY\nc\n")] {
            let p = try pane("a\nb\nc\n", "a\nX\nc\n", "a\nY\nc\n")
            XCTAssertTrue(p.resolve(chunk: p.merge.conflictChunks[0], as: r))
            XCTAssertEqual(p.resultString, expected)
        }
    }

    func test_手で書き換えられた競合は_解決ボタンで壊さない() throws {
        let p = try pane(base, "a\nX\nc\nd\ne\n", "a\nY\nc\nd\ne\n")
        let tv = p.resultViewForTesting
        // マーカーの中の行を書き換える
        let r = (tv.string as NSString).range(of: "X\n")
        tv.insertText("Z\n", replacementRange: r)
        XCTAssertFalse(p.resolve(chunk: p.merge.conflictChunks[0], as: .mine), "探せなければ何もしない")
        XCTAssertTrue(tv.string.contains("Z"))
    }

    func test_結果を手で直して_マーカーを消せば_未解決は0() throws {
        let p = try pane(base, "a\nX\nc\nd\ne\n", "a\nY\nc\nd\ne\n")
        p.resultViewForTesting.string = "a\nmanual\nc\nd\ne\n"
        XCTAssertEqual(p.unresolvedCount, 0)
    }

    func test_保存の中身と未保存の判定() throws {
        let out = dir.appendingPathComponent("out.txt")
        let p = try pane(base, "a\nB\nc\nd\ne\n", "a\nb\nc\nd\ne\n", output: out)
        XCTAssertTrue(p.isDirty, "まだ保存していない")
        XCTAssertEqual(p.dataToSave(), Data("a\nB\nc\nd\ne\n".utf8))
        try p.dataToSave().write(to: out)
        p.didSave()
        XCTAssertFalse(p.isDirty)
        p.undo()   // 取り消す操作が無くても落ちない
    }

    func test_改行は自分のファイルに合わせて書く() throws {
        let p = try pane("a\r\nb\r\n", "a\r\nB\r\n", "a\r\nb\r\n", mineData: Data("a\r\nB\r\n".utf8))
        XCTAssertEqual(p.lineEnding, "\r\n")
        XCTAssertEqual(p.dataToSave(), Data("a\r\nB\r\n".utf8))
    }

    func test_UTF8でないファイルは開かない() throws {
        let b = dir.appendingPathComponent("b"), m = dir.appendingPathComponent("m"), t = dir.appendingPathComponent("t")
        try Data("a\n".utf8).write(to: b); try Data("a\n".utf8).write(to: t); try Data([0xFF, 0xFE, 0x00, 0xD8]).write(to: m)
        guard case .failure(let e) = Merge3Pane.load(mine: m, base: b, theirs: t, output: nil) else { return XCTFail("開けてはいけない") }
        XCTAssertEqual(e, .notUTF8("m"))
        guard case .failure(let e2) = Merge3Pane.load(mine: dir.appendingPathComponent("none"), base: b, theirs: t, output: nil) else { return XCTFail("存在しないファイルは、読めないはず（成功してしまった）") }
        XCTAssertEqual(e2, .unreadable("none"))
    }

    func test_共通の元が無くても開ける_両方が足したとき() throws {
        let m = dir.appendingPathComponent("mine.txt"), t = dir.appendingPathComponent("theirs.txt")
        try Data("alpha\nshared\n".utf8).write(to: m); try Data("beta\nshared\n".utf8).write(to: t)
        let none = dir.appendingPathComponent("no-such-base.txt")     // git は、存在しないパスを渡す
        // 許すのは git mergetool（--wait）のときだけ。それ以外では、打ち間違いを、黙って「両方が足した」にしない。
        guard case .failure(let e) = Merge3Pane.load(mine: m, base: none, theirs: t, output: nil) else { return XCTFail("許してはいけない") }
        XCTAssertEqual(e, .unreadable("no-such-base.txt"))
        let p = try Merge3Pane.load(mine: m, base: none, theirs: t, output: nil, allowMissingBase: true).get()
        XCTAssertEqual(p.merge.base, [])
        XCTAssertEqual(p.merge.conflictCount, 1)
        XCTAssertTrue(p.resolve(chunk: p.merge.conflictChunks[0], as: .both))
        XCTAssertEqual(p.resultString, "alpha\nshared\nbeta\nshared\n")
        // 自分・相手が無いのは、読めない
        guard case .failure = Merge3Pane.load(mine: none, base: none, theirs: t, output: nil) else { return XCTFail("自分・相手が無いときは、読めないはず（成功してしまった）") }
    }

    func test_終了コード_競合を残さず保存できていれば0_そうでなければ1() throws {
        let out = dir.appendingPathComponent("out.txt")
        let p = try pane(base, "a\nX\nc\nd\ne\n", "a\nY\nc\nd\ne\n", output: out)
        func save() { try? p.dataToSave().write(to: out); p.didSave() }
        XCTAssertEqual(p.exitStatus, 1, "まだ保存していない")
        save()                                             // 競合を残したまま保存
        XCTAssertEqual(p.exitStatus, 1, "競合が残っている")
        XCTAssertTrue(p.resolve(chunk: p.merge.conflictChunks[0], as: .mine))
        XCTAssertEqual(p.exitStatus, 1, "解決したが、保存していない")
        save()
        XCTAssertEqual(p.exitStatus, 0)
        p.resultViewForTesting.insertText("z", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(p.exitStatus, 1, "保存したあとに、また変えた")
    }

    func test_保存しないと答えても_前に保存済みなら0のまま() throws {
        let out = dir.appendingPathComponent("o.txt")
        let p = try pane(base, "a\nB\nc\nd\ne\n", "a\nb\nc\nd\ne\n", output: out)
        try p.dataToSave().write(to: out)
        p.didSave()
        XCTAssertEqual(p.exitStatus, 0)
        p.resultViewForTesting.insertText("z", replacementRange: NSRange(location: 0, length: 0))
        p.discardChanges()      // 「保存しない」：ディスクには、前に保存した版が残っている
        XCTAssertEqual(p.exitStatus, 0)
    }

    // MARK: - レビューの指摘の回帰

    func test_同じ内容の競合が2つあっても_解決が入れ替わらない() throws {
        // 同じ行 "v" が 2 か所。どちらも 自分：X／相手：Y
        let p = try pane("v\nk1\nk2\nv\n", "X\nk1\nk2\nX\n", "Y\nk1\nk2\nY\n")
        let c = p.merge.conflictChunks
        XCTAssertEqual(c.count, 2)
        XCTAssertTrue(p.resolve(chunk: c[1], as: .theirs))      // 2 つ目 ＝ 相手
        XCTAssertTrue(p.isUnresolved(chunk: c[0]), "1 つ目は、まだ競合")
        XCTAssertFalse(p.isUnresolved(chunk: c[1]))
        XCTAssertTrue(p.resolve(chunk: c[0], as: .mine))        // 1 つ目 ＝ 自分
        XCTAssertEqual(p.resultString, "X\nk1\nk2\nY\n")
        XCTAssertEqual(p.unresolvedCount, 0)
    }

    func test_開きマーカーだけ消しても_未解決のまま_終了コードは1() throws {
        let p = try pane(base, "a\nX\nc\nd\ne\n", "a\nY\nc\nd\ne\n")
        p.resultViewForTesting.string = p.resultString.replacingOccurrences(of: "<<<<<<< MINE #1\n", with: "")
        XCTAssertEqual(p.unresolvedCount, 1, "閉じマーカーが残っている")
        p.didSave()
        XCTAssertEqual(p.exitStatus, 1, "競合マーカーが残ったまま、解消済み（0）にしない")
    }

    func test_ふつうの区切り線は_競合に数えない() throws {
        // マークダウンの見出しの下線 "=======" は、そのまま
        let p = try pane("Title\n=======\nbody\n", "Title\n=======\nbody2\n", "Title\n=======\nbody\n")
        XCTAssertEqual(p.unresolvedCount, 0)
        XCTAssertEqual(p.resultString, "Title\n=======\nbody2\n")
    }

    func test_末尾の改行の有無も_変更として扱う() throws {
        // 自分だけが、最後の改行を消した → 取り込まれる（以前は、黙って消えた）
        let p = try pane("a\nfoo\n", "a\nfoo", "a\nfoo\n")
        XCTAssertEqual(p.resultString, "a\nfoo")
        XCTAssertEqual(p.dataToSave(), Data("a\nfoo".utf8))
        // 3 つとも、末尾の改行が無い → そのまま（改行を勝手に足さない）
        let q = try pane("a\nfoo", "a\nFOO", "a\nfoo")
        XCTAssertEqual(q.resultString, "a\nFOO")
        // 両方が同じように消した
        let r = try pane("a\nfoo\n", "a\nfoo", "a\nfoo")
        XCTAssertEqual(r.resultString, "a\nfoo")
        XCTAssertEqual(r.merge.conflictCount, 0)
    }

    func test_末尾の改行が無い競合も_選んだ側のとおりに解決できる() throws {
        let p = try pane("a\nb", "a\nX", "a\nY")     // 3 つとも、最後に改行が無い
        XCTAssertEqual(p.merge.conflictCount, 1)
        XCTAssertTrue(p.resolve(chunk: p.merge.conflictChunks[0], as: .both))
        XCTAssertEqual(p.resultString, "a\nX\nY")
        let q = try pane("a\nb\n", "a\nX", "a\nY\n")  // 自分だけ、改行が無い
        XCTAssertTrue(q.resolve(chunk: q.merge.conflictChunks[0], as: .mine))
        XCTAssertEqual(q.resultString, "a\nX")
    }

    func test_CRLFのファイルを_末尾の改行なしと取り違えない() throws {
        let p = try pane("a\r\nb\r\n", "a\r\nB\r\n", "a\r\nb\r\n", mineData: Data("a\r\nB\r\n".utf8))
        XCTAssertEqual(p.dataToSave(), Data("a\r\nB\r\n".utf8))
    }

    func test_打鍵では全文の処理をしない_4万行でも軽い() throws {
        let n = 40_000
        let base = (0..<n).map { "line \($0) some filler text to make it longer" }
        var mine = base, theirs = base
        for k in 0..<100 { mine[k * 400 + 3] = "MINE \(k)"; theirs[k * 400 + 3] = "THEIRS \(k)" }
        func j(_ l: [String]) -> String { l.joined(separator: "\n") + "\n" }
        let p = try pane(j(base), j(mine), j(theirs))
        let tv = p.resultViewForTesting
        tv.insertText("w", replacementRange: NSRange(location: 0, length: 0))   // 最初の 1 回は、全文の初回レイアウトで重い（打鍵の処理ではない）
        var worst = 0.0
        for _ in 0..<5 {
            let t = Date()
            tv.insertText("z", replacementRange: NSRange(location: 0, length: 0))
            worst = max(worst, Date().timeIntervalSince(t))
        }
        XCTAssertLessThan(worst, 0.1, "打鍵ごとに全文を処理している（1 打鍵 \(worst) 秒）")
        p.refreshNow()
        XCTAssertEqual(p.unresolvedCount, 100)
    }

    func test_上の表は_塊ごとに行がそろう() throws {
        let p = try pane("a\nb\nc\n", "a\nb1\nb2\nc\n", "a\nb\nc\n")   // 自分だけが 1 行を 2 行にした
        // 行数 = 塊ごとの最大行数の合計（a / b→b1,b2 / c）
        XCTAssertEqual(p.rowCountForTesting, 4)
        XCTAssertEqual(p.spotChunksForTesting.count, 1)
        XCTAssertEqual(p.spotTitles.count, 1)
    }

    func test_次の違い_前の違い() throws {
        let p = try pane("1\n2\n3\n4\n5\n", "1\nA\n3\n4\n5\n", "1\n2\n3\nB\n5\n")
        XCTAssertEqual(p.revealNextSpot(), 0)
        XCTAssertEqual(p.revealNextSpot(), 1)
        XCTAssertNil(p.revealNextSpot())
        XCTAssertEqual(p.revealPreviousSpot(), 0)
        XCTAssertNil(p.revealPreviousSpot())
    }

    func test_次の未解決の競合へ() throws {
        let p = try pane("1\n2\n3\n4\n5\n6\n7\n", "1\nA\n3\n4\n5\nC\n7\n", "1\nB\n3\n4\n5\nD\n7\n")
        XCTAssertEqual(p.merge.conflictCount, 2)
        let first = p.merge.conflictChunks[0]
        XCTAssertTrue(p.resolve(chunk: first, as: .mine))
        let next = p.revealNextUnresolved()
        XCTAssertNotNil(next)
        XCTAssertEqual(p.spotChunksForTesting[next!], p.merge.conflictChunks[1])
        XCTAssertTrue(p.resolve(chunk: p.merge.conflictChunks[1], as: .mine))
        XCTAssertNil(p.revealNextUnresolved(), "未解決が無ければ nil")
    }

    func test_競合の無い3つなら_違いなし() throws {
        let p = try pane(base, base, base)
        XCTAssertTrue(p.spotTitles.isEmpty)
        XCTAssertNil(p.revealNextSpot())
        XCTAssertTrue(p.summary.contains("0") || !p.summary.isEmpty)
    }
}
