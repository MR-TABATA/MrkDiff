import Foundation
import MrDiffCore

/// CSV/TSV の読み取り（RFC 4180）。引用符の中の区切り・改行・`""` を扱う。画面に依らない。
enum CSV {
    /// 拡張子から区切りを決める。表で見せるのは、これが分かるファイルだけ。
    static func delimiter(forExtension ext: String) -> UInt8? {
        switch ext.lowercased() {
        case "csv": return UInt8(ascii: ",")
        case "tsv", "tab": return UInt8(ascii: "\t")
        default: return nil
        }
    }

    /// 行（レコード）の配列に読む。末尾の改行の後ろに、空の行は作らない。先頭の BOM は捨てる。
    static func parse(_ data: Data, delimiter: UInt8) -> [[String]] {
        let quote = UInt8(ascii: "\""), lf = UInt8(ascii: "\n"), cr = UInt8(ascii: "\r")
        var bytes = [UInt8](data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) }
        var rows: [[String]] = []
        var row: [String] = []
        var field: [UInt8] = []
        var inQuotes = false
        var atFieldStart = true
        var rowHasContent = false

        func endField() {
            row.append(String(decoding: field, as: UTF8.self))
            field.removeAll(keepingCapacity: true)
            atFieldStart = true
        }
        func endRow() {
            endField()
            rows.append(row)
            row = []
            rowHasContent = false
        }

        var i = 0
        let n = bytes.count
        while i < n {
            let c = bytes[i]
            rowHasContent = true
            if inQuotes {
                if c == quote {
                    if i + 1 < n, bytes[i + 1] == quote { field.append(quote); i += 1 } else { inQuotes = false }
                } else {
                    field.append(c)
                }
            } else if c == quote, atFieldStart {
                inQuotes = true
                atFieldStart = false
            } else if c == delimiter {
                endField()
            } else if c == lf {
                endRow()
            } else if c == cr {
                endRow()
                if i + 1 < n, bytes[i + 1] == lf { i += 1 }
            } else {
                field.append(c)
                atFieldStart = false
            }
            i += 1
        }
        if rowHasContent { endRow() }   // 末尾に改行が無い最後の行
        return rows
    }
}

/// 表の比較結果。行は、左右をそろえて並べる（片側にしか無い行は、反対側が空）。
struct TableRows {
    struct Row {
        var left: [String]?
        var right: [String]?
        /// 各側の、何行目か（0 始まり）。
        var leftIndex: Int?
        var rightIndex: Int?
        var kind: TextRows.Kind
        /// `changed` の行で、中身が違うセルの列（0 始まり）。
        var changedCells: Set<Int>
    }

    struct Hunk: Equatable {
        let row: Int
        let count: Int
        let kind: TextRows.Kind
    }

    private(set) var rows: [Row] = []
    private(set) var hunks: [Hunk] = []
    private(set) var columnCount = 0
    private(set) var changed = 0, added = 0, removed = 0

    var rowCount: Int { rows.count }
    var isIdentical: Bool { hunks.isEmpty }

    init(left: [[String]], right: [[String]]) {
        columnCount = max(left.map(\.count).max() ?? 0, right.map(\.count).max() ?? 0)
        let ops = LineDiff.compute(left.map(Self.hash), right.map(Self.hash))
        for op in ops {
            switch op {
            case let .equal(l, r, count):
                for k in 0..<count {
                    rows.append(Row(left: left[l + k], right: right[r + k], leftIndex: l + k, rightIndex: r + k,
                                    kind: .equal, changedCells: []))
                }
            case let .delete(l, count):
                for k in 0..<count { appendRemoved(left, l + k) }
            case let .insert(r, count):
                for k in 0..<count { appendAdded(right, r + k) }
            case let .replace(l, lc, r, rc):
                for k in 0..<min(lc, rc) {
                    let a = left[l + k], b = right[r + k]
                    let cells = Set((0..<max(a.count, b.count)).filter { ($0 < a.count ? a[$0] : nil) != ($0 < b.count ? b[$0] : nil) })
                    rows.append(Row(left: a, right: b, leftIndex: l + k, rightIndex: r + k, kind: .changed, changedCells: cells))
                }
                if lc > rc { for k in rc..<lc { appendRemoved(left, l + k) } }
                if rc > lc { for k in lc..<rc { appendAdded(right, r + k) } }
            }
        }
        var start: Int?
        for (i, row) in (rows + [Row(left: nil, right: nil, kind: .equal, changedCells: [])]).enumerated() {
            if row.kind != .equal {
                if start == nil { start = i }
                switch row.kind {
                case .changed: changed += 1
                case .added: added += 1
                case .removed: removed += 1
                case .equal: break
                }
            } else if let s = start {
                let kinds = Set(rows[s..<i].map(\.kind))
                hunks.append(Hunk(row: s, count: i - s, kind: kinds.count == 1 ? kinds.first! : .changed))
                start = nil
            }
        }
    }

    private mutating func appendRemoved(_ left: [[String]], _ i: Int) {
        rows.append(Row(left: left[i], right: nil, leftIndex: i, rightIndex: nil, kind: .removed, changedCells: []))
    }

    private mutating func appendAdded(_ right: [[String]], _ i: Int) {
        rows.append(Row(left: nil, right: right[i], leftIndex: nil, rightIndex: i, kind: .added, changedCells: []))
    }

    /// 行の中身（セルの並び）から 128 ビットの指紋を作る。セルの境と数も入れる（`a,b` と `ab` を区別）。
    private static func hash(_ row: [String]) -> LineHash {
        var a: UInt64 = 0xcbf29ce484222325, b: UInt64 = 0x84222325cbf29ce4
        func mix(_ byte: UInt8) {
            a = (a ^ UInt64(byte)) &* 0x100000001b3
            b = (b &+ UInt64(byte) &+ 1) &* 0x9E3779B97F4A7C15
            b ^= b >> 29
        }
        for cell in row {
            for byte in cell.utf8 { mix(byte) }
            mix(0x1F)
        }
        mix(UInt8(truncatingIfNeeded: row.count))
        return LineHash(a: a, b: b)
    }
}

extension TableRows.Row {
    init(left: [String]?, right: [String]?, kind: TextRows.Kind, changedCells: Set<Int>) {
        self.init(left: left, right: right, leftIndex: nil, rightIndex: nil, kind: kind, changedCells: changedCells)
    }
}
