import XCTest
@testable import MrkDiffApp

final class Merge3Tests: XCTestCase {
    private func m(_ b: String, _ a: String, _ t: String) -> Merge3 {
        func lines(_ s: String) -> [String] { s.isEmpty ? [] : s.split(separator: "\n", omittingEmptySubsequences: false).map(String.init) }
        return Merge3(base: lines(b), mine: lines(a), theirs: lines(t))
    }

    func test_変更が無ければ_全部そのまま() {
        let x = m("a\nb\nc", "a\nb\nc", "a\nb\nc")
        XCTAssertEqual(x.chunks.map(\.kind), [.stable])
        XCTAssertEqual(x.merged(), ["a", "b", "c"])
        XCTAssertFalse(x.hasConflict)
    }

    func test_離れた変更は_両方取り込む() {
        let x = m("a\nb\nc\nd\ne", "a\nB\nc\nd\ne", "a\nb\nc\nd\nE")
        XCTAssertEqual(x.merged(), ["a", "B", "c", "d", "E"])
        XCTAssertEqual(x.chunks.map(\.kind), [.stable, .mineOnly, .stable, .theirsOnly])
        XCTAssertFalse(x.hasConflict)
    }

    func test_同じ変更は_競合にしない() {
        let x = m("a\nb\nc", "a\nX\nc", "a\nX\nc")
        XCTAssertEqual(x.chunks.map(\.kind), [.stable, .same, .stable])
        XCTAssertEqual(x.merged(), ["a", "X", "c"])
    }

    func test_同じ行を違うように変えたら競合() {
        let x = m("a\nb\nc", "a\nX\nc", "a\nY\nc")
        XCTAssertEqual(x.conflictCount, 1)
        let i = x.conflictChunks[0]
        XCTAssertEqual(x.chunks[i].base, 1..<2)
        XCTAssertEqual(x.merged([i: .mine]), ["a", "X", "c"])
        XCTAssertEqual(x.merged([i: .theirs]), ["a", "Y", "c"])
        XCTAssertEqual(x.merged([i: .base]), ["a", "b", "c"])
        XCTAssertEqual(x.merged([i: .both]), ["a", "X", "Y", "c"])
        XCTAssertEqual(x.merged([i: .custom(["Z"])]), ["a", "Z", "c"])
    }

    func test_未解決の競合は_標準のマーカーで出る() {
        let x = m("a\nb\nc", "a\nX\nc", "a\nY\nc")
        XCTAssertEqual(x.merged(), ["a", "<<<<<<< MINE #1", "X", "=======", "Y", ">>>>>>> THEIRS #1", "c"])
    }

    func test_隣り合う行の変更は競合() {
        // 間に変わらない行が無いので、git・diff3 と同じく競合
        let x = m("a\nb\nc\nd", "a\nB\nc\nd", "a\nb\nC\nd")
        XCTAssertEqual(x.conflictCount, 1)
    }

    func test_間に1行あれば競合しない() {
        let x = m("a\nb\nc\nd\ne", "a\nB\nc\nd\ne", "a\nb\nc\nD\ne")
        XCTAssertFalse(x.hasConflict)
        XCTAssertEqual(x.merged(), ["a", "B", "c", "D", "e"])
    }

    func test_片方が削除_片方が別の行を変更() {
        let x = m("a\nb\nc\nd\ne", "a\nc\nd\ne", "a\nb\nc\nD\ne")
        XCTAssertFalse(x.hasConflict)
        XCTAssertEqual(x.merged(), ["a", "c", "D", "e"])
    }

    func test_片方が削除_片方が同じ行を変更は競合() {
        let x = m("a\nb\nc", "a\nc", "a\nB\nc")
        XCTAssertEqual(x.conflictCount, 1)
        let i = x.conflictChunks[0]
        XCTAssertEqual(x.merged([i: .mine]), ["a", "c"])
        XCTAssertEqual(x.merged([i: .theirs]), ["a", "B", "c"])
    }

    func test_同じ位置への挿入は_同じなら競合しない_違えば競合() {
        XCTAssertFalse(m("a\nb", "a\nN\nb", "a\nN\nb").hasConflict)
        XCTAssertEqual(m("a\nb", "a\nN\nb", "a\nM\nb").conflictCount, 1)
    }

    func test_空の元から_両方が足した() {
        let x = m("", "x", "y")
        XCTAssertEqual(x.conflictCount, 1)
        XCTAssertEqual(x.merged([x.conflictChunks[0]: .both]), ["x", "y"])
    }

    func test_先頭と末尾の変更() {
        let x = m("a\nb\nc", "A\nb\nc", "a\nb\nC")
        XCTAssertEqual(x.merged(), ["A", "b", "C"])
    }

    func test_塊の行の範囲は_元_自分_相手のそれぞれの全体をおおう() {
        let x = m("a\nb\nc\nd", "a\nB1\nB2\nc\nd", "a\nb\nc\nd\ne")
        XCTAssertEqual(x.chunks.last?.base.upperBound, 4)
        XCTAssertEqual(x.chunks.last?.mine.upperBound, 5)
        XCTAssertEqual(x.chunks.last?.theirs.upperBound, 5)
        XCTAssertEqual(x.chunks.first?.base.lowerBound, 0)
        // 各側の塊の範囲をつないだものが、その側の全体になる
        XCTAssertEqual(x.chunks.flatMap { Array(x.mine[$0.mine]) }, x.mine)
        XCTAssertEqual(x.chunks.flatMap { Array(x.theirs[$0.theirs]) }, x.theirs)
        XCTAssertEqual(x.chunks.flatMap { Array(x.base[$0.base]) }, x.base)
    }
}

