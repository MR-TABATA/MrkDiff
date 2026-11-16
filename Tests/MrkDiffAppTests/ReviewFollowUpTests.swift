import XCTest
import AppKit
import MrDiffCore
@testable import MrkDiffApp

/// MCR のレビュー（潜在バグ・例外処理・パフォーマンス・テストの抜け）への対応のテスト。
@MainActor
final class Merge3ReviewTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        _ = NSApplication.shared
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-mcr-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func w(_ name: String, _ s: String) throws -> URL {
        let u = dir.appendingPathComponent(name); try Data(s.utf8).write(to: u); return u
    }
    private func pane(_ base: String, _ mine: String, _ theirs: String, output: URL? = nil) throws -> Merge3Pane {
        try Merge3Pane.load(mine: try w("m", mine), base: try w("b", base), theirs: try w("t", theirs), output: output).get()
    }

    func test_開いた直後から_解決ボタンが押せる() throws {
        let p = try pane("a\nb\nc\n", "a\nX\nc\n", "a\nY\nc\n")
        XCTAssertTrue(p.resolveButtonsEnabledForTesting, "最初の競合が選ばれているのに、ボタンが無効だった")
        let none = try pane("a\n", "a\n", "a\n")
        XCTAssertFalse(none.resolveButtonsEnabledForTesting, "競合が無ければ、押せない")
    }

    func test_競合の塊で_markers_false_は_自分の側だけを返す() throws {
        let m = Merge3(base: ["a", "b", "c"], mine: ["a", "X", "c"], theirs: ["a", "Y", "c"])
        let i = m.conflictChunks[0]
        XCTAssertEqual(m.lines(ofChunk: i, resolution: nil, markers: false), ["X"])
        XCTAssertEqual(m.lines(ofChunk: i, resolution: nil, markers: true).first, "<<<<<<< MINE #1")
    }

    func test_4MBを超えるファイルは開かない() throws {
        let big = dir.appendingPathComponent("big")
        try Data(repeating: 0x61, count: Merge3Pane.byteLimit + 1).write(to: big)
        let ok = try w("ok", "a\n")
        guard case .failure(let e) = Merge3Pane.load(mine: big, base: ok, theirs: ok, output: nil) else { return XCTFail("大きすぎるファイルは、開けないはず（成功してしまった）") }
        XCTAssertEqual(e, .tooLarge("big"))
        // ちょうど上限は、開ける
        try Data(repeating: 0x61, count: Merge3Pane.byteLimit).write(to: big)
        if case .failure(let e2) = Merge3Pane.load(mine: big, base: ok, theirs: ok, output: nil) { XCTFail("上限ちょうどは開ける: \(e2)") }
    }

    func test_終了コードは_書き出し先の実際の中身も確かめる() throws {
        let out = dir.appendingPathComponent("out.txt")
        let p = try pane("a\nb\n", "a\nB\n", "a\nb\n", output: out)
        // 書き込みが失敗したのに、保存した扱いにしてしまった場合（ファイルが無い）
        p.didSave()
        XCTAssertEqual(p.exitStatus, 1, "ディスクに書けていないのに、0 を返さない")
        try p.dataToSave().write(to: out)
        XCTAssertEqual(p.exitStatus, 0)
        // 保存したあとに、別のプログラムが書き換えた
        try Data("tampered\n".utf8).write(to: out)
        XCTAssertEqual(p.exitStatus, 1, "ディスクの中身が、保存した内容と違う")
        // 書き出し先が無い（メニューから開いて、まだ保存先を決めていない）
        let q = try pane("a\n", "a\n", "a\n", output: nil)
        q.didSave()
        XCTAssertEqual(q.exitStatus, 1)
    }
}

final class MinimalDiffLimitTests: XCTestCase {
    private func hashes(_ prefix: String, _ n: Int) -> [LineHash] {
        // 2 つの列が、ひとつも重ならないように、接頭辞で値をずらす。
        let offset: UInt64 = prefix == "a" ? 0 : 1_000_000_007
        return (0..<n).map { LineHash(a: UInt64($0) &+ offset, b: UInt64($0) &* 31 &+ offset) }
    }

    func test_編集数は上限未満でも_経路の大きさが上限を超えたらnil() {
        // 1500 行ずつ、全部違う → 編集数 3000（上限 4000 未満）。経路は、約 450 万個で、4,000,000 を超える。
        XCTAssertNil(MinimalDiff.ops(hashes("a", 1500), hashes("b", 1500)), "上限を超えたら、従来の diff に戻す")
        // 小さい入力は、求まる
        XCTAssertNotNil(MinimalDiff.ops(hashes("a", 200), hashes("b", 200)))
    }

    func test_上限の値は_実際に届く() {
        // 編集数の上限まで使い切っても、経路は、上限（約 400 万個）で打ち切られる = 約 1,600 万個 × 8 バイトにならない
        let worstCells = (0...MinimalDiff.maxEdits).reduce(0) { $0 + 2 * $1 + 1 }
        XCTAssertGreaterThan(worstCells, MinimalDiff.maxTraceCells, "経路の上限が、編集数の上限より先に効く")
    }
}

final class CloseCoordinatorTests: XCTestCase {
    private final class Doc { var discarded = false; let answer: Answer; init(_ a: Answer) { answer = a }
        enum Answer { case discard, save, cancel } }

    private func confirm(_ d: Doc, _ discards: inout [() -> Void]) -> Bool {
        switch d.answer {
        case .save: return true
        case .discard: discards.append { d.discarded = true }; return true
        case .cancel: return false
        }
    }

    func test_途中で_やめる_なら_先に_保存しない_と答えた分も捨てない() {
        let first = Doc(.discard), second = Doc(.cancel)
        XCTAssertFalse(CloseCoordinator.run([first, second], confirm: confirm))
        XCTAssertFalse(first.discarded, "1 つ目の編集を、先に捨てない（以前は、捨てた扱いのまま残った）")
    }

