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

    // 1 バイトずつ読む状態機械（引用符の中・フィールドの頭・行の終わり…）なので、分岐が多い。割ると、状態の受け渡しが増えて、
    // 引用符・改行の扱いが崩れやすい。複雑さの指摘は、この関数だけ、外す。
    // swiftlint:disable cyclomatic_complexity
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
    // swiftlint:enable cyclomatic_complexity

    /// 右の列を、**先頭行（見出し）の名前**で、左の列に合わせる。同じ名前が無い列は、右の端へ回す。
    /// 左に無い列を持つ右の行・右に無い列は、空のセルになる。見出しが空なら、そのまま返す。
    static func alignColumns(left: [[String]], right: [[String]]) -> [[String]] {
        guard let lh = left.first, let rh = right.first else { return right }
        var target: [Int] = []
        var used = Set<Int>()
        var next = lh.count
        for name in rh {
            if let k = lh.indices.first(where: { lh[$0] == name && !used.contains($0) }) {
                target.append(k); used.insert(k)
            } else {
                target.append(next); next += 1
            }
        }
        return right.map { row in
            // 行の長さは、その行のセルが行き着く最後の列まで（余分な空セルを足さない：偽の違いになる）。
            let slots = row.indices.map { $0 < target.count ? target[$0] : next + ($0 - target.count) }
            var out = [String](repeating: "", count: (slots.max() ?? -1) + 1)
            for (cell, slot) in zip(row, slots) { out[slot] = cell }
            return out
        }
    }

    /// 表（セルの表）で見せてよいか。見せるなら、その区切りを返す。
    /// 左右の拡張子が同じ区切り（csv／tsv）・両方 UTF-8・大きさが上限内、のときだけ。
    /// （UTF-8 でないものを読むと、違う文字が `U+FFFD` に化けて、違いが隠れる。）
    static func tableDelimiter(extA: String, extB: String, dataA: Data, dataB: Data, byteLimit: Int) -> UInt8? {
        guard dataA.count + dataB.count <= byteLimit,
              let d = delimiter(forExtension: extA), d == delimiter(forExtension: extB),
              isValidUTF8(dataA), isValidUTF8(dataB) else { return nil }
        return d
    }

    /// UTF-8 として読めるか（読めないものは、`U+FFFD` に化けて違いが隠れるので、表にしない）。
    static func isValidUTF8(_ data: Data) -> Bool {
        String(data: data, encoding: .utf8) != nil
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

    /// `key` が nil なら、行の順に比べる。列の番号（0 始まり）を渡すと、その列の値が同じ行どうしを突き合わせる
    /// （並べ替えられていても、同じ行として比べる。同じ値が複数あれば、現れた順に組にする）。
    init(left: [[String]], right: [[String]], key: Int? = nil) {
        columnCount = max(left.map(\.count).max() ?? 0, right.map(\.count).max() ?? 0)
        if let key { buildKeyed(left, right, key: key) } else { buildOrdered(left, right) }
        buildHunks()
    }

    private static func cells(_ a: [String], _ b: [String]) -> Set<Int> {
        Set((0..<max(a.count, b.count)).filter { ($0 < a.count ? a[$0] : nil) != ($0 < b.count ? b[$0] : nil) })
    }

    private mutating func buildKeyed(_ left: [[String]], _ right: [[String]], key: Int) {
        func keyOf(_ row: [String]) -> String { key < row.count ? row[key] : "" }
        var queues: [String: [Int]] = [:]
        for (i, row) in left.enumerated() { queues[keyOf(row), default: []].append(i) }
        var matchOfLeft: [Int: Int] = [:]     // 左の行 → 右の行
        var matchOfRight: [Int: Int] = [:]
        for (j, row) in right.enumerated() {
            let k = keyOf(row)
            if var q = queues[k], !q.isEmpty {
                let i = q.removeFirst(); queues[k] = q
                matchOfLeft[i] = j; matchOfRight[j] = i
            }
        }
        // 右にだけある行は、右で直前に組になった行の、すぐ後ろへ置く（無ければ先頭）。
        var atStart: [Int] = []
        var after: [Int: [Int]] = [:]
        var anchor: Int?
        for j in right.indices {
            if let i = matchOfRight[j] { anchor = i }
            else if let a = anchor { after[a, default: []].append(j) }
            else { atStart.append(j) }
        }
        for j in atStart { appendAdded(right, j) }
        for i in left.indices {
            if let j = matchOfLeft[i] {
                let c = Self.cells(left[i], right[j])
                rows.append(Row(left: left[i], right: right[j], leftIndex: i, rightIndex: j,
                                kind: c.isEmpty ? .equal : .changed, changedCells: c))
            } else {
                appendRemoved(left, i)
            }
            for j in after[i] ?? [] { appendAdded(right, j) }
        }
    }

    private mutating func buildOrdered(_ left: [[String]], _ right: [[String]]) {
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
                appendReplaced(left, right, left: l..<l + lc, right: r..<r + rc)
            }
        }
    }

    /// 置き換え：先頭から、左右を 1 行ずつ組にして「変わった」とし、余った側は、消えた／足された行にする。
    private mutating func appendReplaced(_ left: [[String]], _ right: [[String]], left lr: Range<Int>, right rr: Range<Int>) {
        let paired = min(lr.count, rr.count)
        for k in 0..<paired {
            let a = left[lr.lowerBound + k], b = right[rr.lowerBound + k]
            rows.append(Row(left: a, right: b, leftIndex: lr.lowerBound + k, rightIndex: rr.lowerBound + k,
                            kind: .changed, changedCells: Self.cells(a, b)))
        }
        for k in paired..<lr.count { appendRemoved(left, lr.lowerBound + k) }
        for k in paired..<rr.count { appendAdded(right, rr.lowerBound + k) }
    }

    private mutating func buildHunks() {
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
            // セルの長さを先に混ぜる。区切りのバイト（0x1F）だけでは、セルの中にも 0x1F がある行（`["a\u{1F}", "b"]` と
            // `["a", "\u{1F}b"]`）が、同じ指紋になり、違う行が「同じ」と判定されて、差分が消える。
            var length = cell.utf8.count
            repeat { mix(UInt8(truncatingIfNeeded: length)); length >>= 8 } while length > 0
            mix(0x1E)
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
