import XCTest
import MrDiffCore
@testable import MrkDiffApp

/// 「JSON 正規化を GUI に繋ぐ」── hunk（行 diff の塊）に、パス単位の構造差分
/// （`compareStructured`）からラベルを付ける部分。パスの探し方そのもの
/// （キーの並び替えを無視する等）は公開コアのテストが持つ。ここは行 diff の hunk と
/// 突き合わせる部分だけを縛る。
final class StructuredHunkLabelsTests: XCTestCase {

    /// 実際のパイプライン（parse → prettyPrintWithPaths → compareText → compareStructured）
    /// をそのまま通す。`MainWindowController.load` がやることと同じ順番。
    private func labels(_ jsonA: String, _ jsonB: String) -> (labels: [String?], hunkCount: Int) {
        let va = parseStructured(Data(jsonA.utf8))!.0
        let vb = parseStructured(Data(jsonB.utf8))!.0
        let pa = prettyPrintWithPaths(va), pb = prettyPrintWithPaths(vb)
        let textRows = TextRows(diff: compareText(TextSource(text: pa.text), TextSource(text: pb.text)))
        let changesByPath = Dictionary(compareStructured(va, vb).changes.map { ($0.path, $0) },
                                       uniquingKeysWith: { a, _ in a })
        let out = textRows.hunks.map {
            structuredHunkLabel(hunk: $0, rows: textRows.rows,
                                linePathsA: pa.linePaths, linePathsB: pb.linePaths,
                                changesByPath: changesByPath)
        }
        return (out, textRows.hunks.count)
    }

    func testChangedScalarInsideNestedObject() {
        let (out, count) = labels(#"{"user":{"name":"Alice","age":30},"active":true}"#,
                                  #"{"user":{"name":"Bob","age":30},"active":true}"#)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(out, [#"~ user.name: "Alice" → "Bob""#])
    }

    func testAddedKey() {
        let (out, count) = labels(#"{"a":1}"#, #"{"a":1,"b":2}"#)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(out, ["+ b: 2"])
    }

    func testRemovedKey() {
        let (out, count) = labels(#"{"a":1,"b":2}"#, #"{"a":1}"#)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(out, ["− b: 2"])
    }

    /// キーの並びだけ違う 2 本は、正規化テキストが同じになって hunk 自体が無い
    /// （`prettyPrint` が並びを揃えるので、行 diff にも `StructuredDiff` にも出ない）。
    func testKeyOrderProducesNoHunks() {
        let (out, count) = labels(#"{"a":1,"b":2}"#, #"{"b":2,"a":1}"#)
        XCTAssertEqual(count, 0)
        XCTAssertTrue(out.isEmpty)
    }

    /// hunk の行がどのパスにも対応しない（ここでは呼び出し側が空の対応表を渡す）ときは、
    /// 呼び出し側（`TextTable.spotTitles`）が既定のラベルへ戻れるよう nil を返す。
    func testNoMatchingPathReturnsNil() {
        let va = parseStructured(Data(#"{"a":1}"#.utf8))!.0
        let vb = parseStructured(Data(#"{"a":2}"#.utf8))!.0
        let pa = prettyPrintWithPaths(va), pb = prettyPrintWithPaths(vb)
        let textRows = TextRows(diff: compareText(TextSource(text: pa.text), TextSource(text: pb.text)))
        XCTAssertEqual(textRows.hunks.count, 1)
        let label = structuredHunkLabel(hunk: textRows.hunks[0], rows: textRows.rows,
                                        linePathsA: pa.linePaths, linePathsB: pb.linePaths,
                                        changesByPath: [:])
        XCTAssertNil(label)
    }

    // MARK: - TextTable.spotTitles が structuredLabels を使う

    @MainActor
    func testSpotTitlesPrefersStructuredLabelWhenPresent() {
        let (_, count) = labels(#"{"a":1}"#, #"{"a":2}"#)
        XCTAssertEqual(count, 1)
        let va = parseStructured(Data(#"{"a":1}"#.utf8))!.0
        let vb = parseStructured(Data(#"{"a":2}"#.utf8))!.0
        let textRows = TextRows(diff: compareText(TextSource(text: prettyPrint(va)), TextSource(text: prettyPrint(vb))))
        let table = TextTable(rows: textRows)
        table.structuredLabels = ["~ a: 1 → 2"]
        XCTAssertEqual(table.spotTitles, ["~ a: 1 → 2"])
    }

    @MainActor
    func testSpotTitlesFallsBackWhenLabelIsNil() {
        let va = parseStructured(Data(#"{"a":1}"#.utf8))!.0
        let vb = parseStructured(Data(#"{"a":2}"#.utf8))!.0
        let textRows = TextRows(diff: compareText(TextSource(text: prettyPrint(va)), TextSource(text: prettyPrint(vb))))
        let table = TextTable(rows: textRows)
        table.structuredLabels = [nil]
        XCTAssertFalse(table.spotTitles[0].isEmpty)
        XCTAssertFalse(table.spotTitles[0].hasPrefix("~"))
    }
}