    func test_全部が進んでよければ_保存しない_の後始末を実行する() {
        let a = Doc(.discard), b = Doc(.save), c = Doc(.discard)
        XCTAssertTrue(CloseCoordinator.run([a, b, c], confirm: confirm))
        XCTAssertTrue(a.discarded)
        XCTAssertFalse(b.discarded, "保存した分は、捨てる後始末に入らない")
        XCTAssertTrue(c.discarded)
    }

    func test_窓をまたいでも_やめる_なら何も捨てない() {
        // アプリの終了：窓 1 は「保存しない」、窓 2 は「やめる」
        let w1 = [Doc(.discard)], w2 = [Doc(.cancel)]
        var all: [() -> Void] = []
        let ok = [w1, w2].allSatisfy { CloseCoordinator.collect($0, into: &all, confirm: confirm) }
        XCTAssertFalse(ok)
        XCTAssertEqual(all.count, 1, "窓 1 の後始末は溜まっているが、実行されない")
        XCTAssertFalse(w1[0].discarded)
    }

    func test_確認が1つも要らなければ_そのまま進む() {
        XCTAssertTrue(CloseCoordinator.run([Doc](), confirm: confirm))
    }
}

final class GitConfigRollbackTests: XCTestCase {
    func test_登録の途中で失敗したら_書いた設定を戻す_元のツールも戻す() {
        var calls: [[String]] = []
        // 3 つ目（trustExitCode）だけが失敗する
        let ok = GitConfigTool.registerMerge(executablePath: "/x/MrkDiff", current: { "kdiff3" }, check: { args in
            calls.append(args)
            return !args.contains("mergetool.mrkdiff.trustExitCode")
        })
        XCTAssertFalse(ok)
        XCTAssertTrue(calls.contains(["config", "--global", "--remove-section", "mergetool.mrkdiff"]), "書いた cmd を消す")
        XCTAssertEqual(calls.last, ["config", "--global", "merge.tool", "kdiff3"], "上書きしかけた、元の merge.tool を戻す")
    }

    func test_元のツールが無ければ_merge_toolを消す() {
        var calls: [[String]] = []
        _ = GitConfigTool.registerMerge(executablePath: "/x/MrkDiff", current: { nil }, check: { args in
            calls.append(args)
            return !args.contains("mergetool.mrkdiff.cmd")      // 2 つ目（cmd）で失敗する
        })
        XCTAssertEqual(calls.last, ["config", "--global", "--unset", "merge.tool"])
    }

    func test_全部成功なら_巻き戻さない() {
        var calls: [[String]] = []
        XCTAssertTrue(GitConfigTool.registerMerge(executablePath: "/x/MrkDiff", current: { nil }, check: { calls.append($0); return true }))
        XCTAssertEqual(calls.count, 3)
        XCTAssertFalse(calls.contains { $0.contains("--unset") || $0.contains("--remove-section") })
    }

    func test_他のツールが登録済みなら_登録で置き換わり_解除で消える() throws {
        guard GitClientDetector.gitCandidatePaths.contains(where: { FileManager.default.fileExists(atPath: $0) }) else { throw XCTSkip("git が無い") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-gitcfg2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cfg = dir.appendingPathComponent("gitconfig")
        defer { unsetenv("GIT_CONFIG_GLOBAL"); try? FileManager.default.removeItem(at: dir) }
        setenv("GIT_CONFIG_GLOBAL", cfg.path, 1)
        try "[merge]\n\ttool = kdiff3\n".write(to: cfg, atomically: true, encoding: .utf8)
        XCTAssertTrue(GitConfigTool.registerMerge(executablePath: "/x/MrkDiff"))
        XCTAssertEqual(GitConfigTool.currentMergeTool(), "mrkdiff", "確認ダイアログは、設定画面の側（ここは、置き換える動作そのもの）")
        GitConfigTool.unregisterMerge()
        XCTAssertNil(GitConfigTool.currentMergeTool())
    }
}

final class GitFailureTests: XCTestCase {
    private func fakeGit(_ body: String) throws -> (url: URL, cleanup: () -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-fakegit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("git")
        try "#!/bin/sh\n\(body)\n".write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return (url, { try? FileManager.default.removeItem(at: dir) })
    }

    func test_時間切れは_nilと理由を返し_gitを残さない() throws {
        let (git, cleanup) = try fakeGit("echo \"$$\" > \"$(dirname \"$0\")/pid\"; exec sleep 30")
        defer { cleanup() }
        let t = Date()
        let r = GitHistory.runDetailed(["log"], in: FileManager.default.temporaryDirectory, git: git, timeout: 0.3)
        XCTAssertNil(r.data)
        XCTAssertTrue(r.failure?.contains("時間切れ") == true, r.failure ?? "nil")
        XCTAssertLessThan(Date().timeIntervalSince(t), 5, "待ち続けない")
        if let pidText = try? String(contentsOf: git.deletingLastPathComponent().appendingPathComponent("pid"), encoding: .utf8),
           let pid = Int32(pidText.trimmingCharacters(in: .whitespacesAndNewlines)) {
            Thread.sleep(forTimeInterval: 0.3)
            XCTAssertNotEqual(kill(pid, 0), 0, "時間切れのあと、git が残っていない")
        }
    }

    func test_失敗の理由は_標準エラーの先頭を返す() throws {
        let (git, cleanup) = try fakeGit("echo 'fatal: detected dubious ownership in repository' >&2; echo second >&2; exit 128")
        defer { cleanup() }
        let r = GitHistory.runDetailed(["log"], in: FileManager.default.temporaryDirectory, git: git)
        XCTAssertNil(r.data)
        XCTAssertEqual(r.failure, "fatal: detected dubious ownership in repository")
    }

