import AppKit

/// `git mergetool` から `--merge3 --wait` で起動されたときの状態。
/// このプロセスは、そのマージのためだけに起動されている。タブ（ウインドウ）を閉じたら終わり、
/// 解消して保存できていれば 0、そうでなければ 1 の終了コードで、git に結果を返す。
@MainActor
enum MergeToolRun {
    /// 待っているマージ。nil なら、普通の起動。
    static var pane: Merge3Pane?

    static var isWaiting: Bool { pane != nil }

    /// 終了の直前に呼ぶ。待っているときだけ、終了コードつきで終わる。
    static func exitIfWaiting() {
        guard let pane else { return }
        exit(pane.exitStatus)
    }
}
