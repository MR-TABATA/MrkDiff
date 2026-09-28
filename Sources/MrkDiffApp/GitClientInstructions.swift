import Foundation

/// Fork / Sourcetree 向けの手順文。**どちらも Custom 欄はあるが保存先が非公開**
/// （実行ファイルと引数を分けて入力する 2 欄の UI、というところまでは裏取り済み）なので、
/// 直接書き込まず、コピペしてもらう文面を見せる。
enum GitClientInstructions {
    static func text(for client: GitClient, executablePath: String) -> String {
        switch client {
        case .fork:
            return S.t(
                "Fork の環境設定 > Integration で Diff Tool を「Custom」にし、\n\n実行ファイル: \(executablePath)\n引数: $LOCAL $REMOTE\n\nと設定してください。",
                "In Fork's Preferences > Integration, set Diff Tool to “Custom”, then set:\n\nExecutable: \(executablePath)\nArguments: $LOCAL $REMOTE"
            )
        case .sourcetree:
            return S.t(
                "Sourcetree の環境設定 > Diff タブで External Diff Tool を「Custom」にし、\n\nDiff Command: \(executablePath)\nDiff Arguments: $LOCAL $REMOTE\n\nと設定してください。",
                "In Sourcetree's Preferences > Diff tab, set External Diff Tool to “Custom”, then set:\n\nDiff Command: \(executablePath)\nDiff Arguments: $LOCAL $REMOTE"
            )
        default:
            return ""
        }
    }

    /// 「コピー」ボタンで貼り付ける文字列（パス＋引数だけ。日英の説明文は含めない）。
    static func copyText(for client: GitClient, executablePath: String) -> String {
        "\(executablePath) $LOCAL $REMOTE"
    }
}