    func test_履歴の読み込みが失敗したら_理由つきで返す() throws {
        let (git, cleanup) = try fakeGit("echo 'fatal: not good' >&2; exit 1")
        defer { cleanup() }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("whatever.txt")
        guard case .failure(let f) = GitHistory.entriesResult(for: file, git: git) else { return XCTFail("失敗のはず") }
        XCTAssertEqual(f.reason, "fatal: not good")
        XCTAssertNil(GitHistory.entriesChecked(for: file, git: git))
        XCTAssertEqual(GitHistory.entries(for: file, git: git).count, 0)
    }
}

final class FolderSyncFailureTests: XCTestCase {
    private var tmp: URL!
    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-syncfail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent("a"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: tmp.appendingPathComponent("b"), withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        // 権限を戻してから消す
        for sub in ["a", "b"] { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmp.appendingPathComponent(sub).path) }
        try? FileManager.default.removeItem(at: tmp)
    }
    private func leftovers(_ dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasPrefix(".mrkdiff-") }
    }

    func testFailedOverwriteKeepsTheOriginalAndLeavesNoTempFile() throws {
        let a = tmp.appendingPathComponent("a"), b = tmp.appendingPathComponent("b")
        try Data("NEW".utf8).write(to: a.appendingPathComponent("f.txt"))
        try Data("ORIGINAL".utf8).write(to: b.appendingPathComponent("f.txt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: b.path)   // 書き込み先を、書けなくする
        XCTAssertThrowsError(try FolderSync.copy(relative: "f.txt", from: a, to: b))
        XCTAssertEqual(try String(contentsOf: b.appendingPathComponent("f.txt"), encoding: .utf8), "ORIGINAL", "元のファイルが残る")
        XCTAssertEqual(leftovers(b), [], "一時ファイルが残らない")
    }

    func testFailureWhileCopyingTheSourceLeavesNoTempFile() throws {
        let a = tmp.appendingPathComponent("a"), b = tmp.appendingPathComponent("b")
        try Data("NEW".utf8).write(to: a.appendingPathComponent("f.txt"))
        try Data("ORIGINAL".utf8).write(to: b.appendingPathComponent("f.txt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: a.appendingPathComponent("f.txt").path)   // 読めない
        XCTAssertThrowsError(try FolderSync.copy(relative: "f.txt", from: a, to: b))
        XCTAssertEqual(try String(contentsOf: b.appendingPathComponent("f.txt"), encoding: .utf8), "ORIGINAL")
        XCTAssertEqual(leftovers(b), [], "複製の途中で失敗しても、一時ファイルが残らない")
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: a.appendingPathComponent("f.txt").path)
    }
}

@MainActor
final class ListPaneReviewTests: XCTestCase {
    func testOverwriteConfirmationDependsOnTheDestinationAtWriteTime() {
        XCTAssertTrue(ListPane.needsOverwriteConfirmation(status: .changed, destinationExists: true))
        XCTAssertTrue(ListPane.needsOverwriteConfirmation(status: .changed, destinationExists: false))
        XCTAssertTrue(ListPane.needsOverwriteConfirmation(status: .onlyLeft, destinationExists: true), "一覧のあとに現れたファイルを、黙って上書きしない")
        XCTAssertFalse(ListPane.needsOverwriteConfirmation(status: .onlyLeft, destinationExists: false), "新しく作るだけなら、確認は要らない")
        XCTAssertTrue(ListPane.trashesLeft(status: .onlyLeft))
        XCTAssertFalse(ListPane.trashesLeft(status: .onlyRight))
    }

    func testRevealingAHiddenDifferenceClearsTheFilterAndOpensTheParents() {
        _ = NSApplication.shared
        let l = ["a/b/diff.txt": "1", "a/b/same.txt": "s", "z.txt": "s"]
        let r = ["a/b/diff.txt": "2", "a/b/same.txt": "s", "z.txt": "s"]
        let diff = TreeDiff.compare(leftPaths: l.keys.sorted(), rightPaths: r.keys.sorted(), leftHash: { l[$0] }, rightHash: { r[$0] })
        // 「同じ」だけに絞り込み・親は畳まれた状態（違うファイルは、隠れている）
        let pane = ListPane(diff: diff, roots: nil, kind: .folder, restoring: ListPane.State(filter: .same, query: "", expanded: []))
        pane.reveal(spot: 0)
        XCTAssertEqual(pane.currentState.filter, .all, "絞り込みが解ける")
        XCTAssertTrue(pane.currentState.expanded.contains("a"))
        XCTAssertTrue(pane.currentState.expanded.contains("a/b"), "畳まれた親が開く")
    }
}

final class CSVTableDecisionTests: XCTestCase {
    func testShiftJISCSVFallsBackToTheTextComparison() {
        let sjis = Data([0x82, 0xA0, 0x2C, 0x31, 0x0A])    // 「あ,1」（Shift_JIS）
        XCTAssertNil(CSV.tableDelimiter(extA: "csv", extB: "csv", dataA: sjis, dataB: Data("a,1\n".utf8), byteLimit: 8_000_000),
                     "UTF-8 でなければ表にしない（違う文字が U+FFFD に化けて、違いが隠れる）")
        XCTAssertEqual(CSV.tableDelimiter(extA: "csv", extB: "CSV", dataA: Data("あ,1\n".utf8), dataB: Data("い,1\n".utf8), byteLimit: 8_000_000), UInt8(ascii: ","))
        XCTAssertEqual(CSV.tableDelimiter(extA: "tsv", extB: "tsv", dataA: Data("a\tb\n".utf8), dataB: Data("a\tc\n".utf8), byteLimit: 8_000_000), UInt8(ascii: "\t"))
    }

    func testMismatchedExtensionsAndTheSizeLimit() {
        let d = Data("a,1\n".utf8)
        XCTAssertNil(CSV.tableDelimiter(extA: "csv", extB: "tsv", dataA: d, dataB: d, byteLimit: 8_000_000), "区切りが違う")
        XCTAssertNil(CSV.tableDelimiter(extA: "csv", extB: "txt", dataA: d, dataB: d, byteLimit: 8_000_000))
        XCTAssertNil(CSV.tableDelimiter(extA: "csv", extB: "csv", dataA: d, dataB: d, byteLimit: 7), "上限を超える")
    }
}

final class FolderTreeSpeedTests: XCTestCase {
    func testFilteringByNameIsFastOnAFiftyThousandFileTree() {
        var paths: [String] = []
        for a in 0..<10 { for b in 0..<10 { for c in 0..<10 { for d in 0..<50 { paths.append("dir\(a)/sub\(b)/part\(c)/group/file\(d)-item.txt") } } } }
        let l = Dictionary(uniqueKeysWithValues: paths.map { ($0, "h") })
        let diff = TreeDiff.compare(leftPaths: l.keys.sorted(), rightPaths: l.keys.sorted(), leftHash: { l[$0] }, rightHash: { l[$0] })
        let tree = FolderTree(rows: diff.rows)
        _ = tree.visibleRows(expanded: [], filter: .all, query: "f")       // 1 文字目（正規化を覚える）
        let t = Date()
        let rows = tree.visibleRows(expanded: [], filter: .all, query: "file42")
        let elapsed = Date().timeIntervalSince(t)
        XCTAssertEqual(rows.filter { !$0.isDirectory }.count, 1000, "file42 を含む 1,000 ファイル")
        XCTAssertLessThan(elapsed, 0.1, "2 文字目以降の絞り込みが \(elapsed) 秒（以前は 1 回 0.3〜0.5 秒）")
    }

    func testFilteringKeepsTheSameResultsAsBefore() {
        let l = ["a/x.txt": "1", "a/b/y.txt": "1", "c/z.txt": "1"]
        let r = ["a/x.txt": "2", "a/b/y.txt": "1", "c/z.txt": "1"]
        let tree = FolderTree(rows: TreeDiff.compare(leftPaths: l.keys.sorted(), rightPaths: r.keys.sorted(), leftHash: { l[$0] }, rightHash: { r[$0] }).rows)
        XCTAssertEqual(tree.visibleRows(expanded: [], filter: .all, query: "y.txt").map(\.path), ["a", "a/b", "a/b/y.txt"])
        XCTAssertEqual(tree.visibleRows(expanded: [], filter: .different, query: "").map(\.path), ["a", "a/x.txt"])
        XCTAssertEqual(tree.visibleRows(expanded: [], filter: .all, query: "nomatch").map(\.path), [])
        // 大文字小文字・濁点を無視する（従来と同じ）
        XCTAssertEqual(tree.visibleRows(expanded: [], filter: .all, query: "Y.TXT").map(\.path), ["a", "a/b", "a/b/y.txt"])
    }
}

/// `git mergetool` から呼ばれたときの終了コードを、**実際のアプリを起動して**確かめる。
/// （`exit()` を呼ぶ経路・`MergeToolRun` へ登録される経路は、同じプロセスの中では確かめられない。）
/// 自動操作（`MRKDIFF_MERGE3_AUTO`）は DEBUG ビルドだけにある。
final class MergeToolExitCodeTests: XCTestCase {
    private var dir: URL!

    private var appBinary: URL? {
        let candidate = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("MrkDiff")
        return FileManager.default.isExecutableFile(atPath: candidate.path) ? candidate : nil
    }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-exit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func file(_ name: String, _ text: String) throws -> URL {
        let u = dir.appendingPathComponent(name); try Data(text.utf8).write(to: u); return u
    }

    /// アプリを起動して、終了コードと標準エラーを返す。時間切れなら nil。
    private func run(_ args: [String], auto: String? = "abort") throws -> (code: Int32, stderr: String)? {
        guard let binary = appBinary else { throw XCTSkip("アプリの実行ファイルが見つからない") }
        let p = Process()
        p.executableURL = binary
        p.arguments = ["--capture"] + args
        var env = ProcessInfo.processInfo.environment
        env["MRKDIFF_KEYCHAIN_SERVICE"] = "com.aaedit.MrkDiff.license.dev"
        if let auto { env["MRKDIFF_MERGE3_AUTO"] = auto } else { env.removeValue(forKey: "MRKDIFF_MERGE3_AUTO") }
        p.environment = env
        let err = Pipe()
        p.standardError = err
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        let deadline = Date().addingTimeInterval(40)
        while p.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if p.isRunning { p.terminate(); return nil }
        return (p.terminationStatus, String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
    }

    func test_開けなければ_終了コード1() throws {
        let missing = dir.appendingPathComponent("nope").path
        let r = try XCTUnwrap(try run(["--merge3", "--wait", missing, missing, missing]), "時間切れ")
        XCTAssertEqual(r.code, 1, "競合マーカー入りのファイルを、解消済みにしない")
        XCTAssertTrue(r.stderr.contains("MrkDiff:"), r.stderr)
    }

    func test_引数が足りなければ_終了コード1で_理由を出す() throws {
        let a = try file("a", "x\n")
        let r = try XCTUnwrap(try run(["--merge3", "--wait", a.path, a.path]), "時間切れ")
        XCTAssertEqual(r.code, 1)
        XCTAssertTrue(r.stderr.contains("--merge3"), "黙って終わらない: \(r.stderr)")
    }

    func test_UTF8でないファイルは_終了コード1() throws {
        let m = dir.appendingPathComponent("sjis"); try Data([0x82, 0xA0, 0x0A]).write(to: m)
        let ok = try file("ok", "x\n")
        let r = try XCTUnwrap(try run(["--merge3", "--wait", m.path, ok.path, ok.path, ok.path]), "時間切れ")
        XCTAssertEqual(r.code, 1)
    }

    func test_解消して保存できれば0_何もしなければ1() throws {
        let base = try file("base", "a\nb\nc\n"), mine = try file("mine", "a\nX\nc\n"), theirs = try file("theirs", "a\nY\nc\n")
        let merged = try file("merged", "<<<<<<< HEAD\nconflict markers from git\n>>>>>>> feature\n")
        let before = try Data(contentsOf: merged)

        let aborted = try XCTUnwrap(try run(["--merge3", "--wait", mine.path, base.path, theirs.path, merged.path], auto: "abort"), "時間切れ")
        XCTAssertEqual(aborted.code, 1, "保存せずに閉じたら、解消していない")
        XCTAssertEqual(try Data(contentsOf: merged), before, "書き出し先は、そのまま")

        let resolved = try XCTUnwrap(try run(["--merge3", "--wait", mine.path, base.path, theirs.path, merged.path], auto: "theirs"), "時間切れ")
        XCTAssertEqual(resolved.code, 0, "競合を解いて保存したら 0。stderr: \(resolved.stderr)")
        XCTAssertEqual(try String(contentsOf: merged, encoding: .utf8), "a\nY\nc\n")
    }

    func test_両方が足したとき_共通の元が無くても_解消できる() throws {
        let mine = try file("mine", "alpha\nshared\n"), theirs = try file("theirs", "beta\nshared\n")
        let merged = try file("merged", "markers\n")
        let missingBase = dir.appendingPathComponent("no-base").path        // git は、存在しないパスを渡す
        let r = try XCTUnwrap(try run(["--merge3", "--wait", mine.path, missingBase, theirs.path, merged.path], auto: "both"), "時間切れ")
        XCTAssertEqual(r.code, 0, r.stderr)
        XCTAssertEqual(try String(contentsOf: merged, encoding: .utf8), "alpha\nshared\nbeta\nshared\n")
    }
}

// MARK: - フォルダ比較の、左右に分けた表

final class FolderFactsTests: XCTestCase {
    private func facts(_ size: Int64?, _ secondsAgo: TimeInterval?) -> FileFacts {
        FileFacts(size: size, date: secondsAgo.map { Date(timeIntervalSince1970: 1_000_000 - $0) })
    }

    func testTheNewerDateIsEmphasisedOnItsSide() {
        let older = facts(10, 100), newer = facts(10, 10)
        XCTAssertEqual(FolderFacts.emphasis(left: newer, right: older).newerDate, .left)
        XCTAssertEqual(FolderFacts.emphasis(left: older, right: newer).newerDate, .right)
    }

    func testDatesWithinTheFilesystemGranularityAreTheSame() {
        XCTAssertNil(FolderFacts.emphasis(left: facts(1, 5), right: facts(1, 5.5)).newerDate)
        XCTAssertNil(FolderFacts.emphasis(left: facts(1, 5), right: facts(1, 5)).newerDate)
    }

    func testSizesDifferOnlyWhenBothExistAndDiffer() {
        XCTAssertTrue(FolderFacts.emphasis(left: facts(15, 1), right: facts(22, 1)).sizeDiffers)
        XCTAssertFalse(FolderFacts.emphasis(left: facts(15, 1), right: facts(15, 9)).sizeDiffers)
        XCTAssertFalse(FolderFacts.emphasis(left: facts(15, 1), right: nil).sizeDiffers, "片側にしか無いなら、比べない")
        XCTAssertFalse(FolderFacts.emphasis(left: nil, right: nil).sizeDiffers)
        XCTAssertNil(FolderFacts.emphasis(left: facts(nil, nil), right: facts(1, 1)).newerDate)
    }

    func testSizeTextKeepsSmallSizesAsBytesAndUsesUnitsAbove() {
        XCTAssertTrue(FolderFacts.sizeText(0).hasPrefix("0 "))
        XCTAssertTrue(FolderFacts.sizeText(370).hasPrefix("370 "))
        XCTAssertTrue(FolderFacts.sizeText(999).hasPrefix("999 "))
        XCTAssertTrue(FolderFacts.sizeText(78_000).contains("78"))
        XCTAssertTrue(FolderFacts.sizeText(78_000).uppercased().contains("KB"))
        XCTAssertTrue(FolderFacts.sizeText(5_000_000).uppercased().contains("MB"))
    }

    func testLoadReadsTheSizeAndModificationDateOfAFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-facts-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(repeating: 0x61, count: 1234).write(to: url)
        let f = try XCTUnwrap(FolderFacts.load(url))
        XCTAssertEqual(f.size, 1234)
        XCTAssertLessThan(abs(f.date?.timeIntervalSinceNow ?? 999), 60)
        XCTAssertNil(FolderFacts.load(url.appendingPathExtension("missing")))
    }
}

@MainActor
final class FolderTreePresenceTests: XCTestCase {
    private func rows(_ left: [String: String], _ right: [String: String]) -> [FolderTree.Row] {
        let diff = TreeDiff.compare(leftPaths: left.keys.sorted(), rightPaths: right.keys.sorted(), leftHash: { left[$0] }, rightHash: { right[$0] })
        return FolderTree(rows: diff.rows).visibleRows(expanded: ["a", "b", "mix"], filter: .all, query: "")
    }

    func testAFileOnOneSideLeavesTheOtherSideEmpty() {
        let r = rows(["a/x.txt": "1"], ["b/y.txt": "1"])
        let x = r.first { $0.path == "a/x.txt" }!, y = r.first { $0.path == "b/y.txt" }!
        XCTAssertTrue(x.hasLeft); XCTAssertFalse(x.hasRight)
        XCTAssertFalse(y.hasLeft); XCTAssertTrue(y.hasRight)
    }

    func testADirectoryExistsOnASideIfAnyOfItsContentsDoes() {
        let r = rows(["a/x.txt": "1", "mix/p.txt": "1"], ["b/y.txt": "1", "mix/q.txt": "1"])
        let a = r.first { $0.path == "a" }!, b = r.first { $0.path == "b" }!, mix = r.first { $0.path == "mix" }!
        XCTAssertTrue(a.hasLeft); XCTAssertFalse(a.hasRight, "左にだけある中身のディレクトリは、右では空欄")
        XCTAssertFalse(b.hasLeft); XCTAssertTrue(b.hasRight)
        XCTAssertTrue(mix.hasLeft && mix.hasRight, "両側に中身があれば、両側にある")
    }

    func testRowsTintByStatusAndLeaveTheMissingSideGrey() {
        let r = rows(["a/x.txt": "1", "mix/same.txt": "s", "mix/diff.txt": "1"], ["b/y.txt": "1", "mix/same.txt": "s", "mix/diff.txt": "2"])
        func tints(_ path: String) -> (left: NSColor?, right: NSColor?) { ListPane.tints(for: r.first { $0.path == path }!) }
        let onlyLeft = tints("a/x.txt")
        XCTAssertEqual(onlyLeft.left, ListPane.Tint.removed)
        XCTAssertEqual(onlyLeft.right, ListPane.Tint.ghost, "右は、灰色の空欄")
        let onlyRight = tints("b/y.txt")
        XCTAssertEqual(onlyRight.right, ListPane.Tint.added)
        XCTAssertNotNil(onlyRight.left)
        let changed = tints("mix/diff.txt")
        XCTAssertNil(changed.left, "「違う」行は、色を付けない（縞のまま。違いは、青い文字で示す）")
        XCTAssertNil(changed.right)
        let same = tints("mix/same.txt")
        XCTAssertNil(same.left); XCTAssertNil(same.right)
        let dir = tints("mix")
        XCTAssertNil(dir.left); XCTAssertNil(dir.right, "両側にあるディレクトリは、塗らない")
        let onlyLeftDir = tints("a")
        XCTAssertNil(onlyLeftDir.left); XCTAssertNotNil(onlyLeftDir.right, "片側だけのディレクトリは、反対側が空欄")
    }
}

// MARK: - フォルダ比較：チェックして、まとめて適用

final class FolderPlanTests: XCTestCase {
    private func facts(_ secondsAgo: TimeInterval?) -> FileFacts {
        FileFacts(size: 1, date: secondsAgo.map { Date(timeIntervalSince1970: 1_000_000 - $0) })
    }

    func testDirectionFollowsTheStatus() {
        XCTAssertEqual(FolderPlan.direction(status: .onlyLeft, left: nil, right: nil), .leftToRight)
        XCTAssertEqual(FolderPlan.direction(status: .onlyRight, left: nil, right: nil), .rightToLeft)
        XCTAssertNil(FolderPlan.direction(status: .identical, left: facts(1), right: facts(1)))
    }

    func testAChangedFileIsCopiedFromTheNewerToTheOlder() {
        XCTAssertEqual(FolderPlan.direction(status: .changed, left: facts(10), right: facts(100)), .leftToRight, "左が新しい")
        XCTAssertEqual(FolderPlan.direction(status: .changed, left: facts(100), right: facts(10)), .rightToLeft, "右が新しい")
    }

    func testAChangedFileWithTheSameOrUnknownDateCannotBeDecided() {
        XCTAssertNil(FolderPlan.direction(status: .changed, left: facts(10), right: facts(10)), "日時が同じなら、機械が決めない")
        XCTAssertNil(FolderPlan.direction(status: .changed, left: facts(10), right: facts(10.5)))
        XCTAssertNil(FolderPlan.direction(status: .changed, left: facts(nil), right: facts(10)))
        XCTAssertNil(FolderPlan.direction(status: .changed, left: nil, right: nil))
    }

    func testTheSummaryListsTheItemsAndWarnsAboutOverwrites() {
        let items = [FolderPlan.Item(path: "a.txt", direction: .leftToRight, overwrites: false),
                     FolderPlan.Item(path: "b.txt", direction: .rightToLeft, overwrites: true)]
        let text = FolderPlan.summary(items)
        XCTAssertTrue(text.contains("→  a.txt"))
        XCTAssertTrue(text.contains("←  b.txt"))
        XCTAssertTrue(text.contains("1"), "上書きの件数")
        let many = (0..<15).map { FolderPlan.Item(path: "f\($0)", direction: .leftToRight, overwrites: false) }
        XCTAssertTrue(FolderPlan.summary(many, limit: 10).contains("5"), "ほか 5 件")
        XCTAssertFalse(FolderPlan.summary(many, limit: 10).contains("f12"))
    }

    func testExecuteCopiesInTheDirectionOfEachItemAndKeepsGoingAfterAFailure() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-plan-\(UUID().uuidString)")
        let l = tmp.appendingPathComponent("l"), r = tmp.appendingPathComponent("r")
        try FileManager.default.createDirectory(at: l, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try Data("from-left".utf8).write(to: l.appendingPathComponent("a.txt"))
        try Data("from-right".utf8).write(to: r.appendingPathComponent("b.txt"))
        try Data("new".utf8).write(to: l.appendingPathComponent("c.txt"))
        try Data("old".utf8).write(to: r.appendingPathComponent("c.txt"))
        let items = [FolderPlan.Item(path: "a.txt", direction: .leftToRight, overwrites: false),
                     FolderPlan.Item(path: "missing.txt", direction: .leftToRight, overwrites: false),     // 元が無い → 失敗
                     FolderPlan.Item(path: "b.txt", direction: .rightToLeft, overwrites: false),
                     FolderPlan.Item(path: "c.txt", direction: .leftToRight, overwrites: true)]
        let failures = FolderPlan.execute(items, left: l, right: r)
        XCTAssertEqual(failures.count, 1)
        XCTAssertTrue(failures[0].hasPrefix("missing.txt"))
        XCTAssertEqual(try String(contentsOf: r.appendingPathComponent("a.txt"), encoding: .utf8), "from-left")
        XCTAssertEqual(try String(contentsOf: l.appendingPathComponent("b.txt"), encoding: .utf8), "from-right")
        XCTAssertEqual(try String(contentsOf: r.appendingPathComponent("c.txt"), encoding: .utf8), "new", "失敗のあとも、続けた")
    }

    func testExecuteRefusesToEscapeTheRoot() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-plan2-\(UUID().uuidString)")
        let l = tmp.appendingPathComponent("l"), r = tmp.appendingPathComponent("r")
        try FileManager.default.createDirectory(at: l, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let failures = FolderPlan.execute([FolderPlan.Item(path: "../escape.txt", direction: .leftToRight, overwrites: false)], left: l, right: r)
        XCTAssertEqual(failures.count, 1, "根の外へは、書かない")
    }
}

@MainActor
final class ListPaneCheckTests: XCTestCase {
    func testCheckingRowsPlansTheRightDirectionsAndApplyingCopies() throws {
        _ = NSApplication.shared
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-check-\(UUID().uuidString)")
        let l = tmp.appendingPathComponent("l"), r = tmp.appendingPathComponent("r")
        try FileManager.default.createDirectory(at: l, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        func put(_ dir: URL, _ name: String, _ text: String, daysAgo: Double) throws {
            let u = dir.appendingPathComponent(name)
            try Data(text.utf8).write(to: u)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-daysAgo * 86_400)], ofItemAtPath: u.path)
        }
        try put(l, "only-left.txt", "L", daysAgo: 1)
        try put(r, "only-right.txt", "R", daysAgo: 1)
        try put(l, "newer-left.txt", "new-left", daysAgo: 1); try put(r, "newer-left.txt", "old-right", daysAgo: 5)
        try put(l, "newer-right.txt", "old-left", daysAgo: 9); try put(r, "newer-right.txt", "new-right", daysAgo: 2)
        try put(l, "same-date.txt", "aaa", daysAgo: 3); try put(r, "same-date.txt", "bbb", daysAgo: 3)
        try put(l, "same.txt", "same", daysAgo: 3); try put(r, "same.txt", "same", daysAgo: 4)

        let lt = try RemoteTree.local(l), rt = try RemoteTree.local(r)
        let diff = TreeDiff.compare(leftPaths: lt.keys.sorted(), rightPaths: rt.keys.sorted(), leftHash: { lt[$0] }, rightHash: { rt[$0] })
        let pane = ListPane(diff: diff, roots: (.local(l), .local(r)), kind: .folder)
        XCTAssertTrue(pane.plannedItems().isEmpty, "既定は、何もチェックしない（勝手に書かない）")

        for name in ["only-left.txt", "only-right.txt", "newer-left.txt", "newer-right.txt", "same-date.txt", "same.txt"] {
            pane.toggleCheck(path: name)
        }
        let planned = Dictionary(uniqueKeysWithValues: pane.plannedItems().map { ($0.path, $0) })
        XCTAssertEqual(planned["only-left.txt"]?.direction, .leftToRight)
        XCTAssertEqual(planned["only-right.txt"]?.direction, .rightToLeft)
        XCTAssertEqual(planned["newer-left.txt"]?.direction, .leftToRight, "新しい左から、古い右へ")
        XCTAssertEqual(planned["newer-right.txt"]?.direction, .rightToLeft)
        XCTAssertNil(planned["same-date.txt"], "日時が同じで内容が違うものは、向きを決められないので、チェックできない")
        XCTAssertNil(planned["same.txt"], "同じものは、チェックできない")
        XCTAssertEqual(planned["newer-left.txt"]?.overwrites, true)
        XCTAssertEqual(planned["only-left.txt"]?.overwrites, false)

        pane.toggleCheck(path: "only-left.txt")                      // もう一度で、外れる
        XCTAssertNil(pane.plannedItems().first { $0.path == "only-left.txt" })

        XCTAssertTrue(FolderPlan.execute(pane.plannedItems(), left: l, right: r).isEmpty)
        XCTAssertEqual(try String(contentsOf: l.appendingPathComponent("only-right.txt"), encoding: .utf8), "R")
        XCTAssertFalse(FileManager.default.fileExists(atPath: r.appendingPathComponent("only-left.txt").path), "チェックを外したものは、写さない")
        XCTAssertEqual(try String(contentsOf: r.appendingPathComponent("newer-left.txt"), encoding: .utf8), "new-left")
        XCTAssertEqual(try String(contentsOf: l.appendingPathComponent("newer-right.txt"), encoding: .utf8), "new-right")
        XCTAssertEqual(try String(contentsOf: r.appendingPathComponent("same-date.txt"), encoding: .utf8), "bbb", "触っていない")
    }

    func testNothingCanBeCheckedWithoutLocalFolders() {
        _ = NSApplication.shared
        let l = ["a.txt": "1"], r = ["a.txt": "2"]
        let diff = TreeDiff.compare(leftPaths: l.keys.sorted(), rightPaths: r.keys.sorted(), leftHash: { l[$0] }, rightHash: { r[$0] })
        let pane = ListPane(diff: diff, roots: nil, kind: .folder)
        pane.toggleCheck(path: "a.txt")
        XCTAssertTrue(pane.plannedItems().isEmpty, "手元のフォルダ同士でなければ、書き込みを出さない")
        XCTAssertTrue(pane.checked.isEmpty)
    }
}

