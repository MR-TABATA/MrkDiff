import XCTest
@testable import MrkDiffApp

/// 貼り付けられたパスの整え方。ディスクは見ない `normalize` を縛り、`resolve` は実在の場所で確かめる。
final class PathInputTests: XCTestCase {

    func testEmptyIsNil() {
        XCTAssertNil(PathInput.normalize(""))
        XCTAssertNil(PathInput.normalize("  \n\t "))
        XCTAssertNil(PathInput.normalize("''"))
    }

    func testTrimsWhitespaceAndNewline() {
        XCTAssertEqual(PathInput.normalize("  /tmp/a.txt \n"), "/tmp/a.txt")
    }

    func testStripsOuterQuotesKeepingSpaces() {
        XCTAssertEqual(PathInput.normalize("'/tmp/my file.txt'"), "/tmp/my file.txt")
        XCTAssertEqual(PathInput.normalize("\"/tmp/my file.txt\""), "/tmp/my file.txt")
        // 引用符の中の \ は、そのままの文字（シェルの外の解釈はしない）。
        XCTAssertEqual(PathInput.normalize("'/tmp/a\\b'"), "/tmp/a\\b")
    }

    func testUnescapesShellBackslashes() {
        XCTAssertEqual(PathInput.normalize("/tmp/my\\ file\\ (1).txt"), "/tmp/my file (1).txt")
        XCTAssertEqual(PathInput.normalize("/tmp/x\\"), "/tmp/x\\")   // 末尾の \ は残す
    }

    func testFileURL() {
        XCTAssertEqual(PathInput.normalize("file:///tmp/my%20file.txt"), "/tmp/my file.txt")
    }

    func testTildeExpands() {
        XCTAssertEqual(PathInput.normalize("~/Documents/a.txt"), NSHomeDirectory() + "/Documents/a.txt")
        XCTAssertEqual(PathInput.normalize("'~/Documents/a.txt'"), NSHomeDirectory() + "/Documents/a.txt")
    }

    func testResolveErrors() {
        XCTAssertThrowsError(try PathInput.resolve("relative/a.txt")) {
            XCTAssertEqual($0 as? PathInput.Failure, .notAbsolute("relative/a.txt"))
        }
        XCTAssertThrowsError(try PathInput.resolve("/no/such/path/\(UUID().uuidString)")) {
            guard case .notFound = $0 as? PathInput.Failure else { return XCTFail("notFound を期待") }
        }
        XCTAssertNil(try PathInput.resolve("   "))
    }

    func testResolveExistingFileAndFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pathinput-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("my file.txt")
        try Data("x".utf8).write(to: file)
        XCTAssertEqual(try PathInput.resolve("'\(file.path)'")?.lastPathComponent, "my file.txt")
        XCTAssertNotNil(try PathInput.resolve(dir.path))   // フォルダも開ける
    }
}
