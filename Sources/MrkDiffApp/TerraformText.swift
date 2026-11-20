import Foundation
import MrDiffCore

/// Terraform の state / plan を、**秘密を伏せた**左右の文章にする。
///
/// MrkDiff は、JSON を整形し直して 2 画面で比べる。tfstate は JSON なので、そのままだとパスワード・秘密鍵・
/// トークンが**画面にも履歴にも平文で出る**（実機で確認した）。そこで、Terraform の state / plan と判定できた
/// ときだけ、公開コア（`MrDiffCore`）の `compareTerraform` を通し、資源（`aws_db_instance.main`）の単位で、
/// 秘密は値を持たない印にして、左右の文章へ直す。それを、いつもの 2 画面のテキスト表示に載せる。
///
/// - 秘密の値は、**常に伏せる**（`showSecrets` を、この画面は、渡さない）。
/// - 履歴（Diff Time Machine）にも、中身を残さない（呼び出し側。`Loaded.terraform` は、中身を持たせない）。
/// - **片方だけ** Terraform のときは、比べずに断る。普通の JSON の経路に落ちると、Terraform 側の秘密が出るため
///   （CLI の `mrdiff` と同じ判断）。
enum TerraformText {
    struct Result {
        let left: String
        let right: String
        /// 伏せた値の数（要約に出す）。
        let hidden: Int
    }

    /// 片方だけが Terraform、または state と plan の取り合わせ。
    struct MixedError: LocalizedError {
        var errorDescription: String? { S.terraformMixed }
    }

    /// 資源が 1 つも無い state / plan（履歴の「最初の版より前：空」と比べるための、空の側）。
    private static func emptyDocument(_ kind: TerraformKind) -> Data {
        switch kind {
        case .state: return Data(#"{"version":4,"terraform_version":"0","resources":[]}"#.utf8)
        case .plan:  return Data(#"{"format_version":"1.2","terraform_version":"0","resource_changes":[]}"#.utf8)
        }
    }

    /// Terraform の state / plan の**候補**か（安い判定）。最初の空白でない 1 バイトが `{` で、中に
    /// `"terraform_version"` がある。普通の JSON・テキスト・バイナリで、全体を JSON として読まないための入口
    /// （`parseTerraform` も、同じ確認を先にしているが、ここで先に落とせば、呼び出しの手前で済む）。
    static func looksLikeTerraform(_ data: Data) -> Bool {
        guard let first = data.first(where: { $0 != 0x20 && $0 != 0x0A && $0 != 0x0D && $0 != 0x09 }),
              first == UInt8(ascii: "{") else { return false }
        return data.range(of: Data("\"terraform_version\"".utf8)) != nil
    }

    /// 両方が Terraform ならその文章を返す。**どちらも違えば nil**（普通の JSON の経路へ）。
    /// 片方だけ、または種類（state / plan）が違うなら、`MixedError`。
    ///
    /// `emptyMeansNone`: 履歴のプレビュー用。片側が**空**（最初の版より前）で、もう片側が Terraform なら、
    /// 空を「資源が無い」ものとして比べる（全部が、足された・消えたになる。属性は出さない）。
    static func compare(_ da: Data, _ db: Data, emptyMeansNone: Bool = false) throws -> Result? {
        // どちらも候補でなければ、解析せずに、普通の経路へ（大きな JSON を、二重に読まない）。
        let candA = looksLikeTerraform(da), candB = looksLikeTerraform(db)
        if !candA && !candB { return nil }
        // 候補のときだけ解析する。解析した結果は、使い回す（同じデータを、2 回読まない）。
        var ta = candA ? parseTerraform(da) : nil
        var tb = candB ? parseTerraform(db) : nil
        // 履歴のプレビュー: 片側が空（最初の版より前）で、もう片側が Terraform なら、空は「資源が無い」ものとして比べる。
        if emptyMeansNone {
            if da.isEmpty, let kind = tb?.kind { ta = parseTerraform(emptyDocument(kind)) }
            else if db.isEmpty, let kind = ta?.kind { tb = parseTerraform(emptyDocument(kind)) }
        }
        if ta == nil && tb == nil { return nil }
        guard let a = ta, let b = tb, a.kind == b.kind else { throw MixedError() }
        let d = compareTerraform(a, b)   // showSecrets は既定の false のまま
        let (l, r) = texts(d)
        return Result(left: l, right: r, hidden: d.hiddenCount)
    }

    /// 左右の文章。変わった資源は両側に見出しを出し、変わった属性を 1 行ずつ。片側にしか無い行は、
    /// 足された・消えた属性として、いつもの diff が塗る。秘密は値を持たない 1 行（種類だけ違う文言）。
    static func texts(_ d: TerraformDiff) -> (String, String) {
        var left: [String] = [], right: [String] = []
        let root = S.terraformRoot
        for row in d.rows {
            switch row.status {
            case .removed:
                left.append("- \(row.address)")
            case .added:
                right.append("+ \(row.address)")
            case .changed:
                left.append("~ \(row.address)")
                right.append("~ \(row.address)")
                if d.kind == .plan, row.actionsA != row.actionsB {
                    left.append("    \(S.terraformActions): \((row.actionsA ?? []).joined(separator: "+"))")
                    right.append("    \(S.terraformActions): \((row.actionsB ?? []).joined(separator: "+"))")
                }
                for c in row.changes {
                    let label = c.path.isEmpty ? root : c.path
                    if c.sensitive {
                        switch c.kind {
                        case .added:   right.append("    \(label): \(S.terraformSecretAdded)")
                        case .removed: left.append("    \(label): \(S.terraformSecretRemoved)")
                        case .changed:
                            left.append("    \(label): \(S.terraformSecret)")
                            right.append("    \(label): \(S.terraformSecretChanged)")
                        }
                        continue
                    }
                    switch c.kind {
                    case .added:
                        right.append("    \(label): \(c.after.map { shortDescription($0, maxLength: 160) } ?? "")")
                    case .removed:
                        left.append("    \(label): \(c.before.map { shortDescription($0, maxLength: 160) } ?? "")")
                    case .changed:
                        left.append("    \(label): \(c.before.map { shortDescription($0, maxLength: 160) } ?? "?")")
                        right.append("    \(label): \(c.after.map { shortDescription($0, maxLength: 160) } ?? "?")")
                    }
                }
            }
            left.append(""); right.append("")   // 資源の区切り（両側に同じだけ入れて、行の対応を保つ）
        }
        return (left.joined(separator: "\n"), right.joined(separator: "\n"))
    }
}
