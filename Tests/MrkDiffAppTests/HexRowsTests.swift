import XCTest
import MrDiffCore
@testable import MrkDiffApp

/// 「どの行のどのバイトに色を付けるか」を縛る。比較そのものは公開コアのテストが持つ。
final class HexRowsTests: XCTestCase {

    private func rows(_ a: [UInt8], _ b: [UInt8]) -> HexRows {
        let da = Data(a), db = Data(b)
        return HexRows(a: da, b: db, result: BinaryDiff.compare(da, db))
    }

    func testRowCountRoundsUp() {
        XCTAssertEqual(rows([], []).rowCount, 0)
        XCTAssertEqual(rows([1], [1]).rowCount, 1)
        XCTAssertEqual(rows(Array(repeating: 0, count: 16), Array(repeating: 0, count: 16)).rowCount, 1)
        XCTAssertEqual(rows(Array(repeating: 0, count: 17), []).rowCount, 2)
    }

    func testDifferingByteIsMarkedOnBothSides() {
        var b = Array(repeating: UInt8(0), count: 32)
        b[20] = 0xFF
        let r = rows(Array(repeating: 0, count: 32), b)
        let row1 = r.row(1)
        XCTAssertEqual(row1.offset, 16)
        XCTAssertTrue(row1.a[4].differs)
        XCTAssertTrue(row1.b[4].differs)
        XCTAssertEqual(row1.b[4].value, 0xFF)
        XCTAssertFalse(row1.a[3].differs)
        XCTAssertFalse(r.row(0).hasDifference)
        XCTAssertTrue(row1.hasDifference)
    }

    /// 短いほうを越えた分は、無い側が nil、両側とも「違う」。
    func testTailBeyondShorterFile() {
        let r = rows(Array(repeating: 1, count: 20), Array(repeating: 1, count: 16))
        let row1 = r.row(1)
        XCTAssertEqual(row1.a[0].value, 1)
        XCTAssertNil(row1.b[0].value)
        XCTAssertTrue(row1.a[0].differs)
        XCTAssertTrue(row1.b[0].differs)
        // 20 バイト目以降はどちらにも無い ＝ 違いでもない
        XCTAssertNil(row1.a[5].value)
        XCTAssertFalse(row1.a[5].differs)
    }

    /// regions の境界で二分探索が外れないこと。
    func testIsDifferentAtRegionEdges() {
        var b = Array(repeating: UInt8(0), count: 100)
        for i in 10..<13 { b[i] = 9 }   // [10, 13)
        for i in 50..<51 { b[i] = 9 }   // [50, 51)
        let r = rows(Array(repeating: 0, count: 100), b)
        XCTAssertFalse(r.isDifferent(offset: 9))
        XCTAssertTrue(r.isDifferent(offset: 10))
        XCTAssertTrue(r.isDifferent(offset: 12))
        XCTAssertFalse(r.isDifferent(offset: 13))
        XCTAssertTrue(r.isDifferent(offset: 50))
        XCTAssertFalse(r.isDifferent(offset: 51))
        XCTAssertFalse(r.isDifferent(offset: 99))
    }

    /// 箇所の一覧は regions ＋ 余り。次へ／前へは回り込まない。
    func testSpotsAndNavigation() {
        var b = Array(repeating: UInt8(0), count: 40)
        b[3] = 1
        b[30] = 1
        let r = rows(Array(repeating: 0, count: 48), b)   // A が 8 バイト長い
        let spots = r.spots
        XCTAssertEqual(spots.map(\.offset), [3, 30, 40])
        XCTAssertEqual(spots.last?.kind, .onlyA)
        XCTAssertEqual(spots.last?.length, 8)

        XCTAssertEqual(r.spot(after: -1)?.offset, 3)
        XCTAssertEqual(r.spot(after: 3)?.offset, 30)
        XCTAssertEqual(r.spot(after: 40), nil)
        XCTAssertEqual(r.spot(before: 30)?.offset, 3)
        XCTAssertEqual(r.spot(before: 3), nil)
    }
}

