import Foundation

/// ファイルの git の履歴（読み取りだけ）。`git log --follow` と `git show`。
///
/// - **git が無い環境で、呼ぶだけでインストールの画面が出ないようにする。** `/usr/bin/git` は、
///   コマンドラインツールが無いと、その画面を出す。実体が見つかったときだけ呼ぶ。
/// - ユーザーの git 設定（`~/.gitconfig`）は読まない（どんな設定でも、同じ結果になるように）。
enum GitHistory {

    struct Entry: Equatable {
        let hash: String
        let author: String
        let date: Date
        let subject: String
        /// その版での、リポジトリの根からのパス（改名を追うので、版ごとに違いうる）。
        let path: String

        var shortHash: String { String(hash.prefix(8)) }
    }

    // MARK: - git の実体

    /// 使える git。見つからなければ nil（その場合、履歴は出さない。何も呼ばない）。
    static func locate(fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                       commandLineToolsInstalled: () -> Bool = GitHistory.commandLineToolsInstalled) -> URL? {
        for path in ["/opt/homebrew/bin/git", "/usr/local/bin/git",
                     "/Library/Developer/CommandLineTools/usr/bin/git",
                     "/Applications/Xcode.app/Contents/Developer/usr/bin/git"] where fileExists(path) {
            return URL(fileURLWithPath: path)
        }
        // /usr/bin/git は、コマンドラインツールがあるときだけ（無いと、インストールの画面が出る）。
        if fileExists("/usr/bin/git"), commandLineToolsInstalled() { return URL(fileURLWithPath: "/usr/bin/git") }
        return nil
    }

