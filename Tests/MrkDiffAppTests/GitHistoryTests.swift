import XCTest
@testable import MrkDiffApp

final class GitHistoryTests: XCTestCase {

    // MARK: 解析

    func testParseReadsHeaderAndPath() {
        let out = "\u{1e}aaaa1111bbbb2222\u{1f}Luke\u{1f}2025-09-23T19:55:00+09:00\u{1f}Conditionally collect\n\nsrc/mod.rs\n" +
                  "\u{1e}cccc3333dddd4444\u{1f}Niklas\u{1f}2025-09-16T10:00:00+00:00\u{1f}rename fields\n\nsrc/old_name.rs\n"
        let e = GitHistory.parse(out)
        XCTAssertEqual(e.count, 2)
        XCTAssertEqual(e[0].author, "Luke")
        XCTAssertEqual(e[0].subject, "Conditionally collect")
        XCTAssertEqual(e[0].path, "src/mod.rs")
        XCTAssertEqual(e[0].shortHash, "aaaa1111")
        XCTAssertEqual(e[1].path, "src/old_name.rs", "改名を追うので、版ごとにパスが違いうる")
        XCTAssertLessThan(e[1].date, e[0].date)
    }

    func testParseSkipsOnlyTheBrokenEntries() {
        let good = "\u{1e}h1\u{1f}A\u{1f}2025-01-01T00:00:00+00:00\u{1f}ok\n\nf.txt\n"
        let badDate = "\u{1e}h2\u{1f}A\u{1f}yesterday\u{1f}x\n\nf.txt\n"
        let noPath = "\u{1e}h3\u{1f}A\u{1f}2025-01-01T00:00:00+00:00\u{1f}x\n\n"
        let short = "\u{1e}h4\u{1f}A\n\nf.txt\n"
        let e = GitHistory.parse(good + badDate + noPath + short + good)
        XCTAssertEqual(e.map(\.hash), ["h1", "h1"], "壊れた 3 件だけを飛ばし、前後の正しい行は残す")
    }

    func testSubjectMayContainTheFieldSeparatorAndEmpty() {
        let e = GitHistory.parse("\u{1e}h\u{1f}A\u{1f}2025-01-01T00:00:00+00:00\u{1f}a\u{1f}b\n\nf\n")
        XCTAssertEqual(e.first?.subject, "a\u{1f}b")
        XCTAssertTrue(GitHistory.parse("").isEmpty)
    }

    // MARK: git の場所

    func testLocatePrefersKnownPathsAndNeverTouchesTheShimWithoutTools() {
        XCTAssertEqual(GitHistory.locate(fileExists: { $0 == "/opt/homebrew/bin/git" }, commandLineToolsInstalled: { false })?.path,
                       "/opt/homebrew/bin/git")
        // /usr/bin/git だけがあって、コマンドラインツールが無い → 呼ばない（インストール画面が出るため）。
        XCTAssertNil(GitHistory.locate(fileExists: { $0 == "/usr/bin/git" }, commandLineToolsInstalled: { false }))
        XCTAssertEqual(GitHistory.locate(fileExists: { $0 == "/usr/bin/git" }, commandLineToolsInstalled: { true })?.path, "/usr/bin/git")
        XCTAssertNil(GitHistory.locate(fileExists: { _ in false }, commandLineToolsInstalled: { true }))
    }

    // MARK: 本物の git（隔離した一時リポジトリ）

