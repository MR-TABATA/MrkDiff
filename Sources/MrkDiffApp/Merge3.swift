import Foundation
import MrDiffCore

/// 3-way マージの中核（画面に依らない）。
///
/// 「共通の元」から「自分」「相手」への 2 本の diff を重ねて、行を**塊**に分ける。
/// - 片方だけが変えた塊は、その変更を取り込む。
/// - 両方が同じ変更をした塊は、そのまま取り込む。
/// - 両方が違う変更をした塊は**競合**。人が選ぶ（選ぶまでは、競合マーカー付きで出す）。
///
/// 競合の判定は `git merge-file`・GNU diff3 と同じ：元の行の範囲が**重なる、または接している**変更は、
/// 同じ塊（両方が変えていれば競合）。接している＝間に 1 行も変わらない行が無い。
struct Merge3 {

    enum Kind: Equatable {
        case stable        // どちらも変えていない
        case mineOnly      // 自分だけが変えた
        case theirsOnly    // 相手だけが変えた
        case same          // 両方が、同じように変えた
        case conflict      // 両方が、違うように変えた
    }

    static let openMarker = "<<<<<<< MINE"
    static let closeMarker = ">>>>>>> THEIRS"

    /// 競合の解き方。
    enum Resolution: Equatable {
        case mine, theirs, base
        case both          // 自分のあとに、相手
        case custom([String])
    }

    struct Chunk: Equatable {
        let kind: Kind
        /// それぞれの行の範囲（0 始まり）。変更が無い／挿入だけの側は、空の範囲。
        let base: Range<Int>
        let mine: Range<Int>
        let theirs: Range<Int>
    }

    let base: [String]
    let mine: [String]
    let theirs: [String]
    private(set) var chunks: [Chunk] = []

    /// 「最後の行に、改行が無い」印。最後の行の末尾に付けて、行の違いとして比べる
    /// （`foo` と `foo⏎` は、`git merge-file` と同じく、違う行）。表示・保存のときに外す。
    static let noEOL = "\u{E000}"

    static func display(_ line: String) -> String {
        line.hasSuffix(noEOL) ? String(line.dropLast(noEOL.count)) : line
    }

    /// 行の並びを、文章にする。印の付いた行が最後なら、その後ろに改行を付けない。
    static func text(from lines: [String]) -> String {
        var out = ""
        for (i, line) in lines.enumerated() {
            if line.hasSuffix(noEOL) {
                out += display(line)
                if i < lines.count - 1 { out += "\n" }
            } else {
                out += line + "\n"
            }
        }
        return out
    }

    var conflictChunks: [Int] { chunks.indices.filter { chunks[$0].kind == .conflict } }
    var conflictCount: Int { conflictChunks.count }
    var hasConflict: Bool { chunks.contains { $0.kind == .conflict } }

    // MARK: - 塊に分ける

    private struct Change {
        let base: Range<Int>
        let other: Range<Int>
        var delta: Int { other.count - base.count }
    }

    private static func hash(_ line: String) -> LineHash {
        var a: UInt64 = 0xcbf29ce484222325, b: UInt64 = 0x84222325cbf29ce4
        for byte in line.utf8 {
            a = (a ^ UInt64(byte)) &* 0x100000001b3
            b = (b &+ UInt64(byte) &+ 1) &* 0x9E3779B97F4A7C15
            b ^= b >> 29
        }
        return LineHash(a: a, b: b)
    }

    init(base: [String], mine: [String], theirs: [String]) {
        self.base = base; self.mine = mine; self.theirs = theirs
        let hb = base.map(Self.hash), hm = mine.map(Self.hash), ht = theirs.map(Self.hash)
        // 挿入・削除では、元の側の位置が diff の op に無いので、ops から位置を組み直す。
        // 最小の差分で比べる（最小でないと、本当は競合しない所まで競合する）。大きすぎれば従来の diff。
        let cm = Self.positioned(MinimalDiff.ops(hb, hm) ?? LineDiff.compute(hb, hm))
        let ct = Self.positioned(MinimalDiff.ops(hb, ht) ?? LineDiff.compute(hb, ht))
        chunks = Self.build(base: base.count, mine: mine, theirs: theirs, cm: cm, ct: ct)
    }

