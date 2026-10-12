import XCTest
@testable import MrkDiffApp

/// テキストの並べ方（左右・1 列・自動）の決め方。
final class TextLayoutTests: XCTestCase {

    func testFixedLayoutsIgnoreTheWidth() {
        XCTAssertFalse(TextLayout.sideBySide.isUnified(width: 300, current: true))
        XCTAssertTrue(TextLayout.unified.isUnified(width: 3000, current: false))
    }

    func testAutomaticGoesToOneColumnBelowTheBreakpoint() {
        let b = TextLayout.breakpoint
        XCTAssertTrue(TextLayout.automatic.isUnified(width: b - 1, current: false))
        XCTAssertFalse(TextLayout.automatic.isUnified(width: b, current: false))
        XCTAssertFalse(TextLayout.automatic.isUnified(width: b + 500, current: false))
    }

    func testAutomaticDoesNotFlipBackAndForthAtTheEdge() {
        let b = TextLayout.breakpoint, h = TextLayout.hysteresis
        // 1 列のとき: 境目を少し越えただけでは戻さない（余裕の分まで広がって、はじめて左右へ）。
        XCTAssertTrue(TextLayout.automatic.isUnified(width: b + 1, current: true))
        XCTAssertTrue(TextLayout.automatic.isUnified(width: b + h - 1, current: true))
        XCTAssertFalse(TextLayout.automatic.isUnified(width: b + h, current: true))
        // 左右のとき: 境目を割ったらすぐ 1 列。
        XCTAssertTrue(TextLayout.automatic.isUnified(width: b - 1, current: false))
    }

    func testAutomaticKeepsTheCurrentLayoutUntilTheTableHasAWidth() {
        XCTAssertFalse(TextLayout.automatic.isUnified(width: 0, current: false))
        XCTAssertTrue(TextLayout.automatic.isUnified(width: 0, current: true))
    }

    func testStoredValueWinsAndTheOldCheckboxIsInheritedOnlyWhenThereIsNone() {
        XCTAssertEqual(TextLayout.stored(raw: "automatic", legacyUnified: true), .automatic)
        XCTAssertEqual(TextLayout.stored(raw: "sideBySide", legacyUnified: true), .sideBySide)
        XCTAssertEqual(TextLayout.stored(raw: nil, legacyUnified: true), .unified)     // 旧設定「1 列で表示」を引き継ぐ
        XCTAssertEqual(TextLayout.stored(raw: nil, legacyUnified: false), .sideBySide) // 既定
        XCTAssertEqual(TextLayout.stored(raw: "nonsense", legacyUnified: true), .unified)
    }
}
