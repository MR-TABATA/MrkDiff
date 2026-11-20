import XCTest
import MrDiffCore
@testable import MrkDiffApp

final class DiffMapTests: XCTestCase {
    typealias G = DiffMapView.Geometry

    func testRowToYAndBack() {
        XCTAssertEqual(G.y(forRow: 0, totalRows: 100, height: 200), 0)
        XCTAssertEqual(G.y(forRow: 50, totalRows: 100, height: 200), 100)
        XCTAssertEqual(G.y(forRow: 100, totalRows: 100, height: 200), 200)
        XCTAssertEqual(G.y(forRow: 999, totalRows: 100, height: 200), 200, "範囲の外は端")
        XCTAssertEqual(G.row(forY: 100, totalRows: 100, height: 200), 50)
        XCTAssertEqual(G.row(forY: 200, totalRows: 100, height: 200), 99, "下端は最後の行（範囲を超えない）")
        XCTAssertEqual(G.row(forY: -5, totalRows: 100, height: 200), 0)
    }

    func testEmptyAndZeroHeightDoNotCrash() {
        XCTAssertEqual(G.y(forRow: 3, totalRows: 0, height: 100), 0)
        XCTAssertEqual(G.row(forY: 10, totalRows: 0, height: 100), 0)
        XCTAssertEqual(G.row(forY: 10, totalRows: 10, height: 0), 0)
    }

    func testThinSpanKeepsMinimumHeightAndStaysInside() {
        let top = DiffMapView.Span(start: 0, end: 1, kind: .changed)
        let b1 = G.band(for: top, totalRows: 10_000_000, height: 400)
        XCTAssertEqual(b1.height, G.minimumSpanHeight)
        let last = DiffMapView.Span(start: 9_999_999, end: 10_000_000, kind: .added)
        let b2 = G.band(for: last, totalRows: 10_000_000, height: 400)
        XCTAssertLessThanOrEqual(b2.y + b2.height, 400, "最後の行の塊が、地図の外へはみ出さない")
    }

    func testViewportHasMinimumHeight() {
        let v = G.viewport(0..<3, totalRows: 1_000_000, height: 300)
        XCTAssertEqual(v.height, G.minimumViewportHeight)
    }

    @MainActor func testSpansFromHunksSkipEqualAndUseVisualStart() {
        let hunks = [
            TextRows.Hunk(row: 2, rows: 3, kind: .changed),
            TextRows.Hunk(row: 10, rows: 1, kind: .added),
        ]
        // 1 列表示のように、行が 2 倍に開く並び。
        let spans = DiffMapView.spans(from: hunks) { $0 * 2 }
        XCTAssertEqual(spans, [
            .init(start: 4, end: 10, kind: .changed),
            .init(start: 20, end: 22, kind: .added),
        ])
    }
}

/// 帯を押すと、押した高さに、その違いを持ってくる。帯でない所は、いままでどおり、その位置へ移る。
@MainActor
final class DiffMapAlignTests: XCTestCase {
    private func map() -> DiffMapView {
        let m = DiffMapView(frame: NSRect(x: 0, y: 0, width: 16, height: 1000))
        m.totalRows = 100
        m.spans = [DiffMapView.Span(start: 10, end: 14, kind: .removed), DiffMapView.Span(start: 60, end: 61, kind: .added)]
        return m
    }

    func testPressingABandAlignsThatHunkAtThePressedHeight() {
        let m = map()
        var aligned: [(Range<Int>, CGFloat)] = []
        var jumped: [Int] = []
        m.onAlign = { aligned.append(($0, $1)) }
        m.onJump = { jumped.append($0) }
        m.jumpForTesting(y: 110)    // 10〜13 行目 = 100pt〜140pt の帯の中（帯の上のほうを押す）
        XCTAssertEqual(aligned.map(\.0), [10..<14], "その違いの行の範囲")
        XCTAssertEqual(aligned.map(\.1), [120], "帯の中心の高さ（押した高さでなく）。本文の違いの中心を、ここへ合わせる")
        XCTAssertTrue(jumped.isEmpty)
    }

