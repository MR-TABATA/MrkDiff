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

    func testPickReportsTheItemAndTheSide() {
        _ = NSApplication.shared
        let p = HistoryPanel()
        p.show(items: [item("first"), item("second")])
        var got: [(String, Bool)] = []
        p.onPick = { got.append(($0.title, $1)) }
        p.pickForTesting(1, left: true)
        p.pickForTesting(0, left: false)
        XCTAssertEqual(got.map(\.0), ["second", "first"])
        XCTAssertEqual(got.map(\.1), [true, false], "A = 左、B = 右")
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

    func testPicksAreKeptPerSideAndToggleOff() {
        // A を選び、続けて B を選んでも、A は残る（A と B は、それぞれ覚える）。
        var a: String? = nil, b: String? = nil
        a = HistoryPicks.toggled(current: a, pressed: "x")
        b = HistoryPicks.toggled(current: b, pressed: "y")
        XCTAssertEqual(a, "x"); XCTAssertEqual(b, "y")
        a = HistoryPicks.toggled(current: a, pressed: "z")      // 別の行を A にすると、A だけ替わる
        XCTAssertEqual(a, "z"); XCTAssertEqual(b, "y")
        a = HistoryPicks.toggled(current: a, pressed: "z")      // 同じ行をもう一度 → 外れる
        XCTAssertNil(a); XCTAssertEqual(b, "y")
    }

    func testPanelRemembersWhichRowsAreChosen() {
        _ = NSApplication.shared
        let p = HistoryPanel()
        p.show(items: [item("one"), item("two")])
        let ids = p.items.map(\.id)
        p.setPicked(a: ids[0], b: ids[1])
        XCTAssertEqual(p.pickedA, ids[0])
        XCTAssertEqual(p.pickedB, ids[1])
        p.setPicked(a: nil, b: nil)
        XCTAssertNil(p.pickedA)
    }
}
