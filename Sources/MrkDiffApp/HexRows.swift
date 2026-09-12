import Foundation
import MrDiffCore

/// Hex 表示の行。**A と B を同じ行に並べる**ので、同期スクロールという仕組みが要らない
/// ── 行 i は両方とも offset i×16 で、ずれようがない。
///
/// 判定は公開コア（`BinaryDiff.compare`）のもの。ここは「どの行のどのバイトに色を付けるか」
/// を答えるだけで、比較はしない。**同じ答えを CLI と GUI が出す**のは、判定が 1 か所にあるから。
public struct HexRows {

    /// 1 行に並べるバイト数。16 進ダンプの慣習は 16。設定で 8 / 32 にもできる。
    public let bytesPerRow: Int

    public let a: Data
    public let b: Data
    public let result: BinaryDiff.Result

    /// 1 バイトの表示単位。
    public struct Cell: Equatable {
        /// この側にバイトが無い（短いほうを越えた）なら nil。
        public let value: UInt8?
        /// 相手と違う（または相手側が無い）。
        public let differs: Bool
    }

    public struct Row: Equatable {
        public let offset: Int
        public let a: [Cell]
        public let b: [Cell]
        /// この行に違いが 1 つでもあるか。一覧やミニマップ用。
        public var hasDifference: Bool { a.contains { $0.differs } || b.contains { $0.differs } }
    }

    public init(a: Data, b: Data, result: BinaryDiff.Result, bytesPerRow: Int = 16) {
        self.a = a
        self.b = b
        self.result = result
        self.bytesPerRow = max(1, bytesPerRow)
    }

    /// 同じ中身で、1 行のバイト数だけ変える（設定を変えたとき。比べ直さない）。
    public func with(bytesPerRow: Int) -> HexRows {
        HexRows(a: a, b: b, result: result, bytesPerRow: bytesPerRow)
    }

    /// 長いほうを 16 で割り上げた行数。両方 0 バイトなら 0。
    public var rowCount: Int {
        let longest = max(a.count, b.count)
        return (longest + bytesPerRow - 1) / bytesPerRow
    }

    /// 行を組む。**見えている行しか呼ばれない**前提（NSTableView が要るときだけ聞く）。
    public func row(_ index: Int) -> Row {
        let start = index * bytesPerRow
        let end = start + bytesPerRow
        let common = min(a.count, b.count)
        var ca: [Cell] = []
        var cb: [Cell] = []
        ca.reserveCapacity(bytesPerRow)
        cb.reserveCapacity(bytesPerRow)
        for off in start..<end {
            let va: UInt8? = off < a.count ? a[a.startIndex + off] : nil
            let vb: UInt8? = off < b.count ? b[b.startIndex + off] : nil
            // 共通部分の中では判定の結果（regions）に従う。共通部分の外は、片方にしか無い
            // ＝ どちらの側から見ても「相手が無い」ので違い。
            let differs: Bool
            if off < common {
                differs = isDifferent(offset: off)
            } else {
                differs = va != nil || vb != nil
            }
            ca.append(Cell(value: va, differs: differs))
            cb.append(Cell(value: vb, differs: differs))
        }
        return Row(offset: start, a: ca, b: cb)
    }

    /// そのオフセットは違っているか。regions はオフセット順に並んでいるので二分探索。
    /// 1 行 16 バイト × 2 側で 32 回聞くが、log n なので 1 GB でも気にならない。
    public func isDifferent(offset: Int) -> Bool {
        let rs = result.regions
        var lo = 0, hi = rs.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if rs[mid].offset + rs[mid].length <= offset { lo = mid + 1 } else { hi = mid }
        }
        guard lo < rs.count else { return false }
        return rs[lo].offset <= offset
    }

    /// そのオフセットを含む行。
    public func rowIndex(forOffset offset: Int) -> Int { offset / bytesPerRow }

    // MARK: - 箇所の一覧（右のリスト・次へ／前へ）

    /// 一覧に出す「箇所」。regions に、長さが違う分の余りを 1 つ足したもの。
    /// **余りは判定の外**（CLI が「余りは余りとして言う」のと同じ）だが、画面では
    /// どこから片方しか無いかへ飛べたほうがよいので、印を分けて並べる。
    public struct Spot: Equatable {
        public enum Kind: Equatable { case changed, onlyA, onlyB }
        public let kind: Kind
        public let offset: Int
        public let length: Int
    }

    public var spots: [Spot] {
        var out = result.regions.map { Spot(kind: .changed, offset: $0.offset, length: $0.length) }
        if result.sizeA > result.sizeB {
            out.append(Spot(kind: .onlyA, offset: result.sizeB, length: result.sizeA - result.sizeB))
        } else if result.sizeB > result.sizeA {
            out.append(Spot(kind: .onlyB, offset: result.sizeA, length: result.sizeB - result.sizeA))
        }
        return out
    }

    /// `offset` より後ろにある最初の箇所。無ければ nil（末尾で止まる。回り込まない）。
    public func spot(after offset: Int) -> Spot? {
        spots.first { $0.offset > offset }
    }

    /// `offset` より前にある最後の箇所。
    public func spot(before offset: Int) -> Spot? {
        spots.last { $0.offset < offset }
    }
}
