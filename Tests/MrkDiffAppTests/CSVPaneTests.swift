import XCTest
import MrDiffCore
@testable import MrkDiffApp

@MainActor
final class CSVPaneTests: XCTestCase {
    private func pane(_ l: String, _ r: String) -> CSVPane {
        _ = NSApplication.shared
        return CSVPane(left: CSV.parse(Data(l.utf8), delimiter: 44), right: CSV.parse(Data(r.utf8), delimiter: 44),
                       infoText: "", byteCount: l.utf8.count + r.utf8.count)
    }

    func test_左右の行数と列数がそろい_違いの一覧が出る() {
        let p = pane("a,b\n1,2\n3,4\n", "a,b\n1,X\n")
        XCTAssertEqual(p.leftTableForTesting.numberOfRows, p.rightTableForTesting.numberOfRows)
        XCTAssertEqual(p.leftTableForTesting.numberOfColumns, 2)
        XCTAssertEqual(p.spotTitles.count, p.table.hunks.count)
        XCTAssertFalse(p.summary.isEmpty)
    }

    func test_違いが無ければ違いなしの要約() {
        let p = pane("a,b\n", "a,b\n")
        XCTAssertEqual(p.summary, S.identical)
        XCTAssertTrue(p.spotTitles.isEmpty)
        XCTAssertNil(p.revealNextSpot())
    }

    func test_次の違い_前の違いへ飛べて_端では止まる() {
        let p = pane("1\n2\n3\n4\n5\n", "1\nX\n3\nY\n5\n")
        XCTAssertEqual(p.revealNextSpot(), 0)
        XCTAssertEqual(p.revealNextSpot(), 1)
        XCTAssertNil(p.revealNextSpot())
        XCTAssertEqual(p.revealPreviousSpot(), 0)
        XCTAssertNil(p.revealPreviousSpot())
    }

    func test_列の幅は上限と下限の内側() {
        let p = pane("a,\(String(repeating: "x", count: 500))\n", "a,b\n")
        XCTAssertTrue(p.columnWidthsForTesting.allSatisfy { $0 >= 48 && $0 <= 300 })
    }

    func test_空のファイルでも落ちない() {
        let p = pane("", "")
        XCTAssertEqual(p.summary, S.identical)
    }
}

extension CSVPaneTests {
    func test_キー列を選ぶと比較がやり直され_変更が通知される() {
        let p = pane("id,v\n1,a\n2,b\n", "id,v\n2,b\n1,a\n")
        var notified = 0
        p.onChanged = { notified += 1 }
        XCTAssertFalse(p.table.isIdentical)
        p.setCompare(key: 0, alignHeaders: false)
        XCTAssertTrue(p.table.isIdentical)
        XCTAssertEqual(notified, 1)
        XCTAssertEqual(p.summary, S.identical)
        p.setCompare(key: nil, alignHeaders: false)
        XCTAssertFalse(p.table.isIdentical)
    }

    func test_見出しで列を合わせる() {
        let p = pane("id,name\n1,A\n", "name,id\nA,1\n")
        XCTAssertFalse(p.table.isIdentical)
        p.setCompare(key: nil, alignHeaders: true)
        XCTAssertTrue(p.table.isIdentical)
    }

    func test_列の記号() {
        XCTAssertEqual(CSVPane.columnLetter(0), "A")
        XCTAssertEqual(CSVPane.columnLetter(25), "Z")
        XCTAssertEqual(CSVPane.columnLetter(26), "AA")
    }
}

@MainActor
final class CSVPaneScrollTests: XCTestCase {
    private func spin(_ s: TimeInterval = 0.2) { RunLoop.current.run(until: Date().addingTimeInterval(s)) }

    func test_右を縦にスクロールすると左も同じ位置になり_逆も同じ() {
        _ = NSApplication.shared
        let body = (0..<400).map { "\($0),v\($0)" }.joined(separator: "\n") + "\n"
        let p = CSVPane(left: CSV.parse(Data(body.utf8), delimiter: 44), right: CSV.parse(Data(body.utf8), delimiter: 44),
                        infoText: "", byteCount: 0)
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 1000, height: 400))
        p.view.frame = host.bounds
        host.addSubview(p.view)
        host.layoutSubtreeIfNeeded()
        spin()
        let right = p.scrollView.contentView
        let left = p.leftTableForTesting.enclosingScrollView!.contentView
        right.scroll(to: NSPoint(x: 0, y: 1234))
        p.scrollView.reflectScrolledClipView(right)
        spin()
        XCTAssertEqual(left.bounds.origin.y, right.bounds.origin.y, accuracy: 0.5, "右→左")
        left.scroll(to: NSPoint(x: 0, y: 700))
        p.leftTableForTesting.enclosingScrollView!.reflectScrolledClipView(left)
        spin()
        XCTAssertEqual(left.bounds.origin.y, right.bounds.origin.y, accuracy: 0.5, "左→右")
        XCTAssertEqual(p.leftTableForTesting.frame.height, p.rightTableForTesting.frame.height, accuracy: 0.5)
    }
}
