import XCTest
import MrDiffCore
@testable import MrkDiffApp

final class HunkEdgesTests: XCTestCase {
    func test_塊の最初の行に上の線_最後の行に下の線() {
        let e = HunkEdges.edges(kinds: [.equal, .changed, .changed, .equal])
        XCTAssertEqual(e.map(\.top), [false, true, false, false])
        XCTAssertEqual(e.map(\.bottom), [false, false, true, false])
    }

    func test_1行だけの塊は上下とも引く() {
        let e = HunkEdges.edges(kinds: [.added])
        XCTAssertTrue(e[0].top && e[0].bottom)
    }

    func test_種類が変わる所で線を分ける() {
        let e = HunkEdges.edges(kinds: [.removed, .added])
        XCTAssertEqual(e.map(\.bottom), [true, true])
        XCTAssertEqual(e.map(\.top), [true, true])
    }

    func test_同じ行は線なし() {
        XCTAssertEqual(HunkEdges.edges(kinds: [.equal, .equal]).filter { $0.top || $0.bottom }.count, 0)
        XCTAssertTrue(HunkEdges.edges(kinds: []).isEmpty)
    }
}

@MainActor
final class HunkEdgesDisabledTests: XCTestCase {
    /// 上下の色の線は引かない（全画面が通る `draw` で止める）。何も塗られないことを、画像で確かめる。
    func testDrawPaintsNothingWhileDisabled() throws {
        XCTAssertFalse(HunkEdges.isEnabled)
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 20, pixelsHigh: 20, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        HunkEdges.draw(in: NSRect(x: 0, y: 0, width: 20, height: 20), kind: .removed, top: true, bottom: true)
        NSGraphicsContext.restoreGraphicsState()
        for y in 0..<20 { for x in 0..<20 {
            XCTAssertEqual(rep.colorAt(x: x, y: y)?.alphaComponent ?? 1, 0, accuracy: 0.001, "(\(x),\(y)) に線が塗られている")
        } }
    }
}
