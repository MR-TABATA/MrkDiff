import XCTest
@testable import MrkDiffApp

final class StatusInfoTests: XCTestCase {
    func testLFCRLFAndMixed() {
        XCTAssertEqual(StatusInfo.describe(Data("a\nb\n".utf8)), "UTF-8 · LF")
        XCTAssertEqual(StatusInfo.describe(Data("a\r\nb\r\n".utf8)), "UTF-8 · CRLF")
        XCTAssertEqual(StatusInfo.describe(Data("a\rb\r".utf8)), "UTF-8 · CR")
        XCTAssertTrue(StatusInfo.describe(Data("a\r\nb\n".utf8)).hasSuffix(S.t("改行が混在", "mixed line endings")))
        XCTAssertTrue(StatusInfo.describe(Data("abc".utf8)).hasSuffix(S.t("改行なし", "no line breaks")))
    }

    func testBOMAndUTF16AndInvalid() {
        XCTAssertTrue(StatusInfo.describe(Data([0xEF, 0xBB, 0xBF] + Array("a\n".utf8))).hasPrefix("UTF-8 (BOM)"))
        XCTAssertEqual(StatusInfo.describe(Data([0xFF, 0xFE, 0x61, 0x00])), "UTF-16")
        XCTAssertTrue(StatusInfo.describe(Data([0x61, 0xFF, 0xFE, 0x62, 0x0A])).hasPrefix("UTF-8 以外？"), "読み違えを隠さない")
    }

    func testAProbeCutInTheMiddleOfACharacterIsNotInvalid() {
        let text = String(repeating: "あ", count: 10)           // 3 バイトの文字
        let data = Data(text.utf8)
        XCTAssertTrue(StatusInfo.describe(data, probe: 4).hasPrefix("UTF-8 "), "4 バイトで切ると 2 文字目の途中")
    }

    func testCombine() {
        XCTAssertEqual(StatusInfo.combine(left: "UTF-8 · LF", right: "UTF-8 · LF"), "UTF-8 · LF")
        XCTAssertTrue(StatusInfo.combine(left: "UTF-8 · LF", right: "UTF-8 · CRLF").contains("CRLF"))
    }

    func testBreadcrumbFromHomeAndTruncation() {
        let home = URL(fileURLWithPath: "/Users/x")
        let url = URL(fileURLWithPath: "/Users/x/Git/proj/Sources/App/left.txt")
        let full = StatusInfo.breadcrumb(for: url, home: home, keep: 10)
        XCTAssertEqual(full.map(\.title), ["~", "Git", "proj", "Sources", "App", "left.txt"])
        XCTAssertEqual(full.last?.url.path, "/Users/x/Git/proj/Sources/App/left.txt")
        let short = StatusInfo.breadcrumb(for: url, home: home, keep: 3)
        XCTAssertEqual(short.map(\.title), ["…", "Sources", "App", "left.txt"])
        XCTAssertEqual(short.first?.url.path, "/Users/x/Git/proj", "… は、省いた側の一番近い階層")
    }

    func testBreadcrumbOutsideHomeStartsFromTheRoot() {
        let url = URL(fileURLWithPath: "/Volumes/Data/a/b.txt")
        XCTAssertEqual(StatusInfo.breadcrumb(for: url, home: URL(fileURLWithPath: "/Users/x"), keep: 10).map(\.title),
                       ["Volumes", "Data", "a", "b.txt"])
    }

    func testHomePrefixLookalikeIsNotHome() {
        // /Users/xavier は、/Users/x の下ではない。
        let url = URL(fileURLWithPath: "/Users/xavier/f.txt")
        XCTAssertEqual(StatusInfo.breadcrumb(for: url, home: URL(fileURLWithPath: "/Users/x"), keep: 10).first?.title, "Users")
    }

    func testPreviewIsBinaryFollowsTheDataNotTheCurrentPane() {
        XCTAssertFalse(StatusInfo.previewIsBinary(Data("text\n".utf8), Data("more\n".utf8)))
        XCTAssertFalse(StatusInfo.previewIsBinary(Data("text\n".utf8), Data()), "最初の版の「前」は空。テキスト扱い")
        XCTAssertTrue(StatusInfo.previewIsBinary(Data([0x00, 0x01, 0x02]), Data("text".utf8)))
        XCTAssertTrue(StatusInfo.previewIsBinary(Data("text".utf8), Data([0x89, 0x50, 0x00])))
    }

    func testLongJapaneseTextIsNeverTreatedAsBinary() {
        // 8KB を超える日本語のテキストは、8192 バイトの切れ目が文字の途中でも、テキスト（16 進にしない）。
        for lead in 0..<6 {
            let d = Data((String(repeating: "x", count: lead) + String(repeating: "保存・未保存の印", count: 800)).utf8)
            XCTAssertFalse(StatusInfo.previewIsBinary(d, d), "lead=\(lead)")
        }
    }
}
