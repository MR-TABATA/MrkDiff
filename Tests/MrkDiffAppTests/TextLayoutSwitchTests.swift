import XCTest
import AppKit
import MrDiffCore
@testable import MrkDiffApp

/// 左右 ⇄ 1 列を切り替えても落ちない。1 列は変わった行を 2 行に開くので、左右より行が多い。
/// 前の見せ方の行のまま列を動かすと、今の見せ方の行数を超えた添字を引いて落ちた（幅で自動に切り替わる
/// 機能を試していて見つかった）。
@MainActor
final class TextLayoutSwitchTests: XCTestCase {

    private func numbered(_ changing: Set<Int> = []) -> String {
        (1...40).map { changing.contains($0) ? "line \($0) CHANGED" : "line \($0)" }.joined(separator: "\n") + "\n"
    }

    func testSwitchingBetweenSideBySideAndOneColumnWithRowsOnScreenDoesNotCrash() throws {
        let saved = Settings.textLayout
        defer { Settings.textLayout = saved }

        Settings.textLayout = .unified
        let table = TextTable(rows: TextRows(diff: compareText(numbered(), numbered([3, 10, 20, 30]))))
        // 行が実際に作られる（画面に出ている）状態にして切り替える。
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = table.view
        table.view.frame = NSRect(x: 0, y: 0, width: 1000, height: 700)
        window.layoutIfNeeded()
        XCTAssertTrue(table.isUnifiedLayout)

        for layout in [TextLayout.sideBySide, .unified, .sideBySide, .unified] {
            Settings.textLayout = layout
            window.layoutIfNeeded()
            XCTAssertEqual(table.isUnifiedLayout, layout == .unified)
        }
    }
}
