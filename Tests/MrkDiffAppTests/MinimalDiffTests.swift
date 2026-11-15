import XCTest
import MrDiffCore
@testable import MrkDiffApp

final class MinimalDiffTests: XCTestCase {
    private func h(_ s: String) -> LineHash {
        var x: UInt64 = 1469598103934665603
        for byte in s.utf8 { x = (x ^ UInt64(byte)) &* 1099511628211 }
        return LineHash(a: x, b: x &* 31)
    }
    private func hs(_ s: [String]) -> [LineHash] { s.map(h) }

    /// 差分を適用して、右が復元できるか。
    private func apply(_ ops: [DiffOp], _ a: [String], _ b: [String]) -> [String] {
        var out: [String] = []
        for op in ops {
            switch op {
            case let .equal(l, _, n): out += a[l..<l + n]
            case .delete: break
            case let .insert(r, n): out += b[r..<r + n]
            case let .replace(_, _, r, rc): out += b[r..<r + rc]
            }
        }
        return out
    }

    private func editCount(_ ops: [DiffOp]) -> Int {
        ops.reduce(0) { acc, op in
            switch op {
            case .equal: return acc
            case let .delete(_, n): return acc + n
            case let .insert(_, n): return acc + n
            case let .replace(_, lc, _, rc): return acc + lc + rc
            }
        }
    }

    private func lcs(_ a: [String], _ b: [String]) -> Int {
        var dp = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in 0..<a.count { for j in 0..<b.count {
            dp[i + 1][j + 1] = a[i] == b[j] ? dp[i][j] + 1 : max(dp[i][j + 1], dp[i + 1][j])
        } }
        return dp[a.count][b.count]
    }

    func test_空と空_片方だけ() {
        XCTAssertEqual(MinimalDiff.ops([], []), [])
        XCTAssertEqual(MinimalDiff.ops(hs(["a"]), []), [.delete(left: 0, count: 1)])
        XCTAssertEqual(MinimalDiff.ops([], hs(["a", "b"])), [.insert(right: 0, count: 2)])
    }

    func test_同じなら_全部equal() {
        XCTAssertEqual(MinimalDiff.ops(hs(["a", "b"]), hs(["a", "b"])), [.equal(left: 0, right: 0, count: 2)])
    }

    func test_ランダムな組で_右が復元でき_編集の数が最小() {
        var seed: UInt64 = 42
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        for _ in 0..<400 {
            let alphabet = ["a", "b", "c", "d", "e"]     // 重複の多い入力（同じ行が何度も出る）
            let a = (0..<next(14)).map { _ in alphabet[next(alphabet.count)] }
            let b = (0..<next(14)).map { _ in alphabet[next(alphabet.count)] }
            guard let ops = MinimalDiff.ops(hs(a), hs(b)) else { return XCTFail("上限に当たらない大きさ") }
            XCTAssertEqual(apply(ops, a, b), b, "a=\(a) b=\(b) ops=\(ops)")
            XCTAssertEqual(editCount(ops), a.count + b.count - 2 * lcs(a, b), "最小でない a=\(a) b=\(b)")
        }
    }

    func test_上限を超えたらnilで_呼び出し側が従来の差分に戻る() {
        let a = (0..<5000).map { "a\($0)" }, b = (0..<5000).map { "b\($0)" }
        XCTAssertNil(MinimalDiff.ops(hs(a), hs(b)))
    }

    func test_1行だけ違う大きなファイルでも速い() {
        var a = (0..<200_000).map { "line \($0)" }
        let b = a
        a[100_000] = "changed"
        let t = Date()
        let ops = MinimalDiff.ops(hs(a), hs(b))
        XCTAssertNotNil(ops)
        XCTAssertLessThan(Date().timeIntervalSince(t), 2)
    }
}
