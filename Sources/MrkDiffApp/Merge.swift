import Foundation
import MrDiffCore

/// テキストの diff だけが持つ、Merge に要る最小限。`MainWindowController` はこれで
/// 「いまの pane が merge できるか」「どの違いが選ばれているか」を、種類を知らずに聞く。
@MainActor
protocol TextMergeCapable: AnyObject {
    var textRows: TextRows { get }
    /// いま選ばれている違い（右の一覧で選択中、または ⌥↓/⌥↑ で止まっている場所）。無ければ nil。
    var currentHunkIndex: Int? { get }
    /// 表に出ている文字列が、そのファイルの生の中身そのものか。
    ///
    /// **false のときは merge を出さない。** Word（zip から抜いた本文）や、JSON/YAML を
    /// 整形し直した表示は、書き戻すと元のファイルを壊すか、無関係な書式まで丸ごと
    /// 書き換えてしまう。「片方の内容をもう片方へ適用」が信用できるのは、表がファイルの
    /// バイト列と 1 対 1 のときだけ。
    var isMergeable: Bool { get }
}

/// 2 画面テキスト diff の「片方をもう片方へ適用する」単純な merge。
///
/// 3-Way Merge（`Merge3.swift`）とは別物（こちらは 2 つの比較の、1 つの違いの適用）。判定は増やさず、`TextRows` が
/// 既に持っている `diff.ops`（公開コアの `DiffOp`）から、選んだ違い 1 つぶんの
/// バイト範囲を割り出して、対象側のファイルの中身をまるごと組み直すだけ。
extension TextRows {

    /// 前の適用の目印を、`edit` で行が増減したぶんだけずらす。書き換えた側の、書き換えた範囲より後ろだけ動く。
    /// （目印は「もう同じ行」＝書き換えた範囲とは重ならない。重なるものは持たない。）
    public static func shifting(_ marks: [Mark], by edit: Edit) -> [Mark] {
        let delta = edit.newCount - edit.replaced.count
        return marks.compactMap { m in
            guard m.onLeft == edit.onLeft else { return m }
            if m.lines.upperBound <= edit.replaced.lowerBound { return m }
            if m.lines.lowerBound >= edit.replaced.upperBound {
                return Mark(onLeft: m.onLeft, lines: (m.lines.lowerBound + delta)..<(m.lines.upperBound + delta))
            }
            return nil
        }
    }

    /// どちら側を書き換えるか。
    public enum MergeTarget { case left, right }

    /// `index` 番目の違いについて、`target` 側をもう片方に合わせた新しい中身を返す。
    /// 呼び出し側（`MainWindowController`）がこれをファイルへ書き、開き直す。
    ///
    /// **改行は対象ファイル自身の流儀（LF / CRLF）に合わせる。**末尾に改行が無いファイルは、
    /// 末尾を触ったときだけそのまま無しを保つ（他は触らない）。
    public func merged(hunk index: Int, into target: MergeTarget) -> Data? {
        mergeResult(hunk: index, into: target)?.data
    }

    /// 1 回の適用で書き換えた範囲（書き換える前の行番号）と、置き換えた後の行数。
    public struct Edit: Equatable {
        public let onLeft: Bool
        public let replaced: Range<Int>
        public let newCount: Int
    }

    /// `merged` に加えて、書き換えたあとの `target` の中で、もう片方から持ってきた行の範囲
    /// （0 始まりの行番号）。持ってきた行が無い（消しただけの）ときは nil。
    /// 開き直した表で「いま何を適用したか」を塗るための目印（`TextRows.Mark`）。
    ///
    /// `edit` は、その適用で `target` の何行目から何行を何行に置き換えたか。前の適用の目印
    /// （同じファイルの行番号）を、行が増減したぶんだけずらすのに使う（`Mark.shifting`）。
    public func mergeResult(hunk index: Int, into target: MergeTarget)
        -> (data: Data, mark: Mark?, edit: Edit)? {
        guard hunks.indices.contains(index) else { return nil }
        let spans = Self.spans(for: diff.ops)
        let nonEqual = spans.enumerated().filter { !diff.ops[$0.offset].isEqual }.map(\.element)
        guard nonEqual.indices.contains(index) else { return nil }
        let (leftRange, rightRange) = nonEqual[index]
        switch target {
        case .left:
            let lines = rightRange.map { diff.right.line($0) }
            let start = leftRange.lowerBound
            return (Self.splice(lines, into: diff.left, range: leftRange),
                    lines.isEmpty ? nil : Mark(onLeft: true, lines: start..<start + lines.count),
                    Edit(onLeft: true, replaced: leftRange, newCount: lines.count))
        case .right:
            let lines = leftRange.map { diff.left.line($0) }
            let start = rightRange.lowerBound
            return (Self.splice(lines, into: diff.right, range: rightRange),
                    lines.isEmpty ? nil : Mark(onLeft: false, lines: start..<start + lines.count),
                    Edit(onLeft: false, replaced: rightRange, newCount: lines.count))
        }
    }

