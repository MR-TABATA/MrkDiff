import Foundation

/// `git config --global` への difftool 登録。**設定ファイルを自分でパース/編集しない**──
/// git のコマンドに全部やらせるので、書式が変わっても壊れない。
/// コマンドライン git 本体・Gitfox・GitKraken（いずれも `diff.tool` を見に行く）が対象。
enum GitConfigTool {
    static let toolName = "mrkdiff"

    /// 実行ファイルのパスから、`difftool.<name>.cmd` に入れるコマンド文字列を作る。
    /// スペースを含むパス（`.app` は大抵ある）に対応するため二重引用符で囲む。
    static func commandString(executablePath: String) -> String {
        let escaped = executablePath.replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\" \"$LOCAL\" \"$REMOTE\""
    }

    /// 見つかった git バイナリのパス。無ければ nil（呼び出し側は書き込みを諦める）。
    static var gitPath: String? {
        GitClientDetector.gitCandidatePaths.first { FileManager.default.fileExists(atPath: $0) }
    }

    // MARK: - mergetool（3-way マージ）

    /// `mergetool.mrkdiff.cmd` に入れるコマンド。`--wait` は、ウインドウを閉じるまで終わらず、
    /// 解消して保存できていれば 0、そうでなければ 1 で終わる（`trustExitCode` と組で使う）。
    static func mergeCommandString(executablePath: String) -> String {
        let escaped = executablePath.replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\" --merge3 --wait \"$LOCAL\" \"$BASE\" \"$REMOTE\" \"$MERGED\""
    }

    static func currentMergeTool() -> String? {
        guard let output = run(["config", "--global", "--get", "merge.tool"]) else { return nil }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 自分を `merge.tool` として登録する。終了コードを信用させる（`trustExitCode`）。
    /// 途中で失敗したら、書いた設定を**元に戻す**（`trustExitCode` だけ書けないと、git は MrkDiff を呼ぶのに、
    /// 終了コードを信用せず、競合マーカーが残ったファイルを、解消済みにしかねない）。元の `merge.tool` も戻す。
    /// `check` は git の実行（試験で差し替える）。
    @discardableResult
    static func registerMerge(executablePath: String,
                              current: () -> String? = { currentMergeTool() },
                              check: ([String]) -> Bool = { runChecked($0) }) -> Bool {
        registerMergeDetailed(executablePath: executablePath, current: current, check: check) == .registered
    }

    /// 登録の結果。巻き戻しまで失敗したときは、**一部の設定が残っている**ので、`.partiallyRegistered` で、画面に、そう伝える。
    enum MergeRegistration: Equatable {
        case registered
        case failedAndRolledBack
        case partiallyRegistered(String)     // 巻き戻せなかった設定（残っているもの）
        case noExecutable                    // 実行ファイルの場所が分からない（空のコマンドは、登録しない）
    }

    static func registerMergeDetailed(executablePath: String,
                                      current: () -> String? = { currentMergeTool() },
                                      check: ([String]) -> Bool = { runChecked($0) }) -> MergeRegistration {
        // 空のパスのまま登録すると、git は、存在しないコマンドを呼んで失敗し、原因が分からない。登録しない。
        guard !executablePath.isEmpty else { return .noExecutable }
        let previous = current()
        let steps = [["config", "--global", "merge.tool", toolName],
                     ["config", "--global", "mergetool.\(toolName).cmd", mergeCommandString(executablePath: executablePath)],
                     ["config", "--global", "mergetool.\(toolName).trustExitCode", "true"]]
        for step in steps where !check(step) {
            // 巻き戻しの結果は、捨てない。失敗したものは、残っている設定として、呼び出し側に伝える。
            var leftover: [String] = []
            if !check(["config", "--global", "--remove-section", "mergetool.\(toolName)"]) { leftover.append("mergetool.\(toolName)") }
            let restored = (previous != nil && previous != toolName)
                ? check(["config", "--global", "merge.tool", previous!])      // 上書きしかけた、元のツール
                : check(["config", "--global", "--unset", "merge.tool"])
            if !restored { leftover.append("merge.tool") }
            return leftover.isEmpty ? .failedAndRolledBack : .partiallyRegistered(leftover.joined(separator: ", "))
        }
        return .registered
    }

    /// 自分の登録を外す。**自分が登録していたときだけ** `merge.tool` を消す。
    static func unregisterMerge() {
        if currentMergeTool() == toolName {
            _ = run(["config", "--global", "--unset", "merge.tool"])
        }
        _ = run(["config", "--global", "--remove-section", "mergetool.\(toolName)"])
    }

    /// 今のグローバル設定にある `diff.tool`。未設定なら nil。
    static func currentDiffTool() -> String? {
        guard let output = run(["config", "--global", "--get", "diff.tool"]) else { return nil }
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 自分を `diff.tool` として登録する。git が見つからない・コマンドが失敗したら false。
    @discardableResult
    static func register(executablePath: String) -> Bool {
        guard runChecked(["config", "--global", "diff.tool", toolName]) else { return false }
        return runChecked(["config", "--global", "difftool.\(toolName).cmd", commandString(executablePath: executablePath)])
    }

    /// 自分の登録を外す。**自分が登録していたときだけ** `diff.tool` を消す
    /// （他のツールが後から設定し直していたら、それを消さない）。
    static func unregister() {
        if currentDiffTool() == toolName {
            _ = run(["config", "--global", "--unset", "diff.tool"])
        }
        _ = run(["config", "--global", "--remove-section", "difftool.\(toolName)"])
    }

    // MARK: - 実行

    private static func runChecked(_ args: [String]) -> Bool {
        guard let git = gitPath else { return false }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: git)
        p.arguments = args
        do {
            try p.run()
            p.waitUntilExit()
            return p.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// 標準出力を返す（失敗や git 未検出なら nil。空文字と未設定を区別しない＝呼び出し側で trim して見る）。
    private static func run(_ args: [String]) -> String? {
        guard let git = gitPath else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: git)
        p.arguments = args
        let stdout = Pipe()
        p.standardOutput = stdout
        p.standardError = Pipe()
        do {
            try p.run()
            let data = stdout.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            return String(data: data, encoding: .utf8)
        } catch {
            return nil
        }
    }
}
