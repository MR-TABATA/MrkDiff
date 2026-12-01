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

    func testInitialDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("openselection-init-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let file = root.appendingPathComponent("sample.txt")
        try Data("x".utf8).write(to: file)

        XCTAssertEqual(OpenSelection.initialDirectory(for: file.path), root.standardizedFileURL)
        XCTAssertEqual(OpenSelection.initialDirectory(for: root.path), root.standardizedFileURL)
        XCTAssertNil(OpenSelection.initialDirectory(for: ""))
        XCTAssertNil(OpenSelection.initialDirectory(for: "host:/etc/hosts"))
        XCTAssertNil(OpenSelection.initialDirectory(for: "clipboard"))
        XCTAssertNil(OpenSelection.initialDirectory(for: "/no/such/path/\(UUID().uuidString)"))
    }

    func testResolvePathFieldPreservesSpecialCharactersWhenUnedited() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("openselection-pick-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let special = root.appendingPathComponent("a\\b trailing ")
        try Data("x".utf8).write(to: special)
        let other = root.appendingPathComponent("other.txt")
        try Data("y".utf8).write(to: other)

        let picked = OpenSelection.PickedPath(text: special.path, url: special)
        XCTAssertEqual(try OpenSelection.resolvePathField(raw: special.path, picked: picked), .local(special.standardizedFileURL))
        XCTAssertEqual(try OpenSelection.resolvePathField(raw: other.path, picked: picked), .local(other.standardizedFileURL))
        XCTAssertNil(try OpenSelection.resolvePathField(raw: "", picked: picked))

        try FileManager.default.removeItem(at: special)
        XCTAssertThrowsError(try OpenSelection.resolvePathField(raw: special.path, picked: picked)) {
            XCTAssertEqual($0 as? PathInput.Failure, .notFound(special.path))
        }
    }

    func testLocalTypeMismatch() {
        let file = Endpoint.local(URL(fileURLWithPath: "/a/one.txt"))
        let file2 = Endpoint.local(URL(fileURLWithPath: "/b/two.txt"))
        let dir = Endpoint.local(URL(fileURLWithPath: "/a/dirA"))
        let dir2 = Endpoint.local(URL(fileURLWithPath: "/b/dirB"))
        let remote = Endpoint.remote(RemoteSpec(host: "srv", path: "/etc/hosts"))
        let isDir: (URL) -> Bool = { $0.lastPathComponent.hasPrefix("dir") }

        XCTAssertNil(OpenSelection.localTypeMismatch(left: file, right: file2, isFolder: isDir))
        XCTAssertNil(OpenSelection.localTypeMismatch(left: dir, right: dir2, isFolder: isDir))
        XCTAssertNil(OpenSelection.localTypeMismatch(left: file, right: nil, isFolder: isDir))
        XCTAssertNil(OpenSelection.localTypeMismatch(left: dir, right: remote, isFolder: isDir))

        let mismatch1 = OpenSelection.localTypeMismatch(left: file, right: dir, isFolder: isDir)
        XCTAssertEqual(mismatch1?.0, "one.txt")
        XCTAssertEqual(mismatch1?.1, "dirA")
        let mismatch2 = OpenSelection.localTypeMismatch(left: dir, right: file, isFolder: isDir)
        XCTAssertEqual(mismatch2?.0, "dirA")
        XCTAssertEqual(mismatch2?.1, "one.txt")
    }
}
