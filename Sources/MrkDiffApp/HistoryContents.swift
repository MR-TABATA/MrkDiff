import Foundation

/// 履歴（Diff Time Machine）へ送る、ファイルの中身の選び方。
///
/// 比べるたびに、2 つのファイルの中身が、手元の `history.db` に保存される（上限の大きさまで）。
/// **秘密が入りうる種類**（いまは Terraform の state / plan）は、中身を送らない。ディスクから読み直すこともしない
/// （`keepOut`）。実機で、tfstate のパスワードが、画面にも履歴にも平文で出ていたことへの手当て。
enum HistoryContents {
    /// 履歴へ送る中身。送らないときは nil。
    /// - `keepOut`: 秘密が入りうる種類。常に nil（`raw` があっても、ファイルが読めても）。
    /// - `raw`: 読み込みで手に入った中身。上限（`limit`）以内ならそれを送る。
    /// - `raw` が無いとき: ファイルの大きさが上限以内なら、読み直して送る。
    static func data(raw: Data?, keepOut: Bool, limit: Int64, file: URL) -> Data? {
        if keepOut { return nil }
        if let raw { return Int64(raw.count) <= limit ? raw : nil }
        if let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize, Int64(size) <= limit {
            return try? Data(contentsOf: file)
        }
        return nil
    }
}