    /// op から、（元の範囲, 相手側の範囲）を、元の位置つきで取り出す。
    private static func positioned(_ ops: [DiffOp]) -> [Change] {
        var out: [Change] = []
        var baseAt = 0, otherAt = 0
        for op in ops {
            switch op {
            case let .equal(l, r, n):
                baseAt = l + n; otherAt = r + n
            case let .delete(l, n):
                out.append(Change(base: l..<l + n, other: otherAt..<otherAt))
                baseAt = l + n
            case let .insert(r, n):
                out.append(Change(base: baseAt..<baseAt, other: r..<r + n))
                otherAt = r + n
            case let .replace(l, lc, r, rc):
                out.append(Change(base: l..<l + lc, other: r..<r + rc))
                baseAt = l + lc; otherAt = r + rc
            }
        }
        return out
    }

    private static func build(base baseCount: Int, mine: [String], theirs: [String],
                              cm: [Change], ct: [Change]) -> [Chunk] {
        var chunks: [Chunk] = []
        var i = 0, j = 0
        var pos = 0               // ここまでの元の行は、塊にした
        var dm = 0, dt = 0        // 元の位置 → 自分／相手の位置のずれ（ここまでの変更の合計）

        func stable(upTo end: Int) {
            guard end > pos else { return }
            chunks.append(Chunk(kind: .stable, base: pos..<end, mine: (pos + dm)..<(end + dm), theirs: (pos + dt)..<(end + dt)))
            pos = end
        }

        while i < cm.count || j < ct.count {
            // 先に始まる変更から、グループを作る。接する・重なる変更は、同じグループに入れる。
            let startM = i < cm.count ? cm[i].base.lowerBound : Int.max
            let startT = j < ct.count ? ct[j].base.lowerBound : Int.max
            let start = min(startM, startT)
            stable(upTo: start)
            var end = start
            var usedM = 0, usedT = 0
            var deltaM = 0, deltaT = 0
            var extended = true
            while extended {
                extended = false
                if i + usedM < cm.count, cm[i + usedM].base.lowerBound <= end {
                    let c = cm[i + usedM]
                    end = max(end, c.base.upperBound); deltaM += c.delta; usedM += 1; extended = true
                }
                if j + usedT < ct.count, ct[j + usedT].base.lowerBound <= end {
                    let c = ct[j + usedT]
                    end = max(end, c.base.upperBound); deltaT += c.delta; usedT += 1; extended = true
                }
            }
            let mineRange = (start + dm)..<(end + dm + deltaM)
            let theirsRange = (start + dt)..<(end + dt + deltaT)
            let kind: Kind
            if usedM > 0, usedT > 0 {
                kind = Array(mine[mineRange]) == Array(theirs[theirsRange]) ? .same : .conflict
            } else {
                kind = usedM > 0 ? .mineOnly : .theirsOnly
            }
            chunks.append(Chunk(kind: kind, base: start..<end, mine: mineRange, theirs: theirsRange))
            pos = end
            dm += deltaM; dt += deltaT
            i += usedM; j += usedT
        }
        stable(upTo: baseCount)
        return chunks
    }

    // MARK: - 結果

    /// 塊 `index` の、結果に入る行。競合は `resolution`（nil なら未解決）。
    func lines(ofChunk index: Int, resolution: Resolution? = nil, markers: Bool = true) -> [String] {
        let c = chunks[index]
        switch c.kind {
        case .stable: return Array(base[c.base])
        case .mineOnly, .same: return Array(mine[c.mine])
        case .theirsOnly: return Array(theirs[c.theirs])
        case .conflict:
            switch resolution {
            case .mine?: return Array(mine[c.mine])
            case .theirs?: return Array(theirs[c.theirs])
            case .base?: return Array(base[c.base])
            case .both?: return Array(mine[c.mine]) + Array(theirs[c.theirs])
            case .custom(let lines)?: return lines
            case nil:
                // 未解決のまま保存しても、黙って片方を選んだことにならないよう、標準の競合マーカーで出す。
                // 塊の番号を付けて、同じ内容の競合が複数あっても、取り違えない。
                return markers ? ["\(Self.openMarker) #\(index)"] + Array(mine[c.mine]) + ["======="] + Array(theirs[c.theirs]) + ["\(Self.closeMarker) #\(index)"]
                               : Array(mine[c.mine])
            }
        }
    }

    /// 全体の結果。`resolutions` は、塊の番号 → 解き方。
    func merged(_ resolutions: [Int: Resolution] = [:]) -> [String] {
        chunks.indices.flatMap { lines(ofChunk: $0, resolution: resolutions[$0]) }
    }
}