    private var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    private func git(_ args: [String]) throws {
        let g = try XCTUnwrap(GitHistory.locate(), "git が無い")
        let all = ["-c", "user.name=Tester", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false"] + args
        XCTAssertNotNil(GitHistory.run(all, in: tmp, git: g), args.joined(separator: " "))
    }

    func testRealRepositoryHistoryFollowsRenamesAndReadsOldContent() throws {
        try XCTSkipIf(GitHistory.locate() == nil, "git が使えない環境")
        try git(["init", "-q"])
        let a = tmp.appendingPathComponent("a.txt")
        try "one\n".write(to: a, atomically: true, encoding: .utf8)
        try git(["add", "a.txt"]); try git(["commit", "-q", "-m", "first"])
        try "one\ntwo\n".write(to: a, atomically: true, encoding: .utf8)
        try git(["commit", "-q", "-am", "second"])
        try git(["mv", "a.txt", "b.txt"]); try git(["commit", "-q", "-m", "rename"])
        let b = tmp.appendingPathComponent("b.txt")
        try "one\ntwo\nthree\n".write(to: b, atomically: true, encoding: .utf8)
        try git(["commit", "-q", "-am", "third"])

        let root = try XCTUnwrap(GitHistory.repoRoot(for: b))
        XCTAssertEqual(root.resolvingSymlinksInPath().path, tmp.resolvingSymlinksInPath().path)
        let e = GitHistory.entries(for: b)
        XCTAssertEqual(e.map(\.subject), ["third", "rename", "second", "first"], "改名の前まで、さかのぼれる（新しい順）")
        XCTAssertEqual(e.map(\.path), ["b.txt", "b.txt", "a.txt", "a.txt"], "版ごとのパス")
        let old = try XCTUnwrap(GitHistory.content(of: e[2], in: root))
        XCTAssertEqual(String(decoding: old, as: UTF8.self), "one\ntwo\n", "改名前の版の中身")
        XCTAssertEqual(e.first?.author, "Tester")
    }

    func testNonRepositoryAndMissingFileGiveNoHistory() throws {
        try XCTSkipIf(GitHistory.locate() == nil, "git が使えない環境")
        let f = tmp.appendingPathComponent("plain.txt")
        try "x".write(to: f, atomically: true, encoding: .utf8)
        XCTAssertNil(GitHistory.repoRoot(for: f))
        XCTAssertTrue(GitHistory.entries(for: f).isEmpty)
    }

    func testUserGitConfigIsNotRead() throws {
        // 利用者の設定（別名・pager など）が、結果を変えない：隔離の環境変数が効いていること。
        try XCTSkipIf(GitHistory.locate() == nil, "git が使えない環境")
        let out = GitHistory.run(["config", "--global", "--list"], in: tmp)
        XCTAssertTrue(out == nil || out!.isEmpty, "global 設定は空として扱われる")
    }

    // MARK: - レビューの指摘の回帰（本物の git で）

    private func gitCommand(_ args: [String], in dir: URL, env: [String: String] = [:]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = dir
        var e = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null", "PATH": "/usr/bin:/bin", "HOME": dir.path]
        e.merge(env) { $1 }
        p.environment = e
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try? p.run(); p.waitUntilExit()
    }

    private func makeRepo(_ name: String) throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        gitCommand(["init", "-q", "-b", "main"], in: d)
        gitCommand(["config", "user.email", "t@e.com"], in: d); gitCommand(["config", "user.name", "t"], in: d)
        return d
    }

    func testHistoryIncludesAConflictResolvingMergeCommit() throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git") else { throw XCTSkip("git が無い") }
        let d = try makeRepo("evil"); defer { try? FileManager.default.removeItem(at: d) }
        func w(_ s: String) { try? Data(s.utf8).write(to: d.appendingPathComponent("f.txt")) }
        w("a\nb\nc\n"); gitCommand(["add", "."], in: d); gitCommand(["commit", "-qm", "base"], in: d)
        gitCommand(["switch", "-qc", "feat"], in: d); w("a\nB-theirs\nc\n"); gitCommand(["commit", "-qam", "theirs"], in: d)
        gitCommand(["switch", "-q", "main"], in: d); w("a\nB-mine\nc\n"); gitCommand(["commit", "-qam", "mine"], in: d)
        gitCommand(["merge", "feat"], in: d)
        w("a\nB-RESOLVED\nc\n"); gitCommand(["add", "."], in: d); gitCommand(["commit", "-qm", "RESOLVE-MERGE"], in: d)
        let subjects = GitHistory.entries(for: d.appendingPathComponent("f.txt")).map(\.subject)
        XCTAssertTrue(subjects.contains("RESOLVE-MERGE"), "競合を解消したマージが、履歴に出ない: \(subjects)")
        XCTAssertEqual(subjects.first, "RESOLVE-MERGE")
    }

    func testHistoryIgnoresTheCallersGitEnvironment() throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git") else { throw XCTSkip("git が無い") }
        let other = try makeRepo("other"), repo = try makeRepo("repo")
        defer { try? FileManager.default.removeItem(at: other); try? FileManager.default.removeItem(at: repo) }
        try Data("1\n".utf8).write(to: repo.appendingPathComponent("f.txt"))
        gitCommand(["add", "."], in: repo); gitCommand(["commit", "-qm", "inRepo"], in: repo)
        setenv("GIT_DIR", other.appendingPathComponent(".git").path, 1)     // git mergetool・フックから起動された状況
        setenv("GIT_WORK_TREE", other.path, 1)
        defer { unsetenv("GIT_DIR"); unsetenv("GIT_WORK_TREE") }
        XCTAssertEqual(GitHistory.entries(for: repo.appendingPathComponent("f.txt")).map(\.subject), ["inRepo"])
    }

    func testEntriesCheckedDistinguishesFailureFromNoHistory() throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/git") else { throw XCTSkip("git が無い") }
        let repo = try makeRepo("empty"); defer { try? FileManager.default.removeItem(at: repo) }
        try Data("1\n".utf8).write(to: repo.appendingPathComponent("f.txt"))     // 追跡していない
        XCTAssertEqual(GitHistory.entriesChecked(for: repo.appendingPathComponent("f.txt"))?.count, 0, "履歴が無いだけ（失敗ではない）")
        let notARepo = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-norepo-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: notARepo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: notARepo) }
        XCTAssertNil(GitHistory.entriesChecked(for: notARepo.appendingPathComponent("f.txt")), "git が失敗したら、nil")
    }
}
