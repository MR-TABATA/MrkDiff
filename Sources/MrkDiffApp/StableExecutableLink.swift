import Foundation

/// **Fork / Sourcetree はコマンドをシェル経由で組み立てて実行しており、パスにスペースが
/// あると単語分割されて起動に失敗する**（実機で確認済み：旧アプリ名 `MrkDiff Hex.app` の "Hex" の前の
/// スペースで壊れ、スペース無しのシンボリックリンクに向けると直った）。
/// git 本体（`GitConfigTool`）は cmd 文字列をこちらで引用符付きで組むので影響しない
/// ── 影響するのは、ユーザーが素のパスをそのまま貼り付ける Fork / Sourcetree の
/// Command 欄だけ。旧アプリ名は "MrkDiff Hex"（スペース入り）だった。いまは `MrkDiff.app` だが、
/// 置き場所にスペースがあれば（例: "My Apps" フォルダ）同じ問題が起きる。しかも、すでに Fork /
/// Sourcetree の Command 欄に**このリンクのパスを貼った人**がいるので、仕組みも、リンクの場所
/// （`~/.mrkdiffhex/mrkdiff`）も、**変えない**（改名してもフォルダ名 `.mrkdiffhex` は、そのまま）。
///
/// 対策＝**スペースを含まない安定した場所にシンボリックリンクを張り、案内文はそちらを指す**。
/// `~/Library/Application Support/...` は "Application Support" 自体にスペースがあるので使えない。
/// ホームディレクトリ直下の隠しフォルダにする。
enum StableExecutableLink {
    static let directoryName = ".mrkdiffhex"
    static let linkName = "mrkdiff"

    static func standardDirectory(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser.appendingPathComponent(directoryName)
    }

    /// `directory/linkName` に `target` へのシンボリックリンクを作る（既にあれば張り直す）。
    /// 戻り値はリンクのパス。
    @discardableResult
    static func ensure(target: String, directory: URL, fileManager: FileManager = .default) throws -> String {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let link = directory.appendingPathComponent(linkName)
        if let existing = try? fileManager.destinationOfSymbolicLink(atPath: link.path), existing == target {
            return link.path
        }
        try? fileManager.removeItem(at: link)
        try fileManager.createSymbolicLink(atPath: link.path, withDestinationPath: target)
        return link.path
    }

    static func ensureStandard(target: String, fileManager: FileManager = .default) throws -> String {
        try ensure(target: target, directory: standardDirectory(fileManager: fileManager), fileManager: fileManager)
    }
}
