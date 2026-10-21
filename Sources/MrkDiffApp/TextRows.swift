import Foundation
import MrDiffCore

/// 2 画面テキストの行。**左右を同じ行に並べる**（Hex と同じ設計）。
///
/// 判定は公開コア（`compareText` ＝ patience diff、`CharDiff` ＝ 行内の差）。ここは
/// `DiffOp` の列を「左に何行目・右に何行目を並べるか」に開くだけで、比較はしない。
/// 行の文字列は持たず、要るときに `TextSource.line` から取る（行内差分もそのとき）。
public struct TextRows {

    public enum Kind: Equatable {
        case equal
        /// 置き換え（左右が 1 対 1 で並ぶ）。行内差分を取るのはここだけ。
        case changed
        /// 左にしかない。
        case removed
        /// 右にしかない。
        case added
    }

    public struct Row: Equatable {
        public let kind: Kind
        /// 0 始まりの行番号。その側に行が無ければ nil（removed の右、added の左）。
        public let left: Int?
        public let right: Int?
        /// 同じ行の塊を畳んだ行だけ値を持つ（畳んだ行数）。それ以外は nil。
        public let collapsedCount: Int?

        public init(kind: Kind, left: Int?, right: Int?, collapsedCount: Int? = nil) {
            self.kind = kind
            self.left = left
            self.right = right
            self.collapsedCount = collapsedCount
        }
    }

    /// 違いの塊（⌥↓ / ⌥↑ で飛ぶ単位）。
    public struct Hunk: Equatable {
        /// 最初の行（rows の添字）。
        public let row: Int
        public let rows: Int
        public let kind: Kind
    }

    public let diff: TextDiff
    public let rows: [Row]
    public let hunks: [Hunk]

    /// 変わっていない塊の前後に残す文脈の行数。これを超えたぶんは 1 行に畳む。
    ///
    /// **畳まないと、同じ行も全部 `Row` になって表に積む。** 780MB・1,000万行のログで
    /// 2 行しか違わなくても、CLI は行を `String` にせず 0.7 秒で済むのに対し、
    /// GUI はここで 1,000万個の `Row` を組んで `NSTableView` に渡すことになり、
    /// 「差分行だけを抜いて見せる」という約束（roadmap の「巨大テキストの diff ビュー」節）に反する。
    static let context = 3

    /// 2 つが完全に同じとき、この行数までは畳まずに並べる。超えたぶんは今までどおり 1 行に畳む
    /// （巨大ファイルで `Row` を何百万も組まないための上限）。
    static let showAllWhenIdentical = 5000

    /// マージで持ってきた行の目印（1 回の適用ぶん）。`onLeft` 側のファイルの `lines`（0 始まりの行番号）。
    /// 適用のあと、その行はもう同じ行なので畳まれて消えやすい ── 畳まずに文脈つきで見せ、
    /// 表が塗る（`TextTable`）ための印。
    public struct Mark: Equatable, Codable {
        public let onLeft: Bool
        public let lines: Range<Int>
        public init(onLeft: Bool, lines: Range<Int>) { self.onLeft = onLeft; self.lines = lines }
    }

    /// 適用した行の目印（同じ 2 つのファイルを開いている間、適用のたびに増える）。
    public let marks: [Mark]

