import XCTest
@testable import MrkDiffApp

final class FolderSyncTests: XCTestCase {
    private var tmp: URL!
    private var a: URL!
    private var b: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-sync-\(UUID().uuidString)")
        a = tmp.appendingPathComponent("a"); b = tmp.appendingPathComponent("b")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: b, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    private func write(_ s: String, _ root: URL, _ rel: String) throws {
        let u = root.appendingPathComponent(rel)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try s.write(to: u, atomically: true, encoding: .utf8)
    }
    private func read(_ root: URL, _ rel: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8)
    }

    func testCopyCreatesMissingDirectories() throws {
        try write("hello", a, "x/y/z.txt")
        try FolderSync.copy(relative: "x/y/z.txt", from: a, to: b)
        XCTAssertEqual(read(b, "x/y/z.txt"), "hello")
        XCTAssertEqual(read(a, "x/y/z.txt"), "hello", "元は残る")
    }

    func testCopyReplacesAndLeavesNoTempFile() throws {
        try write("new", a, "f.txt"); try write("old", b, "f.txt")
        try FolderSync.copy(relative: "f.txt", from: a, to: b)
        XCTAssertEqual(read(b, "f.txt"), "new")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: b.path), ["f.txt"], "一時ファイルが残らない")
    }

    func testRefusesPathsThatEscapeTheRoot() throws {
        try write("secret", tmp, "outside.txt")
        XCTAssertThrowsError(try FolderSync.copy(relative: "../outside.txt", from: a, to: b)) {
            XCTAssertEqual($0 as? FolderSync.Failure, .escapesRoot("../outside.txt"))
        }
        try write("x", a, "ok.txt")
        XCTAssertThrowsError(try FolderSync.copy(relative: "ok.txt/../../outside.txt", from: a, to: b))
        XCTAssertThrowsError(try FolderSync.copy(relative: "/etc/hosts", from: a, to: b))
        XCTAssertThrowsError(try FolderSync.trash(relative: "../outside.txt", in: a))
        XCTAssertEqual(read(tmp, "outside.txt"), "secret", "根の外は触られない")
    }

    func testRootPrefixLookalikeIsNotInside() throws {
        // /…/a と /…/a-evil は、接頭辞が同じだが、別の場所。
        let evil = tmp.appendingPathComponent("a-evil")
        try FileManager.default.createDirectory(at: evil, withIntermediateDirectories: true)
        XCTAssertThrowsError(try FolderSync.resolve(root: a, relative: "../a-evil/x"))
    }

    func testMissingSourceAndDirectoriesAreRejected() throws {
        XCTAssertThrowsError(try FolderSync.copy(relative: "none.txt", from: a, to: b)) {
            XCTAssertEqual($0 as? FolderSync.Failure, .sourceMissing("none.txt"))
        }
        try FileManager.default.createDirectory(at: a.appendingPathComponent("dir"), withIntermediateDirectories: true)
        XCTAssertThrowsError(try FolderSync.copy(relative: "dir", from: a, to: b)) {
            XCTAssertEqual($0 as? FolderSync.Failure, .notAFile("dir"))
        }
        XCTAssertThrowsError(try FolderSync.trash(relative: "dir", in: a))
    }

    func testTrashMovesTheFileAway() throws {
        try write("bye", a, "gone.txt")
        let trashed = try XCTUnwrap(try FolderSync.trash(relative: "gone.txt", in: a))
        defer { try? FileManager.default.removeItem(at: trashed) }   // 試験が、本物のゴミ箱を汚さない
        XCTAssertEqual(try? String(contentsOf: trashed, encoding: .utf8), "bye", "ゴミ箱に、中身ごと入る（戻せる）")
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.appendingPathComponent("gone.txt").path))
    }

    // MARK: - レビューの指摘の回帰

    func testCopyRefusesToReplaceADirectoryWithAFile() throws {
        // 左に ファイル a、右に ディレクトリ a/（中に x）。以前は、ディレクトリが、中身ごとファイルに置き換わった。
        try write("FILE", a, "a")
        try write("keep me", b, "a/x")
        XCTAssertThrowsError(try FolderSync.copy(relative: "a", from: a, to: b)) {
            XCTAssertEqual($0 as? FolderSync.Failure, .destinationIsDirectory("a"))
        }
        XCTAssertEqual(read(b, "a/x"), "keep me", "ディレクトリの中身は、そのまま")
    }

    func testResolveRefusesASymlinkThatLeadsOutsideTheRoot() throws {
        let outside = tmp.appendingPathComponent("outside")
        try write("SECRET", outside, "report.txt")
        try FileManager.default.createSymbolicLink(at: a.appendingPathComponent("link"), withDestinationURL: outside)
        XCTAssertThrowsError(try FolderSync.resolve(root: a, relative: "link/report.txt")) {
            XCTAssertEqual($0 as? FolderSync.Failure, .escapesRoot("link/report.txt"))
        }
        // 書き込み（複製）でも、根の外のファイルを書き換えない
        try write("OVERWRITE", b, "link/report.txt")
        XCTAssertThrowsError(try FolderSync.copy(relative: "link/report.txt", from: b, to: a))
        XCTAssertEqual(read(outside, "report.txt"), "SECRET")
    }

    func testTrashRefusesASymlinkedPathOutsideTheRoot() throws {
        let outside = tmp.appendingPathComponent("outside2")
        try write("SECRET", outside, "report.txt")
        try FileManager.default.createSymbolicLink(at: a.appendingPathComponent("link"), withDestinationURL: outside)
        XCTAssertThrowsError(try FolderSync.trash(relative: "link/report.txt", in: a))
        XCTAssertEqual(read(outside, "report.txt"), "SECRET", "根の外のファイルは、ゴミ箱へ行かない")
    }

    func testResolveStillAllowsOrdinaryPathsAndNewFiles() throws {
        try write("x", a, "d/f.txt")
        XCTAssertNoThrow(try FolderSync.resolve(root: a, relative: "d/f.txt"))
        XCTAssertNoThrow(try FolderSync.resolve(root: a, relative: "new/dir/file.txt"), "これから作る先も、通る")
    }

    func testResolveAllowsASymlinkThatStaysInsideTheRoot() throws {
        try write("x", a, "real/f.txt")
        try FileManager.default.createSymbolicLink(at: a.appendingPathComponent("alias"), withDestinationURL: a.appendingPathComponent("real"))
        XCTAssertNoThrow(try FolderSync.resolve(root: a, relative: "alias/f.txt"))
    }

    func testCopyDoesNotCopyASymlinkItself() throws {
        try write("target", a, "t.txt")
        try FileManager.default.createSymbolicLink(at: a.appendingPathComponent("l.txt"), withDestinationURL: a.appendingPathComponent("t.txt"))
        XCTAssertThrowsError(try FolderSync.copy(relative: "l.txt", from: a, to: b)) {
            XCTAssertEqual($0 as? FolderSync.Failure, .isSymlink("l.txt"))
        }
    }

    /// 読めない元を写そうとして失敗しても、先の既存のファイルは、そのまま（以前の内容が失われない）。
    func testAnUnreadableSourceLeavesTheExistingDestinationUntouched() throws {
        try write("source", a, "f.txt"); try write("keep", b, "f.txt")
        let src = a.appendingPathComponent("f.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: src.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: src.path) }
        guard !FileManager.default.isReadableFile(atPath: src.path) else { throw XCTSkip("この環境では、権限を外しても読める（root など）") }
        XCTAssertThrowsError(try FolderSync.copy(relative: "f.txt", from: a, to: b))
        XCTAssertEqual(read(b, "f.txt"), "keep", "失敗しても、先の中身は変わらない")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: b.path), ["f.txt"], "一時ファイルも残らない")
    }
}
