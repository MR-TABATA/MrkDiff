import XCTest
@testable import MrkDiffApp

/// 閉じた比較を、新しい順に 1 つずつ戻す積み方。
final class ClosedComparisonsTests: XCTestCase {

    private func entry(_ a: String, _ b: String) -> ClosedComparisons.Entry {
        .init(a: URL(fileURLWithPath: a), b: URL(fileURLWithPath: b))
    }
    private let always: (URL) -> Bool = { _ in true }

    func testPopsNewestFirst() {
        var c = ClosedComparisons()
        c.push(entry("/a1", "/b1"))
        c.push(entry("/a2", "/b2"))
        XCTAssertEqual(c.pop(exists: always), entry("/a2", "/b2"))
        XCTAssertEqual(c.pop(exists: always), entry("/a1", "/b1"))
        XCTAssertNil(c.pop(exists: always))
        XCTAssertTrue(c.isEmpty)
    }

    func testPushingTheSamePairAgainMovesItToTheTopWithoutDuplicating() {
        var c = ClosedComparisons()
        c.push(entry("/a1", "/b1"))
        c.push(entry("/a2", "/b2"))
        c.push(entry("/a1", "/b1"))
        XCTAssertEqual(c.stack.count, 2)
        XCTAssertEqual(c.pop(exists: always), entry("/a1", "/b1"))
    }

    func testTheSamePairInTheOtherOrderIsADifferentComparison() {
        var c = ClosedComparisons()
        c.push(entry("/a", "/b"))
        c.push(entry("/b", "/a"))
        XCTAssertEqual(c.stack.count, 2)
    }

    func testKeepsOnlyTheMostRecentLimit() {
        var c = ClosedComparisons()
        for i in 0..<(ClosedComparisons.limit + 5) { c.push(entry("/a\(i)", "/b\(i)")) }
        XCTAssertEqual(c.stack.count, ClosedComparisons.limit)
        XCTAssertEqual(c.stack.first, entry("/a5", "/b5"))     // いちばん古い 5 件が落ちる
        XCTAssertEqual(c.stack.last, entry("/a\(ClosedComparisons.limit + 4)", "/b\(ClosedComparisons.limit + 4)"))
    }

    func testSkipsPairsWhoseFilesAreGoneAndReachesTheNextOne() {
        var c = ClosedComparisons()
        c.push(entry("/ok-a", "/ok-b"))
        c.push(entry("/gone-a", "/gone-b"))
        let exists: (URL) -> Bool = { !$0.path.hasPrefix("/gone") }
        XCTAssertEqual(c.pop(exists: exists), entry("/ok-a", "/ok-b"))   // 戻せない組で止まらない
        XCTAssertTrue(c.isEmpty)
    }

    func testOneMissingSideIsEnoughToSkip() {
        var c = ClosedComparisons()
        c.push(entry("/a", "/gone-b"))
        XCTAssertNil(c.pop(exists: { !$0.path.hasPrefix("/gone") }))
    }
}
