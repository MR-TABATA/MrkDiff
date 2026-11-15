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
