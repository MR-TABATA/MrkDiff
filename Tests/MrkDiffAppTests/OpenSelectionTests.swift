import XCTest
@testable import MrkDiffApp

final class OpenSelectionTests: XCTestCase {

    func testDecideFirstByCountAndKind() {
        let f1 = URL(fileURLWithPath: "/a/one.txt")
        let f2 = URL(fileURLWithPath: "/a/two.txt")
        let d1 = URL(fileURLWithPath: "/a/dir1")
        let d2 = URL(fileURLWithPath: "/a/dir2")
        let isDir: (URL) -> Bool = { $0.lastPathComponent.hasPrefix("dir") }

        XCTAssertEqual(OpenSelection.decideFirst(urls: [], isFolder: isDir, isDirectory: isDir), .none)
        XCTAssertEqual(OpenSelection.decideFirst(urls: [f1], isFolder: isDir, isDirectory: isDir), .needSecond(f1, isFolder: false))
        XCTAssertEqual(OpenSelection.decideFirst(urls: [d1], isFolder: isDir, isDirectory: isDir), .needSecond(d1, isFolder: true))
        XCTAssertEqual(OpenSelection.decideFirst(urls: [f1, f2], isFolder: isDir, isDirectory: isDir), .openPair(f1, f2))
        XCTAssertEqual(OpenSelection.decideFirst(urls: [d1, d2], isFolder: isDir, isDirectory: isDir), .openPair(d1, d2))
        XCTAssertEqual(OpenSelection.decideFirst(urls: [f1, d1], isFolder: isDir, isDirectory: isDir), .mixedTypes(f1, d1))
        XCTAssertEqual(OpenSelection.decideFirst(urls: [d1, f1], isFolder: isDir, isDirectory: isDir), .mixedTypes(d1, f1))
        XCTAssertEqual(OpenSelection.decideFirst(urls: [f1, f2, d1], isFolder: isDir, isDirectory: isDir), .tooMany)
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

        XCTAssertNil(OpenSelection.localTypeMismatch(left: file, right: file2, isDirectory: isDir))
        XCTAssertNil(OpenSelection.localTypeMismatch(left: dir, right: dir2, isDirectory: isDir))
        XCTAssertNil(OpenSelection.localTypeMismatch(left: file, right: nil, isDirectory: isDir))
        XCTAssertNil(OpenSelection.localTypeMismatch(left: dir, right: remote, isDirectory: isDir))

        let mismatch1 = OpenSelection.localTypeMismatch(left: file, right: dir, isDirectory: isDir)
        XCTAssertEqual(mismatch1?.0, "one.txt")
        XCTAssertEqual(mismatch1?.1, "dirA")
        let mismatch2 = OpenSelection.localTypeMismatch(left: dir, right: file, isDirectory: isDir)
        XCTAssertEqual(mismatch2?.0, "dirA")
        XCTAssertEqual(mismatch2?.1, "one.txt")
    }

    func testLocalTreeFingerprintsFollowsFolderSymlink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("openselection-sym-\(UUID().uuidString)")
        let realDir = root.appendingPathComponent("real")
        try FileManager.default.createDirectory(at: realDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("hello".utf8).write(to: realDir.appendingPathComponent("hello.txt"))
        let linkDir = root.appendingPathComponent("link-dir")
        try FileManager.default.createSymbolicLink(at: linkDir, withDestinationURL: realDir)

        let fingerprints = try OpenSelection.localTreeFingerprints(linkDir)
        XCTAssertEqual(Array(fingerprints.keys), ["hello.txt"])
    }

    func testPackageAndPlainFileAreMixedTypes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("openselection-pkg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let plain = root.appendingPathComponent("plain.txt")
        try Data("a".utf8).write(to: plain)
        let pkg = root.appendingPathComponent("doc.rtfd")
        try FileManager.default.createDirectory(at: pkg, withIntermediateDirectories: true)
        let pkg2 = root.appendingPathComponent("doc2.rtfd")
        try FileManager.default.createDirectory(at: pkg2, withIntermediateDirectories: true)

        XCTAssertEqual(OpenSelection.decideFirst(urls: [pkg, plain]), .mixedTypes(pkg, plain))
        XCTAssertEqual(OpenSelection.decideFirst(urls: [pkg, pkg2]), .openPair(pkg, pkg2))
        XCTAssertTrue(OpenSelection.isTypeMismatch(pkg, plain))
        XCTAssertFalse(OpenSelection.isTypeMismatch(pkg, pkg2))
        let mismatch = OpenSelection.localTypeMismatch(left: .local(pkg), right: .local(plain))
        XCTAssertEqual(mismatch?.0, "doc.rtfd")
        XCTAssertEqual(mismatch?.1, "plain.txt")
    }