@MainActor
final class GutterSymbolTests: XCTestCase {
    func testTheMiddleArrowShowsTheRealDirection() {
        // 未チェック＝輪郭だけ（▷）、チェック済み＝塗りつぶし（▶）
        XCTAssertEqual(ListPane.gutterSymbol(status: .onlyLeft, direction: .leftToRight, isDirectory: false), "arrowtriangle.right")
        XCTAssertEqual(ListPane.gutterSymbol(status: .onlyLeft, direction: .leftToRight, isDirectory: false, checked: true), "arrowtriangle.right.fill")
        XCTAssertEqual(ListPane.gutterSymbol(status: .onlyRight, direction: .rightToLeft, isDirectory: false), "arrowtriangle.left")
        XCTAssertEqual(ListPane.gutterSymbol(status: .changed, direction: .leftToRight, isDirectory: false), "arrowtriangle.right", "新しい左から、古い右へ")
        XCTAssertEqual(ListPane.gutterSymbol(status: .changed, direction: .rightToLeft, isDirectory: false, checked: true), "arrowtriangle.left.fill")
    }

    func testAChangedRowWithoutADirectionShowsAFaintTwoWayArrowAndOthersShowNothing() {
        XCTAssertEqual(ListPane.gutterSymbol(status: .changed, direction: nil, isDirectory: false), "arrow.left.arrow.right")
        XCTAssertNil(ListPane.gutterSymbol(status: .identical, direction: nil, isDirectory: false))
        XCTAssertNil(ListPane.gutterSymbol(status: .changed, direction: .leftToRight, isDirectory: true), "ディレクトリには出さない")
        XCTAssertNil(ListPane.gutterSymbol(status: .onlyLeft, direction: nil, isDirectory: false), "向きが無ければ（手元でない等）出さない")
    }
}

