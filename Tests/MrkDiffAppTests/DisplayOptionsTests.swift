import XCTest
@testable import MrkDiffApp

/// 表示オプション（空白無視・不可視文字表示・拡張子の強制テキスト扱い）。
/// 空白無視そのもの（診断のハッシュ）は MrDiffCore 側のテストが持つ。ここは
/// GUI 側の2つ ── 見た目の置き換えと、拡張子の集合への変換 ── だけを縛る。
@MainActor
final class DisplayOptionsTests: XCTestCase {

    // MARK: - 不可視文字表示

    func testDisplayTextKeepsTabExpansionWhenOff() {
        Settings.showInvisibles = false
        XCTAssertEqual(TextTable.displayText("a\tb"), "a    b")
    }

    /// タブの埋め草（開いた分の3文字）もスペースとして扱い、`·` になる ── 埋め草だけ
    /// 生のスペースに見えると、そこも「隠れた空白」だと分からなくなる。
    func testDisplayTextMarksTabAndSpaceWhenOn() {
        Settings.showInvisibles = true
        XCTAssertEqual(TextTable.displayText("a\tb"), "a→···b")
        XCTAssertEqual(TextTable.displayText("a b"), "a·b")
        Settings.showInvisibles = false
    }

    /// 幅を変えない ── 呼び出し側（`line(_:ranges:)`）はこの後にハイライトの
    /// 位置を Character 単位で乗せるので、置き換えで長さがずれると崩れる。
    func testDisplayTextNeverChangesLength() {
        Settings.showInvisibles = true
        XCTAssertEqual(TextTable.displayText("a\tb").count, "a    b".count)
        Settings.showInvisibles = false
    }

    // MARK: - 拡張子の強制テキスト扱い

    func testParseExtensionsSplitsOnCommaAndSpace() {
        XCTAssertEqual(Settings.parseExtensions("log, dat  bin"), ["log", "dat", "bin"])
    }

    func testParseExtensionsDropsLeadingDotAndLowercases() {
        XCTAssertEqual(Settings.parseExtensions(".LOG, .Dat"), ["log", "dat"])
    }

    func testParseExtensionsIgnoresEmptyPieces() {
        XCTAssertEqual(Settings.parseExtensions(" , ,log,, "), ["log"])
    }

    func testParseExtensionsOfEmptyStringIsEmpty() {
        XCTAssertEqual(Settings.parseExtensions(""), [])
    }
}
