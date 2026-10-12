import XCTest
@testable import MrkDiffApp

/// ssh 先の指定の読み取りと、種類の判定・取得。**本物の ssh には繋がない** ── `ssh` と `scp` の代わりに、
/// 手元で同じことをする小さなスクリプトを PATH の先頭に置く（`RemoteAccess` は `/usr/bin/env ssh` を呼ぶ）。
final class RemoteTargetTests: XCTestCase {

    // MARK: - 指定の読み取り

    func testRemoteIsRecognizedFromHostColonPath() {
        XCTAssertEqual(PathInput.parseRemote("devbox:/var/www"), RemoteSpec(host: "devbox", path: "/var/www"))
        XCTAssertEqual(PathInput.parseRemote("  user@devbox:site/index.html \n"),
                       RemoteSpec(host: "user@devbox", path: "site/index.html"))
        XCTAssertEqual(PathInput.parseRemote("'devbox:/var/my dir'"), RemoteSpec(host: "devbox", path: "/var/my dir"))
        XCTAssertEqual(PathInput.parseRemote("devbox:/var/my\\ dir"), RemoteSpec(host: "devbox", path: "/var/my dir"))
    }

    func testLocalPathsAreNotMistakenForRemote() {
        XCTAssertNil(PathInput.parseRemote("/Users/me/a:b.txt"))     // ホスト部に / がある
        XCTAssertNil(PathInput.parseRemote("~/notes:old"))
        XCTAssertNil(PathInput.parseRemote("file:///tmp/a.txt"))
        XCTAssertNil(PathInput.parseRemote("C:\\Users\\a"))          // 1 文字のホストはドライブ文字
        XCTAssertNil(PathInput.parseRemote("devbox:"))               // パスが空
        XCTAssertNil(PathInput.parseRemote(""))
    }

    /// ホスト名が `-` で始まると、ssh にはオプションとして読まれる。受けない。
    func testHostStartingWithDashIsRefused() {
        XCTAssertNil(PathInput.parseRemote("-oFoo:/tmp"))
        XCTAssertNil(PathInput.parseRemote("-F:/tmp/x"))
    }

    func testResolveEndpointAcceptsRemoteWithoutTouchingTheNetworkAndLocalAsBefore() throws {
        XCTAssertEqual(try PathInput.resolveEndpoint("devbox:/srv/a.txt"), .remote(RemoteSpec(host: "devbox", path: "/srv/a.txt")))
        XCTAssertNil(try PathInput.resolveEndpoint("   "))
        XCTAssertThrowsError(try PathInput.resolveEndpoint("relative/path.txt"))
    }

    func testRemoteSpecNamesAndAppending() {
        let s = RemoteSpec(host: "devbox", path: "/var/www/")
        XCTAssertEqual(s.display, "devbox:/var/www/")
        XCTAssertEqual(s.appending("css/a.css"), RemoteSpec(host: "devbox", path: "/var/www/css/a.css"))
        XCTAssertEqual(RemoteSpec(host: "devbox", path: "/var/www").appending("x"), RemoteSpec(host: "devbox", path: "/var/www/x"))
        XCTAssertEqual(RemoteSpec(host: "h1", path: "/a/b.txt").tabName, "h1:b.txt")
    }

    // MARK: - ssh / scp の代わり

    private var shim: URL!
    private var oldPath: String!
    private var root: URL!

    override func setUpWithError() throws {
        let fm = FileManager.default
        root = fm.temporaryDirectory.appendingPathComponent("remote-target-\(UUID().uuidString)")
        shim = root.appendingPathComponent("bin")
        try fm.createDirectory(at: shim, withIntermediateDirectories: true)
        // ssh: 最後の引数（スクリプト）を手元で実行する。ホストは見ない。`FAIL` というホストなら失敗する。
        try write("ssh", """
        #!/bin/sh
        for a; do last=$a; done
        for a; do case "$a" in FAIL) echo "Permission denied (publickey)." >&2; exit 255;; esac; done
        exec sh -c "$last"
        """)
        // scp: `scp -Bp host:path dest` ── host: を外して手元で cp する。
        try write("scp", """
        #!/bin/sh
        n=$#; i=0
        for a; do i=$((i+1)); [ $i -eq $((n-1)) ] && src=$a; [ $i -eq $n ] && dest=$a; done
        exec cp "${src#*:}" "$dest"
        """)
        oldPath = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        setenv("PATH", shim.path + ":" + oldPath, 1)
    }

    override func tearDownWithError() throws {
        setenv("PATH", oldPath, 1)
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ name: String, _ body: String) throws {
        let url = shim.appendingPathComponent(name)
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    func testKindOfRemotePath() throws {
        let dir = root.appendingPathComponent("site"); try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("a b.txt"); try "hi".write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(try RemoteAccess.kind(of: .init(host: "devbox", path: dir.path)), .directory)
        XCTAssertEqual(try RemoteAccess.kind(of: .init(host: "devbox", path: file.path)), .file)   // 空白入りのパス
        XCTAssertEqual(try RemoteAccess.kind(of: .init(host: "devbox", path: dir.path + "/nope")), .missing)
    }

    func testSSHFailureComesBackAsAMessage() {
        XCTAssertThrowsError(try RemoteAccess.kind(of: .init(host: "FAIL", path: "/x"))) { error in
            XCTAssertEqual((error as? RemoteAccess.Failure)?.message, "Permission denied (publickey).")
        }
    }

    func testFetchWritesTheRemoteFileLocally() throws {
        let src = root.appendingPathComponent("remote.txt"); try "line1\nline2\n".write(to: src, atomically: true, encoding: .utf8)
        let dest = root.appendingPathComponent("out/A/remote.txt")
        try RemoteAccess.fetch(.init(host: "devbox", path: src.path), to: dest)
        XCTAssertEqual(try String(contentsOf: dest, encoding: .utf8), "line1\nline2\n")
    }

    func testFingerprintsListTheRemoteFolderRecursively() throws {
        let dir = root.appendingPathComponent("tree")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try "A".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "B".write(to: dir.appendingPathComponent("sub/b.txt"), atomically: true, encoding: .utf8)
        let fp = try RemoteAccess.fingerprints(.init(host: "devbox", path: dir.path))
        XCTAssertEqual(Set(fp.keys), ["a.txt", "sub/b.txt"])
        XCTAssertNotEqual(fp["a.txt"], fp["sub/b.txt"])
    }

    func testScratchCleanupRemovesOnlyOurOwnFolders() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("scratch-test-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let ours1 = dir.appendingPathComponent(RemoteScratch.prefix + "A"), ours2 = dir.appendingPathComponent(RemoteScratch.prefix + "B")
        let other = dir.appendingPathComponent("someone-elses")
        for d in [ours1, ours2, other] { try fm.createDirectory(at: d.appendingPathComponent("x"), withIntermediateDirectories: true) }
        RemoteScratch.removeAll(in: dir)
        XCTAssertFalse(fm.fileExists(atPath: ours1.path))
        XCTAssertFalse(fm.fileExists(atPath: ours2.path))
        XCTAssertTrue(fm.fileExists(atPath: other.path))      // よその置き場には触らない
    }
}
