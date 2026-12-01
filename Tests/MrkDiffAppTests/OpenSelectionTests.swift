import XCTest
@testable import MrkDiffApp

final class OpenSelectionTests: XCTestCase {

    func testDecideFirstByCountAndKind() {
        let f1 = URL(fileURLWithPath: "/a/one.txt")
        let f2 = URL(fileURLWithPath: "/a/two.txt")
        let d1 = URL(fileURLWithPath: "/a/dir1")
        let d2 = URL(fileURLWithPath: "/a/dir2")
        let isDir: (URL) -> Bool = { $0.lastPathComponent.hasPrefix("dir") }

        XCTAssertEqual(OpenSelection.decideFirst(urls: [], isFolder: isDir), .none)
        XCTAssertEqual(OpenSelection.decideFirst(urls: [f1], isFolder: isDir), .needSecond(f1, isFolder: false))
        XCTAssertEqual(OpenSelection.decideFirst(urls: [d1], isFolder: isDir), .needSecond(d1, isFolder: true))
        XCTAssertEqual(OpenSelection.decideFirst(urls: [f1, f2], isFolder: isDir), .openPair(f1, f2))
        XCTAssertEqual(OpenSelection.decideFirst(urls: [d1, d2], isFolder: isDir), .openPair(d1, d2))
        XCTAssertEqual(OpenSelection.decideFirst(urls: [f1, d1], isFolder: isDir), .mixedTypes(f1, d1))
        XCTAssertEqual(OpenSelection.decideFirst(urls: [d1, f1], isFolder: isDir), .mixedTypes(d1, f1))
        XCTAssertEqual(OpenSelection.decideFirst(urls: [f1, f2, d1], isFolder: isDir), .tooMany)
    }

    func testIsFolderTreatsPackageAsFileAndFollowsSymlink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("openselection-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let file = root.appendingPathComponent("plain.txt")
        try Data("a".utf8).write(to: file)
        let dir = root.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let pkg = root.appendingPathComponent("doc.rtfd")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        let linkToDir = root.appendingPathComponent("link-dir")
        try FileManager.default.createSymbolicLink(at: linkToDir, withDestinationURL: dir)
        let linkToFile = root.appendingPathComponent("link-file")
        try FileManager.default.createSymbolicLink(at: linkToFile, withDestinationURL: file)

        XCTAssertFalse(OpenSelection.isFolder(file))
        XCTAssertTrue(OpenSelection.isFolder(dir))
        XCTAssertFalse(OpenSelection.isFolder(pkg))
        XCTAssertTrue(OpenSelection.isFolder(linkToDir))
        XCTAssertFalse(OpenSelection.isFolder(linkToFile))
    }

    func testLeftContextLabel() {
        XCTAssertEqual(OpenSelection.leftContextLabel(for: URL(fileURLWithPath: "/Users/alice/dirA/config.json")), "dirA/config.json")
        XCTAssertEqual(OpenSelection.leftContextLabel(for: URL(fileURLWithPath: "/config.json")), "config.json")
    }
}