    public init(diff: TextDiff, marks: [Mark] = [], collapseIdentical: Bool = true) {
        self.diff = diff
        self.marks = marks
        var rows: [Row] = []
        var hunks: [Hunk] = []
        let ops = diff.ops
        for (i, op) in ops.enumerated() {
            switch op {
            case let .equal(l, r, n):
                // 畳むかどうかは「collapseIdentical が有効で、文脈の 2 倍を超えるか」で決める。
                // 小さな塊（全体が完全一致の短いファイルを含む）はそのまま並べる ── 畳んでも得が無い。
                // 全体が同じ（op が 1 つだけ）で、表に積める大きさなら畳まずに全部見せる。
                // 畳むと「N 行 同じ」の 1 行しか残らず、マージで違いが無くなった画面が空に見える。
                let wholeFileIdentical = ops.count == 1 && n <= Self.showAllWhenIdentical
                if !collapseIdentical || n <= 2 * Self.context || wholeFileIdentical {
                    for k in 0..<n { rows.append(Row(kind: .equal, left: l + k, right: r + k)) }
                } else {
                    // 先頭の塊には「前の変更からの続き」が無く、末尾の塊には「次の変更への
                    // つなぎ」が無いので、そちら側の文脈は要らない。
                    let lead = i == 0 ? 0 : Self.context
                    let trail = i == ops.count - 1 ? 0 : Self.context
                    // 見せる範囲（この塊の中の 0 始まりの位置）。前後の文脈と、マージした行（と、その文脈）。
                    var shown: [Range<Int>] = [0..<lead, (n - trail)..<n]
                    for mark in marks {
                        let base = mark.onLeft ? l : r
                        let lo = max(mark.lines.lowerBound, base) - base
                        let hi = min(mark.lines.upperBound, base + n) - base
                        if lo < hi { shown.append(max(0, lo - Self.context)..<min(n, hi + Self.context)) }
                    }
                    var cursor = 0
                    for range in shown.filter({ !$0.isEmpty }).sorted(by: { $0.lowerBound < $1.lowerBound }) {
                        if range.lowerBound > cursor {
                            rows.append(Row(kind: .equal, left: nil, right: nil, collapsedCount: range.lowerBound - cursor))
                        }
                        for k in max(range.lowerBound, cursor)..<max(range.upperBound, cursor) {
                            rows.append(Row(kind: .equal, left: l + k, right: r + k))
                        }
                        cursor = max(cursor, range.upperBound)
                    }
                    if cursor < n {
                        rows.append(Row(kind: .equal, left: nil, right: nil, collapsedCount: n - cursor))
                    }
                }
            case let .delete(l, n):
                hunks.append(Hunk(row: rows.count, rows: n, kind: .removed))
                for k in 0..<n { rows.append(Row(kind: .removed, left: l + k, right: nil)) }
            case let .insert(r, n):
                hunks.append(Hunk(row: rows.count, rows: n, kind: .added))
                for k in 0..<n { rows.append(Row(kind: .added, left: nil, right: r + k)) }
            case let .replace(l, lc, r, rc):
                // 1 対 1 で並ぶぶんは「置き換え」。数が合わない残りは行ごと（CLI と同じ割り方）。
                let pairs = min(lc, rc)
                hunks.append(Hunk(row: rows.count, rows: max(lc, rc), kind: .changed))
                for k in 0..<pairs { rows.append(Row(kind: .changed, left: l + k, right: r + k)) }
                for k in pairs..<lc { rows.append(Row(kind: .removed, left: l + k, right: nil)) }
                for k in pairs..<rc { rows.append(Row(kind: .added, left: nil, right: r + k)) }
            }
        }
        self.rows = rows
        self.hunks = hunks
    }

    public var rowCount: Int { rows.count }

    /// 左の行の文字列（末尾の改行なし）。
    public func leftText(_ row: Row) -> String? { row.left.map { diff.left.line($0) } }
    public func rightText(_ row: Row) -> String? { row.right.map { diff.right.line($0) } }

    /// 置き換えの行だけ、行内で変わった範囲（Character 単位）。それ以外は空。
    public func inlineRanges(_ row: Row) -> (left: [Range<Int>], right: [Range<Int>]) {
        guard row.kind == .changed, let a = leftText(row), let b = rightText(row) else { return ([], []) }
        return CharDiff.ranges(left: a, right: b)
    }

    /// `row` より後ろにある最初の塊。無ければ nil（末尾で止まる。回り込まない）。
    public func hunk(after row: Int) -> Hunk? { hunks.first { $0.row > row } }
    public func hunk(before row: Int) -> Hunk? { hunks.last { $0.row < row } }

    /// 統合表示（1 列）の 1 行。`row` は `rows` の添字、`side` は文字をどちらから取るか。
    public struct UnifiedLine: Equatable {
        public enum Side: Equatable { case both, left, right }
        public let row: Int
        public let side: Side
    }

    /// 統合表示の行の並び。左右表示の `rows` を組み替えるだけで、比較はしない。
    /// 置き換え（`.changed`）の 1 行は「左（消えた）→ 右（足された）」の 2 行に開き、
    /// それ以外は 1 行のまま（同じ行・畳んだ行は右の文字、消えた行は左、足された行は右）。
    /// `firstLine[i]` は `rows[i]` が最初に現れる統合表示の行（塊へ飛ぶときに使う）。
    public var unified: (lines: [UnifiedLine], firstLine: [Int]) {
        var lines: [UnifiedLine] = []
        var first: [Int] = []
        lines.reserveCapacity(rows.count)
        first.reserveCapacity(rows.count)
        for (i, r) in rows.enumerated() {
            first.append(lines.count)
            switch r.kind {
            case .changed:
                lines.append(UnifiedLine(row: i, side: .left))
                lines.append(UnifiedLine(row: i, side: .right))
            case .removed: lines.append(UnifiedLine(row: i, side: .left))
            case .added:   lines.append(UnifiedLine(row: i, side: .right))
            case .equal:   lines.append(UnifiedLine(row: i, side: .both))
            }
        }
        return (lines, first)
    }
}
