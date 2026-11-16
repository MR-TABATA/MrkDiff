import Foundation
import MrDiffCore

/// フォルダ比較で、チェックを入れた行を「どの向きで写すか」と、適用の中身（画面に依らない）。
///
/// 向きは、行の状態で決まる:
/// - 左だけ → 左から右へ。右だけ → 右から左へ。
/// - 違う → **新しいほうから古いほうへ**（更新日時で決める）。日時が同じ（または不明）なら、向きを決められないので、
///   チェックできない（どちらが正しいかを、機械が決めない）。
enum FolderPlan {

    enum Direction: Equatable {
        case leftToRight, rightToLeft
    }

    struct Item: Equatable {
        let path: String
        let direction: Direction
        /// 書き込み先に、すでに同名のファイルがある（上書きになる）。
        let overwrites: Bool
    }

    /// 日時の差が、これ以内なら、同じとみなす（`FolderFacts.dateTolerance`）。
    static func direction(status: TreeDiff.Status, left: FileFacts?, right: FileFacts?) -> Direction? {
        switch status {
        case .identical: return nil
        case .onlyLeft: return .leftToRight
        case .onlyRight: return .rightToLeft
        case .changed:
            switch FolderFacts.emphasis(left: left, right: right).newerDate {
            case .left?: return .leftToRight
            case .right?: return .rightToLeft
            case nil: return nil
            }
        }
    }

    /// 確認に出す要約（先頭から `limit` 件。残りは「ほか N 件」）。
    static func summary(_ items: [Item], limit: Int = 10) -> String {
        let overwrites = items.filter(\.overwrites).count
        var lines = items.prefix(limit).map { item -> String in
            let arrow = item.direction == .leftToRight ? "→" : "←"
            return "\(arrow)  \(item.path)" + (item.overwrites ? S.t("（上書き）", " (overwrite)") : "")
        }
        if items.count > limit { lines.append(S.t("…ほか \(items.count - limit) 件", "… and \(items.count - limit) more")) }
        let head = overwrites > 0
            ? S.t("\(overwrites) 件は、同名のファイルを上書きします。上書きした内容は、元に戻せません。\n\n",
                  "\(overwrites) file(s) will overwrite existing files. Overwritten content cannot be restored.\n\n")
            : ""
        return head + lines.joined(separator: "\n")
    }

    /// 実際に写す。失敗したものは、理由つきで返す（途中で止めず、残りは続ける）。
    /// 書き込みは `FolderSync.copy`（根の外へ出る・リンク・ディレクトリの上書きを拒む）を通す。
    @discardableResult
    static func execute(_ items: [Item], left: URL, right: URL) -> [String] {
        var failures: [String] = []
        for item in items {
            let (from, to) = item.direction == .leftToRight ? (left, right) : (right, left)
            do { try FolderSync.copy(relative: item.path, from: from, to: to) }
            catch { failures.append("\(item.path): \(error.localizedDescription)") }
        }
        return failures
    }
}