    static func commandLineToolsInstalled() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/xcode-select")
        p.arguments = ["-p"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit(); return p.terminationStatus == 0 } catch { return false }
    }

    // MARK: - 実行

    /// git を実行して、標準出力を返す。失敗（終了コード 0 以外・起動できない）は nil。
    static func run(_ args: [String], in directory: URL, git: URL? = locate(), timeout: TimeInterval = 15) -> Data? {
        runDetailed(args, in: directory, git: git, timeout: timeout).data
    }

    /// `run` と同じ。失敗したときは、**理由**（標準エラーの先頭、時間切れ、起動できない）も返す。
    static func runDetailed(_ args: [String], in directory: URL, git: URL? = locate(),
                            timeout: TimeInterval = 15) -> (data: Data?, failure: String?) {
        guard let git else { return (nil, "git が見つかりません") }
        let p = Process()
        p.executableURL = git
        p.arguments = ["-c", "core.quotepath=false", "-c", "core.pager=cat"] + args
        p.currentDirectoryURL = directory
        // GIT_DIR・GIT_WORK_TREE・GIT_INDEX_FILE など、呼び出し元（git mergetool・フック）の環境を引き継がない
        // （引き継ぐと、どのファイルの履歴も、呼び出し元のリポジトリを見てしまう）。
        var env = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"          // 利用者の設定を読まない
        env["GIT_CONFIG_SYSTEM"] = "/dev/null"
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"                 // 読むだけで、ロックを取らない
        env["LC_ALL"] = "C"
        p.environment = env
        let out = Pipe()
        let err = Pipe()
        p.standardOutput = out
        p.standardError = err     // 失敗の理由（所有者の検査・壊れたリポジトリなど）を、画面に出せるように読む
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return (nil, "git を起動できません: \(error.localizedDescription)") }
        // 出力が大きいと、読まないとパイプが詰まる。標準出力も標準エラーも、読みながら待つ。
        var data = Data(), errData = Data()
        let reader = DispatchQueue(label: "mrkdiff.git.read", attributes: .concurrent)
        let group = DispatchGroup()
        group.enter()
        reader.async { data = out.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        group.enter()
        reader.async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        if p.isRunning {
            p.terminate()
            _ = group.wait(timeout: .now() + 1)
            return (nil, "時間切れ（\(Int(max(1, timeout.rounded(.up)))) 秒）")
        }
        group.wait()
        if p.terminationStatus == 0 { return (data, nil) }
        let first = String(decoding: errData, as: UTF8.self).split(separator: "\n").first.map(String.init) ?? ""
        return (nil, first.isEmpty ? "git が終了コード \(p.terminationStatus) で終わりました" : String(first.prefix(200)))
    }

    /// そのファイルが入っているリポジトリの根（無ければ nil）。
    static func repoRoot(for file: URL, git: URL? = locate()) -> URL? {
        guard let data = run(["rev-parse", "--show-toplevel"], in: file.deletingLastPathComponent(), git: git),
              let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return URL(fileURLWithPath: text)
    }

    /// ファイルの履歴（新しい順）。改名も追う。
    static func entries(for file: URL, limit: Int = 200, git: URL? = locate()) -> [Entry] {
        entriesChecked(for: file, limit: limit, git: git) ?? []
    }

    /// `entries` と同じ。ただし、git が失敗したとき（時間切れ・所有者の検査・起動できない）は nil
    /// （「履歴が無い」と「読めなかった」を、区別するため）。
    /// `--cc` は、**競合を解消したマージコミット**（両方の親と違う内容）を拾うため。無いと、いちばん知りたい版が落ちる。
    static func entriesChecked(for file: URL, limit: Int = 200, git: URL? = locate()) -> [Entry]? {
        try? entriesResult(for: file, limit: limit, git: git).get()
    }

    struct Failure: Error, Equatable { let reason: String }

    /// `entriesChecked` と同じ。失敗したときは、**理由つき**で返す（画面に「なぜ読めなかったか」を出すため）。
    static func entriesResult(for file: URL, limit: Int = 200, git: URL? = locate()) -> Result<[Entry], Failure> {
        let dir = file.deletingLastPathComponent()
        let args = ["log", "--follow", "--name-only", "--cc", "-n", String(limit),
                    "--format=%x1e%H%x1f%an%x1f%aI%x1f%s", "--", file.lastPathComponent]
        guard let git else { return .failure(Failure(reason: "git が見つかりません")) }
        let result = runDetailed(args, in: dir, git: git)
        guard let data = result.data, let text = String(data: data, encoding: .utf8) else {
            // コミットが 1 つも無いリポジトリでは、log が失敗する。それは「履歴なし」で、「読めなかった」ではない。
            if repoRoot(for: file, git: git) != nil, run(["rev-parse", "--verify", "-q", "HEAD"], in: dir, git: git) == nil { return .success([]) }
            return .failure(Failure(reason: result.failure ?? "出力を読めません"))
        }
        return .success(parse(text))
    }

    /// 版の中身。
    static func content(of entry: Entry, in root: URL, git: URL? = locate()) -> Data? {
        run(["show", "\(entry.hash):\(entry.path)"], in: root, git: git)
    }

    // MARK: - 解析（画面にも git にも依らない）

    /// `entries` の出力を読む。1 件は、`\u{1e}` ＋ ハッシュ・作者・日付・件名（`\u{1f}` 区切り）＋ 改行 ＋ パス。
    /// 壊れた行（欄が足りない・日付が読めない・パスが無い）は、黙って落とさず、その 1 件だけ飛ばす。
    static func parse(_ output: String) -> [Entry] {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime]
        var out: [Entry] = []
        for chunk in output.split(separator: "\u{1e}", omittingEmptySubsequences: true) {
            var lines = chunk.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard !lines.isEmpty else { continue }
            let header = lines.removeFirst().split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard header.count >= 4, let date = iso.date(from: header[2]) else { continue }
            guard let path = lines.first(where: { !$0.isEmpty }) else { continue }
            out.append(Entry(hash: header[0], author: header[1], date: date,
                             subject: header[3...].joined(separator: "\u{1f}"), path: path))
        }
        return out
    }
}
