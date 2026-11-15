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