    func testPressingOutsideABandJumpsToThatPosition() {
        let m = map()
        var aligned = 0
        var jumped: [Int] = []
        m.onAlign = { _, _ in aligned += 1 }
        m.onJump = { jumped.append($0) }
        m.jumpForTesting(y: 400)
        XCTAssertEqual(aligned, 0)
        XCTAssertEqual(jumped, [40])
    }

    func testAThinBandCanStillBePressedWithASmallMargin() {
        let m = map()
        var aligned: [Range<Int>] = []
        m.onAlign = { rows, _ in aligned.append(rows) }
        m.jumpForTesting(y: 600 + 16)   // 1 行の帯（600pt〜610pt）の少し外（余裕 8pt 以内）
        m.jumpForTesting(y: 600 - 2)
        XCTAssertEqual(aligned, [60..<61, 60..<61])
    }

    typealias G = DiffMapView.Geometry

    // MARK: - つまみ（いまの位置の印）

    func testThumbIsAtTheTopWhenAtTheStartAndAtTheBottomWhenAtTheEnd() {
        let top = G.thumb(visible: 0..<20, totalRows: 100, height: 1000, share: 0.25)
        XCTAssertEqual(top.y, 0)
        let end = G.thumb(visible: 80..<100, totalRows: 100, height: 1000, share: 0.25)
        XCTAssertEqual(end.y + end.height, 1000, accuracy: 0.001, "末尾にいれば、つまみは下端に付く")
    }

    func testThumbHasAGrabbableMinimumHeightEvenForHugeDocuments() {
        let t = G.thumb(visible: 0..<30, totalRows: 10_000_000, height: 400, share: 0.25)
        XCTAssertEqual(t.height, G.minimumThumbHeight)
        XCTAssertGreaterThan(G.minimumThumbHeight, G.minimumViewportHeight, "つかめる大きさは、描くだけの最小より大きい")
    }

    func testThumbPositionAndTopRowAreInverses() {
        for first in [0, 1, 17, 40, 63, 80] {
            let visible = first..<(first + 20)
            let t = G.thumb(visible: visible, totalRows: 100, height: 1000, share: 0.25)
            let row = G.topRow(forThumbY: t.y, thumbHeight: t.height, totalRows: 100, visibleCount: 20, height: 1000)
            XCTAssertEqual(row, first, "つまみの位置から、元の先頭の行に戻る（\(first)）")
        }
    }

    func testTopRowClampsAtBothEnds() {
        XCTAssertEqual(G.topRow(forThumbY: -50, thumbHeight: 100, totalRows: 100, visibleCount: 20, height: 1000), 0)
        XCTAssertEqual(G.topRow(forThumbY: 5000, thumbHeight: 100, totalRows: 100, visibleCount: 20, height: 1000), 80,
                       "一番下まで引いても、最後の画面の先頭（見える行数ぶん手前）で止まる")
        XCTAssertEqual(G.topRow(forThumbY: 10, thumbHeight: 100, totalRows: 0, visibleCount: 0, height: 1000), 0)
    }

    func testDraggingTheThumbScrollsProportionallyAndDoesNotAlignABand() {
        let m = map()                       // 帯: 10〜13 行（100〜140pt）と 60 行（600〜610pt）
        m.visible = 0..<20                  // 見えている範囲が、帯の上にかぶる
        var tops: [Int] = []
        var aligned: [Range<Int>] = [], jumped: [Int] = []
        m.onScrollTop = { tops.append($0) }
        m.onAlign = { rows, _ in aligned.append(rows) }
        m.onJump = { jumped.append($0) }
        let thumb = try! XCTUnwrap(m.thumbForTesting)
        // つまみの真ん中をつかんで、下へ 400pt 引く
        let grab = thumb.y + thumb.height / 2
        m.dragThumbForTesting(grabY: grab, toY: grab + 400)
        XCTAssertEqual(tops.count, 1)
        XCTAssertGreaterThan(tops[0], 30, "400pt（地図の 4 割）引けば、全体の 4 割ほど先へ")
        XCTAssertLessThan(tops[0], 50)
        XCTAssertTrue(aligned.isEmpty && jumped.isEmpty, "つまみのドラッグは、帯への移動（違いに合わせる・ジャンプ）にならない")
    }