    /// 各 op の、左右それぞれの行番号の範囲。**空の範囲は「そこへ挿す」印**
    /// （delete の右側・insert の左側 ── その側には行そのものが無い）。
    /// `equal` も含めて全 op ぶん返す（呼び出し側で非 equal だけに絞る）。
    private static func spans(for ops: [DiffOp]) -> [(left: Range<Int>, right: Range<Int>)] {
        var runningLeft = 0, runningRight = 0
        var out: [(Range<Int>, Range<Int>)] = []
        for op in ops {
            switch op {
            case let .equal(l, r, n):
                out.append((l..<l + n, r..<r + n))
                runningLeft = l + n; runningRight = r + n
            case let .delete(l, n):
                out.append((l..<l + n, runningRight..<runningRight))
                runningLeft = l + n
            case let .insert(r, n):
                out.append((runningLeft..<runningLeft, r..<r + n))
                runningRight = r + n
            case let .replace(l, lc, r, rc):
                out.append((l..<l + lc, r..<r + rc))
                runningLeft = l + lc; runningRight = r + rc
            }
        }
        return out
    }

    /// `range` の行を `lines` で置き換えた、`target` の新しい中身（バイト列）。
    /// `lines` が空なら削除だけ（何も挿さない）。
    private static func splice(_ lines: [String], into target: TextSource, range: Range<Int>) -> Data {
        let data = target.data
        let base = data.startIndex
        let byteStart: Int
        let byteEnd: Int
        if range.isEmpty {
            let at = range.lowerBound
            byteStart = at < target.lines.count ? target.lines[at].lowerBound : data.count
            byteEnd = byteStart
        } else {
            byteStart = target.lines[range.lowerBound].lowerBound
            byteEnd = range.upperBound < target.lines.count
                ? target.lines[range.upperBound].lowerBound
                : data.count
        }

        var replacement = Data()
        if !lines.isEmpty {
            let delim = delimiter(of: target)
            let hasTrailingNewline = !data.isEmpty && data.last == 0x0A
            let suffixEmpty = byteEnd == data.count
            // 挿す場所がファイルの本当の末尾（＝もう続きが無い）で、元がそこで改行無しに
            // 終わっていたら、直前の行をまず閉じてから挿す。
            if byteStart == data.count, !data.isEmpty, !hasTrailingNewline {
                replacement.append(delim)
            }
            for (i, line) in lines.enumerated() {
                if i > 0 { replacement.append(delim) }
                replacement.append(Data(line.utf8))
            }
            // 続きがあれば必ず改行でつなぐ。無ければ、元の「末尾に改行が有ったか」に合わせる。
            if !suffixEmpty || hasTrailingNewline {
                replacement.append(delim)
            }
        }

        var out = Data(data[base..<(base + byteStart)])
        out.append(replacement)
        out.append(data[(base + byteEnd)...])
        return out
    }

    /// その `TextSource` が使っている改行（1 行目と 2 行目の間を見る。1 行しか無ければ LF）。
    private static func delimiter(of source: TextSource) -> Data {
        guard source.lines.count > 1 else { return Data([0x0A]) }
        let base = source.data.startIndex
        let gap = source.data[(base + source.lines[0].upperBound)..<(base + source.lines[1].lowerBound)]
        return gap.count >= 2 && gap.first == 0x0D ? Data([0x0D, 0x0A]) : Data([0x0A])
    }
}

private extension DiffOp {
    var isEqual: Bool { if case .equal = self { return true }; return false }
}