    func testInitialDirectoryUsesPickedPathForSpecialCharacters() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("openselection-init-pick-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let specialFile = root.appendingPathComponent("a\\b trailing ")
        try Data("x".utf8).write(to: specialFile)
        let specialDir = root.appendingPathComponent("dir\\name ")
        try FileManager.default.createDirectory(at: specialDir, withIntermediateDirectories: true)

        let pickedFile = OpenSelection.PickedPath(text: specialFile.path, url: specialFile)
        let pickedDir = OpenSelection.PickedPath(text: specialDir.path, url: specialDir)
        XCTAssertEqual(OpenSelection.initialDirectory(for: specialFile.path, picked: pickedFile), root.standardizedFileURL)
        XCTAssertEqual(OpenSelection.initialDirectory(for: specialDir.path, picked: pickedDir), specialDir.standardizedFileURL)

        try FileManager.default.removeItem(at: specialFile)
        XCTAssertNil(OpenSelection.initialDirectory(for: specialFile.path, picked: pickedFile))
    }

    func testDecideSecondCoversFilesFoldersAndPackages() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("openselection-second-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let f1 = root.appendingPathComponent("a.txt")
        let f2 = root.appendingPathComponent("b.txt")
        try Data("a".utf8).write(to: f1)
        try Data("b".utf8).write(to: f2)
        let d1 = root.appendingPathComponent("dir1")
        let d2 = root.appendingPathComponent("dir2")
        try FileManager.default.createDirectory(at: d1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: d2, withIntermediateDirectories: true)
        let pkg1 = root.appendingPathComponent("p1.rtfd")
        let pkg2 = root.appendingPathComponent("p2.rtfd")
        try FileManager.default.createDirectory(at: pkg1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: pkg2, withIntermediateDirectories: true)

        XCTAssertEqual(OpenSelection.decideSecond(first: f1, second: f2), .openPair(f1, f2))
        XCTAssertEqual(OpenSelection.decideSecond(first: d1, second: d2), .openPair(d1, d2))
        XCTAssertEqual(OpenSelection.decideSecond(first: pkg1, second: pkg2), .openPair(pkg1, pkg2))
        XCTAssertEqual(OpenSelection.decideSecond(first: f1, second: d1), .mixedTypes(f1, d1))
        XCTAssertEqual(OpenSelection.decideSecond(first: d1, second: f1), .mixedTypes(d1, f1))
        XCTAssertEqual(OpenSelection.decideSecond(first: pkg1, second: f1), .mixedTypes(pkg1, f1))
        XCTAssertEqual(OpenSelection.decideSecond(first: f1, second: pkg1), .mixedTypes(f1, pkg1))
    }

    func testMainWindowCompareLocalFoldersFollowsSymlinkDirectories() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("openselection-mw-sym-\(UUID().uuidString)")
        let realA = root.appendingPathComponent("realA")
        let realB = root.appendingPathComponent("realB")
        try FileManager.default.createDirectory(at: realA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: realB, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data("left".utf8).write(to: realA.appendingPathComponent("config.txt"))
        try Data("right".utf8).write(to: realB.appendingPathComponent("config.txt"))
        let linkA = root.appendingPathComponent("linkA")
        let linkB = root.appendingPathComponent("linkB")
        try FileManager.default.createSymbolicLink(at: linkA, withDestinationURL: realA)
        try FileManager.default.createSymbolicLink(at: linkB, withDestinationURL: realB)

        let diff = try MainWindowController.compareLocalFolders(linkA, linkB)
        XCTAssertEqual(diff.rows.map(\.path), ["config.txt"])
        XCTAssertEqual(diff.rows.first?.status, .changed)
    }

    @MainActor
    func testPathDialogHelperClearsPickedPathWhenFieldTextChanges() {
        let helper = PathDialogHelper()
        let url = URL(fileURLWithPath: "/tmp/a\\b trailing ")
        helper.recordPicked(url, isLeft: true)
        XCTAssertEqual(helper.pickedLeft, OpenSelection.PickedPath(text: url.path, url: url))

        // 「×」クリアや手編集でテキストが変わったら pickedLeft はリセットされる
        helper.left.stringValue = ""
        helper.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: helper.left))
        XCTAssertNil(helper.pickedLeft)

        // 同じ文字列を貼り直しても、古い pickedLeft は復活しない
        helper.left.stringValue = url.path
        helper.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: helper.left))
        XCTAssertNil(helper.pickedLeft)
    }
}