    func testWithoutOnScrollTopTheThumbFallsBackToJump() {
        let m = map()
        m.visible = 0..<20
        var jumped: [Int] = []
        m.onJump = { jumped.append($0) }
        let thumb = try! XCTUnwrap(m.thumbForTesting)
        m.dragThumbForTesting(grabY: thumb.y + 1, toY: thumb.y + 301)
        XCTAssertEqual(jumped.count, 1)
    }

    // MARK: - つまみを押した判定（余裕の幅・帯より先）

    func testPressInsideTheSlopGrabsTheThumbAndOutsideDoesNot() {
        let m = map()                       // 帯: 10〜13 行（100〜140pt）と 60 行（600〜610pt）、高さ 1000pt・100 行
        m.visible = 0..<20
        let thumb = try! XCTUnwrap(m.thumbForTesting)
        var aligned: [Range<Int>] = [], jumped: [Int] = []
        m.onAlign = { rows, _ in aligned.append(rows) }
        m.onJump = { jumped.append($0) }
        let slop = DiffMapView.thumbSlop
        // 上端の 4pt 手前と、下端の 4pt 先: つまみを握る
        XCTAssertTrue(m.pressForTesting(y: thumb.y - slop)); m.releaseForTesting()
        XCTAssertTrue(m.pressForTesting(y: thumb.y + thumb.height + slop)); m.releaseForTesting()
        XCTAssertTrue(aligned.isEmpty && jumped.isEmpty, "握ったときは、帯へも、ジャンプへも行かない")
        // 4pt を超えた所（下端の 5pt 先）: つまみではない → ジャンプか帯
        XCTAssertFalse(m.pressForTesting(y: thumb.y + thumb.height + slop + 1)); m.releaseForTesting()
        XCTAssertEqual(aligned.count + jumped.count, 1, "つまみの外は、これまでどおり、帯に合わせる／その位置へ移る")
    }

    func testThumbWinsOverABandItOverlaps() {
        let m = map()
        m.visible = 8..<28                  // つまみが、帯（10〜13 行 = 100〜140pt）の上にかぶる
        let thumb = try! XCTUnwrap(m.thumbForTesting)
        XCTAssertLessThan(thumb.y, 140); XCTAssertGreaterThan(thumb.y + thumb.height, 100)
        var aligned: [Range<Int>] = []
        m.onAlign = { rows, _ in aligned.append(rows) }
        let y = max(thumb.y, 100) + 5       // つまみの中で、帯の中でもある高さ
        XCTAssertNotNil(m.span(atY: y), "この高さは、帯の中")
        XCTAssertTrue(m.pressForTesting(y: y), "つまみが先")
        XCTAssertTrue(m.isHoldingThumbForTesting)
        XCTAssertTrue(aligned.isEmpty, "帯への合わせ（onAlign）は、呼ばれない")
        m.releaseForTesting()
        XCTAssertFalse(m.isHoldingThumbForTesting)
    }

    func testPressWithoutAVisibleRangeFallsBackToTheOldBehaviour() {
        let m = map()                       // visible を決めていない（開いた直後で、まだ読めていない）
        XCTAssertNil(m.thumbForTesting)
        var jumped: [Int] = []
        m.onJump = { jumped.append($0) }
        XCTAssertFalse(m.pressForTesting(y: 300))
        XCTAssertEqual(jumped.count, 1)
    }
}