@MainActor
final class TabSidebarVisibilityTests: XCTestCase {
    func testTheSidebarIsHiddenForOneTabAndShownFromTwo() {
        XCTAssertEqual(MainWindowController.tabSidebarWidth(tabCount: 0), 0)
        XCTAssertEqual(MainWindowController.tabSidebarWidth(tabCount: 1), 0)
        XCTAssertEqual(MainWindowController.tabSidebarWidth(tabCount: 2), 200)
        XCTAssertEqual(MainWindowController.tabSidebarWidth(tabCount: 5), 200)
    }
}

final class FolderFactsToleranceBoundaryTests: XCTestCase {
    private func facts(_ secondsAgo: TimeInterval) -> FileFacts {
        FileFacts(size: 1, date: Date(timeIntervalSince1970: 1_000_000 - secondsAgo))
    }

    /// 日時の許容差（`dateTolerance` = 1 秒）の境目：ちょうど 1 秒は同じ、それを超えたら、新しい側。
    func test_許容差のちょうどは同じ_超えたら新しい側() {
        XCTAssertEqual(FolderFacts.dateTolerance, 1)
        XCTAssertNil(FolderFacts.emphasis(left: facts(10), right: facts(11)).newerDate, "ちょうど 1.0 秒差は、決めない")
        XCTAssertEqual(FolderFacts.emphasis(left: facts(10), right: facts(11.001)).newerDate, .left, "1.001 秒差は、左が新しい")
        XCTAssertEqual(FolderFacts.emphasis(left: facts(11.001), right: facts(10)).newerDate, .right, "逆向きも同じ")
        XCTAssertNil(FolderFacts.emphasis(left: facts(11), right: facts(10)).newerDate, "逆向きのちょうど 1.0 秒差も、決めない")
    }