extension HexRowsTests {
    /// 1 行のバイト数を変えても、違いの判定は変わらない（行の切り方だけ）。
    func testBytesPerRowOnlyChangesRowShape() {
        var b = Array(repeating: UInt8(0), count: 64)
        b[40] = 1
        let da = Data(Array(repeating: UInt8(0), count: 64)), db = Data(b)
        let r16 = HexRows(a: da, b: db, result: BinaryDiff.compare(da, db))
        let r8 = r16.with(bytesPerRow: 8)
        XCTAssertEqual(r16.rowCount, 4)
        XCTAssertEqual(r8.rowCount, 8)
        XCTAssertEqual(r16.rowIndex(forOffset: 40), 2)
        XCTAssertEqual(r8.rowIndex(forOffset: 40), 5)
        XCTAssertTrue(r8.row(5).b[0].differs)
        XCTAssertEqual(r8.spots, r16.spots)
    }

    /// すべて 0 だと block ごとの memcmp が毎回「同じ」で抜ける最速経路しか通らないので、
    /// 決定的な擬似ランダムで埋める（実データの再現に近づける）。
    private func pseudoRandom(_ size: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: size)
        for i in 0..<size { out[i] = UInt8(truncatingIfNeeded: i &* 2_654_435_761) }
        return out
    }

    /// 大容量（数十 MB）で、散らばった数か所だけ違うケース ── 動画の再エンコードのような
    /// 実データに近い形。`row()` / `isDifferent()` は**見ている場所だけ**を見る設計
    /// （HexRows の注記）なので、離れた場所を直接呼んでも遅くも間違ってもならないはず。
    func testLargeBufferStaysCorrectAndFast() throws {
        let size = 32 << 20   // 32 MiB
        var bytes = pseudoRandom(size)
        let diffOffsets = [0, size / 4, size / 2, size - size / 4, size - 1]
        var b = bytes
        for off in diffOffsets { b[off] = b[off] &+ 1 }

        let da = Data(bytes), db = Data(b)
        let result = BinaryDiff.compare(da, db)
        XCTAssertEqual(result.regions.count, diffOffsets.count)

        let r = HexRows(a: da, b: db, result: result)
        XCTAssertEqual(r.rowCount, (size + r.bytesPerRow - 1) / r.bytesPerRow)

        for off in diffOffsets {
            XCTAssertTrue(r.row(r.rowIndex(forOffset: off)).hasDifference, "offset \(off) に差が出ていない")
        }
        XCTAssertFalse(r.row(r.rowIndex(forOffset: size / 8)).hasDifference)

        // 末尾の 1 行を組む・末尾の判定をする ── 先頭から舐める作りだったら、
        // この 1 回だけで数十 MB 分の時間を食う。
        let start = Date()
        _ = r.row(r.rowCount - 1)
        _ = r.isDifferent(offset: size - 1)
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.1)
        bytes.removeAll()  // 使い終わったら早めに解放（32 MiB を 3 本抱えたままにしない）
    }

    /// 差分が細かく散らばって region が何千個にもなるケース。`isDifferent` の二分探索が
    /// region の数に強いこと、`spots` が漏れなく拾えることを確かめる。
    func testManyScatteredRegionsStayCorrect() {
        let size = 4 << 20   // 4 MiB
        let step = 4096
        let bytes = pseudoRandom(size)
        var b = bytes
        var offsets: [Int] = []
        var off = 0
        while off < size {
            b[off] = b[off] &+ 1
            offsets.append(off)
            off += step
        }

        let da = Data(bytes), db = Data(b)
        let result = BinaryDiff.compare(da, db)
        XCTAssertEqual(result.regions.count, offsets.count)

        let r = HexRows(a: da, b: db, result: result)
        for off in offsets {
            XCTAssertTrue(r.isDifferent(offset: off))
            if off + 1 < size { XCTAssertFalse(r.isDifferent(offset: off + 1)) }
        }
        XCTAssertEqual(r.spots.count, offsets.count)
        XCTAssertEqual(r.spots.map(\.offset), offsets)
    }
}
