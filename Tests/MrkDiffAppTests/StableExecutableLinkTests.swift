import XCTest
@testable import MrkDiffApp

/// Fork / Sourcetree はコマンドをシェル経由で実行しており、パスにスペースがあると
/// 単語分割されて起動に失敗する（実機で確認済み。旧アプリ名 "MrkDiff Hex" 自体に
/// スペースがあった。いまも置き場所にスペースがあれば起きる）。回避策のシンボリックリンク作成ロジックのテスト。
final class StableExecutableLinkTests: XCTestCase {

    func testCreatesLinkPointingAtTarget() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = "/Applications/My Tools/MrkDiff.app/Contents/MacOS/MrkDiff"

        let path = try StableExecutableLink.ensure(target: target, directory: dir)

        XCTAssertFalse(path.contains(" "), "案内するパス自体にスペースがあっては意味が無い")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: path), target)
    }

    func testReplacesStaleLinkWhenTargetChanges() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let oldTarget = "/Applications/My Tools/MrkDiff.app/Contents/MacOS/MrkDiff"
        let newTarget = "/Users/tester/My Apps/MrkDiff.app/Contents/MacOS/MrkDiff"

        let path1 = try StableExecutableLink.ensure(target: oldTarget, directory: dir)
        let path2 = try StableExecutableLink.ensure(target: newTarget, directory: dir)

        XCTAssertEqual(path1, path2, "リンク自体の場所は変わらない")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: path2), newTarget)
    }

    func testIsIdempotentWhenTargetUnchanged() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = "/Applications/My Tools/MrkDiff.app/Contents/MacOS/MrkDiff"

        _ = try StableExecutableLink.ensure(target: target, directory: dir)
        let path = try StableExecutableLink.ensure(target: target, directory: dir)

        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: path), target)
    }

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
