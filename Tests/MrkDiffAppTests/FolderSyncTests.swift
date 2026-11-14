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
}