/// `git merge-file` を物差しにした照合。行がすべて異なれば、diff の結果は 1 通りに決まるので、
/// 独自の塊分けと git の結果が、一致するはず。
final class Merge3OracleTests: XCTestCase {

    private struct Rng: RandomNumberGenerator {
        var s: UInt64
        mutating func next() -> UInt64 {
            s &+= 0x9E3779B97F4A7C15
            var z = s
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    private func edit(_ base: [String], _ rng: inout Rng, tag: String, shared: [String]) -> [String] {
        var out = base
        var n = 0
        for _ in 0..<Int.random(in: 0...3, using: &rng) {
            guard !out.isEmpty else { break }
            let at = Int.random(in: 0..<out.count, using: &rng)
            switch Int.random(in: 0..<4, using: &rng) {
            case 0: out.remove(at: at)
            case 1: out[at] = "\(tag)-chg-\(n)"
            case 2: out.insert("\(tag)-ins-\(n)", at: at)
            default:   // 相手と同じ文字列を使う（同じ変更の判定を試す）
                out[at] = shared[Int.random(in: 0..<shared.count, using: &rng)]
            }
            n += 1
        }
        return out
    }

    private func git(_ args: [String], in dir: URL) -> (code: Int32, out: String)? {
        guard let path = ["/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"].first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.currentDirectoryURL = dir
        p.environment = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_SYSTEM": "/dev/null", "HOME": dir.path, "PATH": "/usr/bin:/bin"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = Pipe()
        guard (try? p.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func test_git_merge_fileと_競合の有無_自分を選んだ結果_相手を選んだ結果が一致する() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-merge3-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        guard git(["--version"], in: dir) != nil else { throw XCTSkip("git が無い") }

        var rng = Rng(s: 20261115)
        var conflicts = 0, clean = 0
        // 既定は 40 組（git を 3 回起こすので、1 組が約 0.25 秒）。念入りに見るときは MRKDIFF_ORACLE_ROUNDS=300 など。
        let rounds = ProcessInfo.processInfo.environment["MRKDIFF_ORACLE_ROUNDS"].flatMap(Int.init) ?? 40
        for round in 0..<rounds {
            let n = Int.random(in: 1...14, using: &rng)
            let base = (0..<n).map { "L\($0)" }
            let shared = ["S1", "S2"]
            let mine = edit(base, &rng, tag: "m", shared: shared)
            let theirs = edit(base, &rng, tag: "t", shared: shared)
            func write(_ name: String, _ lines: [String]) throws {
                try (lines.map { $0 + "\n" }.joined()).write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8)
            }
            try write("base", base); try write("mine", mine); try write("theirs", theirs)

            let x = Merge3(base: base, mine: mine, theirs: theirs)
            let context = "round \(round)\nbase=\(base)\nmine=\(mine)\ntheirs=\(theirs)\nchunks=\(x.chunks)"
            func run(_ flag: String) -> (code: Int32, lines: [String])? {
                guard let r = git(["merge-file", "-p", flag, "mine", "base", "theirs"], in: dir) else { return nil }
                return (r.code, r.out.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init))
            }
            // --ours / --theirs は競合を解決してしまうので、終了コードは 0。競合の有無は、フラグ無しの実行で見る。
            guard let plain = git(["merge-file", "-p", "mine", "base", "theirs"], in: dir),
                  let ours = run("--ours"), let their = run("--theirs") else { throw XCTSkip("git merge-file が動かない") }
            XCTAssertEqual(x.hasConflict, plain.code > 0, "競合の有無が違う\n" + context)
            let all = Dictionary(uniqueKeysWithValues: x.conflictChunks.map { ($0, Merge3.Resolution.mine) })
            let allT = Dictionary(uniqueKeysWithValues: x.conflictChunks.map { ($0, Merge3.Resolution.theirs) })
            XCTAssertEqual(x.merged(all), ours.lines, "自分を選んだ結果が違う\n" + context)
            XCTAssertEqual(x.merged(allT), their.lines, "相手を選んだ結果が違う\n" + context)
            if x.hasConflict { conflicts += 1 } else { clean += 1 }
        }
        XCTAssertGreaterThan(conflicts, 3, "競合する組が、十分に試されていない")
        XCTAssertGreaterThan(clean, 3, "競合しない組が、十分に試されていない")
    }

    /// 末尾の改行の有無は、`git merge-file` と同じく、違う行として扱う（`foo` と `foo⏎`）。
    func test_末尾改行の有無は_違う行() {
        let noEOL = Merge3.noEOL
        // 自分は末尾の改行を足した（`foo` → `foo⏎`）。相手は変えない。取り込まれる（競合にしない）。
        let x = Merge3(base: ["a", "foo" + noEOL], mine: ["a", "foo"], theirs: ["a", "foo" + noEOL])
        XCTAssertFalse(x.hasConflict)
        XCTAssertEqual(x.merged(), ["a", "foo"])
        // 両方が、違うようにした（片方は改行あり、片方は別の文字）。競合
        let y = Merge3(base: ["a", "foo" + noEOL], mine: ["a", "foo"], theirs: ["a", "bar" + noEOL])
        XCTAssertTrue(y.hasConflict)
        // 文章にしたとき、印のある最後の行には、改行を付けない
        XCTAssertEqual(Merge3.text(from: ["a", "foo" + noEOL]), "a\nfoo")
        XCTAssertEqual(Merge3.text(from: ["a", "foo"]), "a\nfoo\n")
    }
}
