import XCTest
import AppKit
@testable import MrkDiffApp

@MainActor
final class HistoryPanelTests: XCTestCase {

    private func item(_ title: String, data: Data? = Data("x".utf8)) -> HistoryItem {
        HistoryItem(id: UUID().uuidString, badge: "git", badgeColor: .systemGreen, title: title, detail: "d", date: Date(), load: { data })
    }

    func testShowingItemsAndMessages() {
        _ = NSApplication.shared
        let p = HistoryPanel()
        p.show(items: [item("a"), item("b")])
        XCTAssertEqual(p.items.map(\.title), ["a", "b"])
        p.show(message: "なし")
        XCTAssertTrue(p.items.isEmpty, "メッセージを出すときは、古い行を残さない")
        p.show(items: [])
        XCTAssertTrue(p.items.isEmpty)
    }

    func testSelectingARowReportsItAndTheOlderOne() {
        _ = NSApplication.shared
        let p = HistoryPanel()
        p.show(items: [item("newest"), item("middle"), item("oldest")])
        var got: [(String, String?)] = []
        p.onSelect = { got.append(($0.title, $1?.title)) }
        p.selectForTesting(0)
        p.selectForTesting(2)
        XCTAssertEqual(got.map(\.0), ["newest", "oldest"])
        XCTAssertEqual(got[0].1, "middle", "前 ＝ 1 つ古い版")
        XCTAssertNil(got[1].1, "最初の版には、前が無い")
    }

    func testLoadIsLazy() {
        // 画面に出すだけでは、版の中身を読まない（押されたときだけ）。
        _ = NSApplication.shared
        var loaded = 0
        let counting = HistoryItem(id: UUID().uuidString, badge: "git", badgeColor: .systemGreen, title: "t", detail: "d", date: Date(),
                                   load: { loaded += 1; return nil })
        let p = HistoryPanel()
        p.show(items: [counting])
        XCTAssertEqual(loaded, 0)
    }

    func testDefaultSideIsRight() {
        _ = NSApplication.shared
        XCTAssertFalse(HistoryPanel().forLeft, "既定は右のファイルの履歴")
    }

    func testPanelRemembersTheSelectedRow() {
        _ = NSApplication.shared
        let p = HistoryPanel()
        p.show(items: [item("one"), item("two")])
        p.setSelected(p.items[1].id)
        XCTAssertEqual(p.selectedID, p.items[1].id)
        p.setSelected(nil)
        XCTAssertNil(p.selectedID)
    }
}

@MainActor
final class HistorySourcesTests: XCTestCase {
    private func store() throws -> TimeMachineStore { try TimeMachineStore(path: ":memory:") }

    func test_MrkDiffの記録が_適用の後と前つきで並ぶ() throws {
        _ = NSApplication.shared
        let s = try store()
        let url = URL(fileURLWithPath: "/tmp/mrkdiff-history-test.txt")
        try s.recordMerge(targetURL: url, spotIndex: 2, beforeData: Data("old".utf8), afterData: Data("new".utf8))
        let items = HistorySources.mergeItems(for: url, store: s)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items[0].badge, "MrkDiff")
        XCTAssertTrue(items[0].title.contains("3"), "違い #3（0 始まりの 2）")
        XCTAssertEqual(items[0].load(), Data("new".utf8))
        XCTAssertEqual(items[0].before?.load(), Data("old".utf8))
        XCTAssertTrue(HistorySources.mergeItems(for: URL(fileURLWithPath: "/tmp/other.txt"), store: s).isEmpty, "他のファイルの記録は出ない")
    }

    func test_出どころをまたいでも_日付の新しい順で_前は同じ出どころから取る() {
        _ = NSApplication.shared
        func item(_ id: String, _ badge: String, _ t: TimeInterval, before: Bool = false) -> HistoryItem {
            HistoryItem(id: id, badge: badge, badgeColor: .systemGreen, title: id, detail: "", date: Date(timeIntervalSince1970: t),
                        load: { Data(id.utf8) }, before: before ? ("前", { Data("b".utf8) }) : nil)
        }
        let merged = HistorySources.merged([[item("g2", "git", 30), item("g1", "git", 10)],
                                            [item("m1", "MrkDiff", 20, before: true)]])
        XCTAssertEqual(merged.map(\.id), ["g2", "m1", "g1"])
        let p = HistoryPanel()
        p.show(items: merged)
        XCTAssertEqual(p.olderItem(at: 0)?.id, "g1", "git の前は、間の MrkDiff の記録を飛ばして git の 1 つ古い版")
        XCTAssertEqual(p.olderItem(at: 1)?.title, "前", "MrkDiff の記録の前は、適用する前の中身")
        XCTAssertEqual(p.olderItem(at: 1)?.load(), Data("b".utf8))
        XCTAssertNil(p.olderItem(at: 2), "最初の版には前が無い")
    }

    func test_取り消し済みの印() throws {
        _ = NSApplication.shared
        let s = try store()
        let url = URL(fileURLWithPath: "/tmp/mrkdiff-history-undone.txt")
        let id = try s.recordMerge(targetURL: url, spotIndex: 0, beforeData: Data("a".utf8), afterData: Data("b".utf8))
        try s.setUndone(id: id, undone: true)
        XCTAssertTrue(HistorySources.mergeItems(for: url, store: s)[0].title.contains(S.t("取り消し済み", "undone")))
    }

    func test_版が無いファイルでも落ちない() {
        XCTAssertTrue(HistorySources.versionItems(for: URL(fileURLWithPath: "/nonexistent/file.txt")).isEmpty)
    }

    func test_出どころの中の順序は_日付が前後していても保つ() {
        _ = NSApplication.shared
        func item(_ id: String, _ t: TimeInterval) -> HistoryItem {
            HistoryItem(id: id, badge: "git", badgeColor: .systemGreen, title: id, detail: "", date: Date(timeIntervalSince1970: t), load: { nil })
        }
        // git の順（親子の順）では、リベースのあと、作者日付が前後する
        let gitList = [item("c3", 50), item("c2", 90), item("c1", 10)]
        let other = [HistoryItem(id: "m", badge: "MrkDiff", badgeColor: .systemPurple, title: "m", detail: "", date: Date(timeIntervalSince1970: 70), load: { nil })]
        let merged = HistorySources.merged([gitList, other])
        XCTAssertEqual(merged.filter { $0.badge == "git" }.map(\.id), ["c3", "c2", "c1"], "git の順を並べ替えない")
        XCTAssertEqual(merged.map(\.id), ["m", "c3", "c2", "c1"], "他の出どころは、日付の位置へ混ざる")
    }
}

@MainActor
final class HistoryMergeEdgeTests: XCTestCase {
    private func item(_ id: String, _ t: TimeInterval, badge: String = "git") -> HistoryItem {
        HistoryItem(id: id, badge: badge, badgeColor: .systemGreen, title: id, detail: "", date: Date(timeIntervalSince1970: t), load: { nil })
    }

    func test_同じ日付なら_渡した順() {
        _ = NSApplication.shared
        let merged = HistorySources.merged([[item("g", 100)], [item("m", 100, badge: "MrkDiff")]])
        XCTAssertEqual(merged.map(\.id), ["g", "m"], "同日付は、先に渡した出どころが先")
    }

    func test_空のリストと_空の配列でも落ちない() {
        _ = NSApplication.shared
        XCTAssertTrue(HistorySources.merged([]).isEmpty)
        XCTAssertTrue(HistorySources.merged([[], []]).isEmpty)
        XCTAssertEqual(HistorySources.merged([[], [item("a", 1)], []]).map(\.id), ["a"])
    }
}