    /// コピーの向きも、同じ境目で決まる（上書きの向きなので、境目を外すと、新しい方が古い方で上書きされる）。
    func test_コピーの向きも同じ境目() {
        XCTAssertNil(FolderPlan.direction(status: .changed, left: facts(10), right: facts(11)))
        XCTAssertEqual(FolderPlan.direction(status: .changed, left: facts(10), right: facts(11.001)), .leftToRight)
    }

    /// 失敗は `パス: 理由` の形で返る（画面の一覧に、そのまま出す）。
    func test_失敗は_パス_理由_の形で返る() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-plan3-\(UUID().uuidString)")
        let l = tmp.appendingPathComponent("l"), r = tmp.appendingPathComponent("r")
        try FileManager.default.createDirectory(at: l, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: r, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let failures = FolderPlan.execute([FolderPlan.Item(path: "none.txt", direction: .leftToRight, overwrites: false)], left: l, right: r)
        XCTAssertEqual(failures.count, 1)
        XCTAssertTrue(failures[0].hasPrefix("none.txt: "), "パスのあとに、コロンと理由: \(failures[0])")
        XCTAssertGreaterThan(failures[0].count, "none.txt: ".count, "理由が空でない")
    }
}

/// MCR の枝全体レビュー（2026-11-16）の指摘：登録の巻き戻しの失敗を、捨てない。空の実行パスを、登録しない。
final class GitConfigRollbackFailureTests: XCTestCase {
    func test_巻き戻しも失敗したら_残っている設定を伝える() {
        var calls: [[String]] = []
        let result = GitConfigTool.registerMergeDetailed(executablePath: "/x/MrkDiff", current: { "vimdiff" }, check: { args in
            calls.append(args)
            // 3 つ目の書き込みが失敗し、そのあとの巻き戻し（セクションの削除・merge.tool の戻し）も、失敗する
            return !(args.contains("mergetool.mrkdiff.trustExitCode") || args.contains("--remove-section") || args == ["config", "--global", "merge.tool", "vimdiff"])
        })
        XCTAssertEqual(result, .partiallyRegistered("mergetool.mrkdiff, merge.tool"), "残っている設定を、名前で伝える")
    }

    func test_巻き戻しが成功すれば_失敗と巻き戻し済み() {
        let result = GitConfigTool.registerMergeDetailed(executablePath: "/x/MrkDiff", current: { nil }, check: { !$0.contains("mergetool.mrkdiff.trustExitCode") })
        XCTAssertEqual(result, .failedAndRolledBack)
    }

    func test_実行パスが空なら_何も書かずに登録しない() {
        var calls: [[String]] = []
        let result = GitConfigTool.registerMergeDetailed(executablePath: "", current: { nil }, check: { calls.append($0); return true })
        XCTAssertEqual(result, .noExecutable)
        XCTAssertTrue(calls.isEmpty, "空のコマンドを、git の設定に書かない")
    }

    func test_パスに引用符があれば_エスケープされる() {
        XCTAssertEqual(GitConfigTool.mergeCommandString(executablePath: "/x/My \"App\"/MrkDiff"),
                       "\"/x/My \\\"App\\\"/MrkDiff\" --merge3 --wait \"$LOCAL\" \"$BASE\" \"$REMOTE\" \"$MERGED\"")
    }
}
