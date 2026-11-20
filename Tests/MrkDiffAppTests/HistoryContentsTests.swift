import XCTest
@testable import MrkDiffApp

/// 履歴（`history.db`）へ、秘密が入りうる種類の中身を送らないこと。
final class HistoryContentsTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-history-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: dir)
    }

    private func file(_ text: String) throws -> URL {
        let url = dir.appendingPathComponent(UUID().uuidString + ".tfstate")
        try Data(text.utf8).write(to: url)
        return url
    }

    func testKeepOutSendsNothingEvenWhenRawAndTheFileAreAvailable() throws {
        let url = try file("FAKE-PASSWORD-ON-DISK")
        XCTAssertNil(HistoryContents.data(raw: Data("FAKE-PASSWORD-RAW".utf8), keepOut: true, limit: 10_000, file: url))
        XCTAssertNil(HistoryContents.data(raw: nil, keepOut: true, limit: 10_000, file: url),
                     "中身を持たない種類は、ディスクから読み直して送ることもしない")
    }

    func testOrdinaryFilesAreStillSent() throws {
        let url = try file("plain on disk")
        XCTAssertEqual(HistoryContents.data(raw: Data("raw".utf8), keepOut: false, limit: 10_000, file: url), Data("raw".utf8))
        XCTAssertEqual(HistoryContents.data(raw: nil, keepOut: false, limit: 10_000, file: url), Data("plain on disk".utf8))
    }

    func testTheSizeLimitStillApplies() throws {
        let url = try file(String(repeating: "x", count: 100))
        XCTAssertNil(HistoryContents.data(raw: Data(count: 100), keepOut: false, limit: 50, file: url))
        XCTAssertNil(HistoryContents.data(raw: nil, keepOut: false, limit: 50, file: url))
    }

    /// 実際の保存部品（メモリ上）で: 中身を送らなければ、保存先に、中身（のハッシュ）が残らない。送れば、残る（対照）。
    func testStoreKeepsNoBlobWhenNothingIsSent() throws {
        let store = try TimeMachineStore(path: ":memory:")
        let secret = Data("FAKE-PASSWORD-AAAA".utf8)
        _ = try store.recordComparison(sourceA: "/x/a.tfstate", sourceB: "/x/b.tfstate", dataA: nil, dataB: nil,
                                       diffCount: 1, identical: false)
        _ = try store.recordComparison(sourceA: "/x/a.txt", sourceB: "/x/b.txt", dataA: secret, dataB: secret,
                                       diffCount: 0, identical: true)
        let all = try store.recentComparisons(limit: 10)
        let tf = try XCTUnwrap(all.first { $0.sourceA == "/x/a.tfstate" })
        let plain = try XCTUnwrap(all.first { $0.sourceA == "/x/a.txt" })
        XCTAssertNil(tf.hashA); XCTAssertNil(tf.hashB, "中身を送らなければ、履歴に、中身が残らない")
        XCTAssertNotNil(plain.hashA, "対照: 送れば、残る（この試験が、残る場合も見分けられることの確認）")
        XCTAssertEqual(try store.fetchBlob(hash: try XCTUnwrap(plain.hashA)), secret)
    }

    /// 履歴へ中身を送らないのは Terraform と SQLite だけ（ほかの種類は、これまでどおり送る）。実際の方針の関数を、直接呼ぶ。
    func testOnlyTerraformKeepsContentsOutOfHistory() {
        let all: [HistoryPolicy.Kind] = [.hex, .text, .image, .pdf, .docx, .terraform, .sqlite, .list, .font]
        for kind in all {
            XCTAssertEqual(HistoryPolicy.keepsContentsOutOfHistory(kind), kind == .terraform || kind == .sqlite, "\(kind)")
        }
    }
}
