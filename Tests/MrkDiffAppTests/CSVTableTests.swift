import XCTest
import MrDiffCore
@testable import MrkDiffApp

final class CSVTableTests: XCTestCase {
    private func parse(_ s: String, _ d: Character = ",") -> [[String]] {
        CSV.parse(Data(s.utf8), delimiter: d.asciiValue!)
    }

    func test_基本() {
        XCTAssertEqual(parse("a,b\nc,d\n"), [["a", "b"], ["c", "d"]])
        XCTAssertEqual(parse("a,b\nc,d"), [["a", "b"], ["c", "d"]], "末尾の改行が無くても同じ")
        XCTAssertEqual(parse(""), [])
        XCTAssertEqual(parse("\n"), [[""]], "空の 1 行")
    }

    func test_引用符の中の区切り_改行_二重引用符() {
        XCTAssertEqual(parse("\"a,b\",c\n"), [["a,b", "c"]])
        XCTAssertEqual(parse("\"x\ny\",z\n"), [["x\ny", "z"]])
        XCTAssertEqual(parse("\"he said \"\"hi\"\"\",1\n"), [["he said \"hi\"", "1"]])
    }

    func test_引用符が欄の途中にあれば_ただの文字() {
        XCTAssertEqual(parse("a\"b,c\n"), [["a\"b", "c"]])
    }

    func test_改行はCRLFもCRも() {
        XCTAssertEqual(parse("a,b\r\nc,d\r\n"), [["a", "b"], ["c", "d"]])
        XCTAssertEqual(parse("a\rb\r"), [["a"], ["b"]])
    }

    func test_空の欄と末尾の区切り() {
        XCTAssertEqual(parse("a,,c\n,\n"), [["a", "", "c"], ["", ""]])
        XCTAssertEqual(parse("a,\n"), [["a", ""]])
    }

    func test_BOMは捨てる_TSVの区切り() {
        XCTAssertEqual(CSV.parse(Data([0xEF, 0xBB, 0xBF] + Array("a\tb\n".utf8)), delimiter: UInt8(ascii: "\t")), [["a", "b"]])
        XCTAssertEqual(CSV.delimiter(forExtension: "TSV"), UInt8(ascii: "\t"))
        XCTAssertEqual(CSV.delimiter(forExtension: "csv"), UInt8(ascii: ","))
        XCTAssertNil(CSV.delimiter(forExtension: "txt"))
    }

    func test_閉じていない引用符でも落ちない() {
        XCTAssertEqual(parse("\"abc,d\ne"), [["abc,d\ne"]])
    }

    // MARK: - 比較

    private func table(_ l: String, _ r: String) -> TableRows { TableRows(left: parse(l), right: parse(r)) }

    func test_同じなら違いなし() {
        let t = table("a,b\n1,2\n", "a,b\n1,2\n")
        XCTAssertTrue(t.isIdentical)
        XCTAssertEqual(t.rowCount, 2)
    }

    func test_変わったセルだけが印になる() {
        let t = table("a,b,c\n1,2,3\n", "a,b,c\n1,X,3\n")
        XCTAssertEqual(t.hunks, [.init(row: 1, count: 1, kind: .changed)])
        XCTAssertEqual(t.rows[1].changedCells, [1])
        XCTAssertEqual(t.changed, 1)
    }

    func test_追加行と削除行は片側が空() {
        let t = table("a\nb\nc\n", "a\nc\nd\n")
        let kinds = t.rows.map(\.kind)
        XCTAssertTrue(kinds.contains(.removed) && kinds.contains(.added))
        let removed = t.rows.first { $0.kind == .removed }!
        XCTAssertNil(removed.right)
        XCTAssertEqual(removed.left, ["b"])
        XCTAssertEqual(t.removed, 1)
        XCTAssertEqual(t.added, 1)
    }

    func test_セルの数が違う行は_足りない列も違いにする() {
        let t = table("a,b\n", "a,b,c\n")
        XCTAssertEqual(t.rows[0].kind, .changed)
        XCTAssertEqual(t.rows[0].changedCells, [2])
        XCTAssertEqual(t.columnCount, 3)
    }

    func test_欄の境を区別する() {
        XCTAssertFalse(table("ab,c\n", "a,bc\n").isIdentical)
        XCTAssertFalse(table("a,b\n", "a,b,\n").isIdentical)
    }

    func test_塊は連続した違いの行をまとめる() {
        let t = table("1\n2\n3\n4\n5\n", "1\nX\nY\n4\n5\n")
        XCTAssertEqual(t.hunks.count, 1)
        XCTAssertEqual(t.hunks[0].count, 2)
        XCTAssertEqual(t.rows.map(\.leftIndex).compactMap { $0 }.count, 5)
    }

    func test_引用符の有無だけの違いは同じ() {
        XCTAssertTrue(table("\"a\",b\n", "a,b\n").isIdentical)
    }
}
