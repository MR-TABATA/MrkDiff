import Foundation
import MrDiffCore

/// JSON/YAML の構造差分（`StructuredDiff`）を `ListPane` が読める形（`TreeDiff.Row`）へ写す。
/// **判定はしない** ―― `StructuredDiff` が出した `path` と `kind` をそのまま運ぶだけ。
///
/// `ListPane` はもともとフォルダ・zip の一覧（パス＋状態）を見せる表で、その状態の意味は
/// 「左だけ（`onlyLeft`）＝手元にあって相手に無い」「右だけ（`onlyRight`）＝相手にあって
/// 手元に無い」。JSON/YAML の「削除（A にあって B に無い）」「追加（B にあって A に無い）」は
/// 同じ形なので、表を新しく作らずここで写すだけで済む。
public func structuredRows(_ diff: StructuredDiff) -> TreeDiff {
    TreeDiff(rows: diff.changes.map { change in
        let status: TreeDiff.Status
        switch change.kind {
        case .changed: status = .changed
        case .removed: status = .onlyLeft
        case .added:   status = .onlyRight
        }
        // 空パスは「文書そのものの種類が変わった」（配列 ⇄ オブジェクト等）。
        // 表示用の言い替え（"(root)" 相当）は ListPane 側でやる ── ここは純関数のまま。
        return TreeDiff.Row(path: change.path, status: status)
    })
}
