import Foundation
import MrDiffCore

/// 行の**最小の差分**（Myers 法）。3-way マージ専用。
///
/// `LineDiff` は巨大なログのために、速さを優先して、必ずしも最小でない差分を返す。3-way では、
/// 差分が最小でないと、**本当は競合しない所まで競合する**（`git merge-file` より競合が増える）。
/// マージの対象は人が読むファイルなので、最小の差分を、時間と場所を限って求める。
/// 限りを超えたら nil（呼び出し側は `LineDiff` に戻す）。
enum MinimalDiff {

    /// 編集の数（挿入と削除の合計）の上限と、保存する経路の大きさの上限。
    static let maxEdits = 4000
    /// 経路の保存は、編集数 d につき 2d+1 個。編集数の上限（4000）まで行くと、合計は約 1,600 万個（約 128MB）になる。
    /// そこまで使わずに、約 400 万個（約 32MB）で諦めて、従来の diff に戻す。
    static let maxTraceCells = 4_000_000

    static func ops(_ a: [LineHash], _ b: [LineHash]) -> [DiffOp]? {
        var prefix = 0
        while prefix < a.count, prefix < b.count, a[prefix] == b[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < a.count - prefix, suffix < b.count - prefix,
              a[a.count - 1 - suffix] == b[b.count - 1 - suffix] { suffix += 1 }
        let n = a.count - prefix - suffix, m = b.count - prefix - suffix

        var out: [DiffOp] = []
        if prefix > 0 { out.append(.equal(left: 0, right: 0, count: prefix)) }
        if n > 0 || m > 0 {
            guard let middle = myers(a, b, aStart: prefix, n: n, bStart: prefix, m: m) else { return nil }
            out.append(contentsOf: middle)
        }
        if suffix > 0 { out.append(.equal(left: a.count - suffix, right: b.count - suffix, count: suffix)) }
        return LineDiff.coalesce(out)
    }

    private static func myers(_ a: [LineHash], _ b: [LineHash], aStart: Int, n: Int, bStart: Int, m: Int) -> [DiffOp]? {
        if n == 0 { return [.insert(right: bStart, count: m)] }
        if m == 0 { return [.delete(left: aStart, count: n)] }
        let limit = min(n + m, maxEdits)
        let off = limit + 1
        var v = [Int](repeating: 0, count: 2 * limit + 3)
        var trace: [[Int]] = []   // trace[d] = d 回目の編集を終えたあとの、k = -d…d の x
        var cells = 0
        var found: Int?

        search: for d in 0...limit {
            for k in stride(from: -d, through: d, by: 2) {
                var x: Int
                if k == -d || (k != d && v[off + k - 1] < v[off + k + 1]) { x = v[off + k + 1] } else { x = v[off + k - 1] + 1 }
                var y = x - k
                while x < n, y < m, a[aStart + x] == b[bStart + y] { x += 1; y += 1 }
                v[off + k] = x
                if x >= n, y >= m { 
                    trace.append(Array(v[(off - d)...(off + d)]))
                    found = d
                    break search
                }
            }
            trace.append(Array(v[(off - d)...(off + d)]))
            cells += 2 * d + 1
            if cells > maxTraceCells { return nil }
        }
        guard let editCount = found else { return nil }

        // 後ろから辿って、編集の列を作る。
        var events: [DiffOp] = []   // 逆順
        var x = n, y = m
        var d = editCount
        while d > 0 {
            let prev = trace[d - 1]          // k = -(d-1)…(d-1)、添字 = k + (d - 1)
            let k = x - y
            let prevK: Int
            if k == -d || (k != d && prev[k - 1 + (d - 1)] < prev[k + 1 + (d - 1)]) { prevK = k + 1 } else { prevK = k - 1 }
            let prevX = prev[prevK + (d - 1)]
            let prevY = prevX - prevK
            let startX = prevK == k + 1 ? prevX : prevX + 1
            let startY = startX - k
            if x > startX {
                events.append(.equal(left: aStart + startX, right: bStart + startY, count: x - startX))
            }
            if prevK == k + 1 {
                events.append(.insert(right: bStart + prevY, count: 1))
            } else {
                events.append(.delete(left: aStart + prevX, count: 1))
            }
            x = prevX; y = prevY
            d -= 1
        }
        if x > 0 { events.append(.equal(left: aStart, right: bStart, count: x)) }
        return events.reversed()
    }
}
