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

    // MARK: - キー列・見出し

    func test_キー列で突き合わせると_並べ替えられていても同じ行は同じ() {
        let l = parse("id,v\n1,a\n2,b\n3,c\n")
        let r = parse("id,v\n3,c\n1,a\n2,b\n")
        XCTAssertFalse(TableRows(left: l, right: r).isIdentical, "行の順で比べると違う")
        XCTAssertTrue(TableRows(left: l, right: r, key: 0).isIdentical, "キーで比べれば同じ")
    }

    func test_キー列で_変わったセルと追加_削除が分かる() {
        let l = parse("id,v\n1,a\n2,b\n3,c\n")
        let r = parse("id,v\n3,c\n9,new\n1,X\n")
        let t = TableRows(left: l, right: r, key: 0)
        XCTAssertEqual(t.removed, 1)                       // 2 が右に無い
        XCTAssertEqual(t.added, 1)                         // 9 が左に無い
        XCTAssertEqual(t.changed, 1)                       // 1 の v が変わった
        let one = t.rows.first { $0.left?.first == "1" }!
        XCTAssertEqual(one.changedCells, [1])
        XCTAssertEqual(one.right, ["1", "X"])
        XCTAssertEqual(t.rows.first { $0.kind == .removed }?.left, ["2", "b"])
        XCTAssertEqual(t.rows.first { $0.kind == .added }?.right, ["9", "new"])
    }

    func test_キー列で_右にだけある行は_右で直前の組の後ろに置く() {
        let l = parse("id\n1\n2\n")
        let r = parse("id\n1\nX\n2\n")
        let t = TableRows(left: l, right: r, key: 0)
        XCTAssertEqual(t.rows.map(\.kind), [.equal, .equal, .added, .equal])
    }

    func test_キーが重複したら_現れた順に組にする() {
        let l = parse("k,v\na,1\na,2\n")
        let r = parse("k,v\na,1\na,2\n")
        XCTAssertTrue(TableRows(left: l, right: r, key: 0).isIdentical)
        let r2 = parse("k,v\na,1\n")
        XCTAssertEqual(TableRows(left: l, right: r2, key: 0).removed, 1)
    }

    func test_キー列がセルの外でも落ちない() {
        let t = TableRows(left: parse("a\n"), right: parse("a\nb\n"), key: 5)
        XCTAssertFalse(t.rows.isEmpty)
    }

    func test_見出しで列を合わせる_順番違い_足りない列_増えた列() {
        let l = parse("id,name,city\n1,A,T\n")
        let r = parse("city,id,extra\nT,1,Z\n")
        let aligned = CSV.alignColumns(left: l, right: r)
        XCTAssertEqual(aligned[0], ["id", "", "city", "extra"])
        XCTAssertEqual(aligned[1], ["1", "", "T", "Z"])
        // 合わせたあとは、id と city のセルが同じ列になる
        let t = TableRows(left: l, right: aligned, key: 0)
        XCTAssertEqual(t.rows.first { $0.left?.first == "1" }?.changedCells, [1, 3])
    }

    func test_見出しが無ければそのまま() {
        XCTAssertEqual(CSV.alignColumns(left: [], right: [["a"]]), [["a"]])
        XCTAssertEqual(CSV.alignColumns(left: [["a"]], right: []), [])
    }

    // MARK: - レビューの指摘の回帰

    func test_見出しより長い行でも落ちない_余分な空セルも足さない() {
        // 左の見出し a,b,c／右の見出し a,b／右の行 1,2, （3 セル）— 以前は、範囲外で落ちた。
        let aligned = CSV.alignColumns(left: parse("a,b,c\n"), right: parse("a,b\n1,2,\n"))
        XCTAssertEqual(aligned[0], ["a", "b"])
        XCTAssertEqual(aligned[1], ["1", "2", "", ""], "見出しにない 3 つ目のセルは、見出しの外の列へ回す")
        // 見出しに無い列と、見出しより長い行の組み合わせ
        let x = CSV.alignColumns(left: parse("a\n"), right: parse("z,a\n1,2,3,4\n"))
        XCTAssertEqual(x[1].count, 4)
    }

    func test_整列で_短い行に空セルを足して偽の違いにしない() {
        let left = parse("a,b,c\n1,2,3\n")
        let right = CSV.alignColumns(left: left, right: parse("c,a,b\n3,1,2\n"))
        XCTAssertTrue(TableRows(left: left, right: right, key: 0).isIdentical)
        // 右の行が短いだけなら、足りない分は、そのまま足りない（空セルを足さない）
        let short = CSV.alignColumns(left: parse("a,b,c\n"), right: parse("c,a\n3,1\n"))
        XCTAssertEqual(short[1], ["1", "", "3"])
    }

    func test_UTF8でなければ表にしない() {
        XCTAssertTrue(CSV.isValidUTF8(Data("日本語,1\n".utf8)))
        XCTAssertFalse(CSV.isValidUTF8(Data([0x82, 0xA0, 0x2C, 0x31])), "Shift_JIS の「あ」")
        XCTAssertFalse(CSV.isValidUTF8(Data([0xFF, 0xFE, 0x41, 0x00])), "UTF-16")
    }
}

/// MCR の枝全体レビュー（2026-11-16）の指摘への回帰。
final class CSVFingerprintTests: XCTestCase {
    /// セルの区切りに使う 0x1F が、セルの中身にも入る行は、違う行として扱う（以前は、同じ指紋になり、差分が消えた）。
    func test_区切りと同じバイトを含むセルでも_違う行は違う() {
        let left = [["a\u{1F}", "b"]], right = [["a", "\u{1F}b"]]
        XCTAssertFalse(TableRows(left: left, right: right).isIdentical, "バイト列も列数も同じでも、セルの境が違えば、違う行")
    }

    func test_末尾に改行の無い最後の行も_読む() {
        XCTAssertEqual(CSV.parse(Data("a,b\nc,d".utf8), delimiter: UInt8(ascii: ",")), [["a", "b"], ["c", "d"]])
        XCTAssertEqual(CSV.parse(Data("a,\"".utf8), delimiter: UInt8(ascii: ",")), [["a", ""]], "閉じない引用符で終わっても、落ちない")
    }

    func test_見出しの重複名は_順に1対1で対応する() {
        let aligned = CSV.alignColumns(left: [["a", "a", "b"], ["1", "2", "3"]], right: [["b", "a", "a"], ["3", "1", "2"]])
        XCTAssertEqual(aligned[1], ["1", "2", "3"], "同じ名前の列は、現れた順に対応する")
    }
}
