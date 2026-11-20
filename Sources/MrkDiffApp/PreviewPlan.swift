import Foundation

/// 履歴・Time Machine の過去の版を、**何として比べるか**の振り分け（画面に依らない）。
///
/// 過去の版は、`showPreview`（履歴のプレビュー）を通る。ここで、Terraform の state / plan を見分けないと、
/// 過去の版に残っている秘密が、ふつうの JSON として画面に出る（実機で確認した）。画面から切り離してあるのは、
/// 「Terraform を、バイナリ・普通のテキストより先に見分けること」「片方だけのときは断ること」を、直接テストで守るため。
enum PreviewPlan: Equatable {
    /// Terraform の state / plan。秘密を伏せた左右の文章。`hidden` は、伏せた数。
    case terraform(left: String, right: String, hidden: Int)
    /// 片方だけ Terraform（または state と plan の取り合わせ）。比べずに、断る。
    case refused(reason: String)
    case binary
    case text

    static func decide(left da: Data, right db: Data, isBinary: (Data, Data) -> Bool) -> PreviewPlan {
        do {
            if let tf = try TerraformText.compare(da, db, emptyMeansNone: true) {
                return .terraform(left: tf.left, right: tf.right, hidden: tf.hidden)
            }
        } catch {
            return .refused(reason: error.localizedDescription)
        }
        return isBinary(da, db) ? .binary : .text
    }
}

/// 履歴（`history.db`）へ、ファイルの中身を送ってよい種類か。
/// **Terraform だけ、送らない。** 呼び出し側（`Loaded`）は、種類を、この関数に渡して決める。
enum HistoryPolicy {
    enum Kind { case hex, text, image, pdf, docx, terraform, sqlite, list, font }

    /// 中身を送らない種類: Terraform（秘密）と SQLite（行のデータが入りうる）。
    static func keepsContentsOutOfHistory(_ kind: Kind) -> Bool {
        kind == .terraform || kind == .sqlite
    }
}

/// 2 つのテキストを比べる入口での、最初の振り分け（画面に依らない）。
/// **Terraform を、JSON の整形より前に見分ける**。順序が入れ替わると、tfstate が普通の JSON として開かれ、
/// パスワードが画面に平文で出る（元の不具合）。この順序は、ここで固定して、テストで守る。
enum CompareEntry: Equatable {
    /// Terraform の state / plan。秘密を伏せた文章。
    case terraform(left: String, right: String, hidden: Int)
    /// 片方だけ Terraform など。比べずに断る（理由）。
    case refused(reason: String)
    /// Terraform ではない。これまでの経路（JSON/YAML の整形・普通のテキスト）へ。
    case ordinary

    static func decide(_ da: Data, _ db: Data) -> CompareEntry {
        do {
            if let tf = try TerraformText.compare(da, db) {
                return .terraform(left: tf.left, right: tf.right, hidden: tf.hidden)
            }
        } catch {
            return .refused(reason: error.localizedDescription)
        }
        return .ordinary
    }
}
