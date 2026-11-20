import Foundation
import MrDiffCore

/// SQLite のファイルを、**スキーマだけ**を比べて、左右の文章にする。
///
/// MrkDiff は、SQLite のファイルを、いままでバイナリとして 16 進で並べていた。テーブルや列が増えた・減ったのか、
/// 行が変わっただけなのかは、そこからは読めない。公開コア（`MrDiffCore`）の `compareSQLiteSchemas` で、スキーマ
/// （テーブル・列・索引・ビュー・トリガ）の違いだけを言い、**行のデータは、読まない・比べない・画面に出さない**。
///
/// - 読み取り専用で開く（`immutable=1&mode=ro`）。`-wal` / `-shm` / ジャーナルを、相手のフォルダに作らない。
/// - **ファイルの場所から**読む（SQLite は、メモリ上のデータからは開けない）。そのため、場所の無い過去の版
///   （git の履歴・Time Machine のプレビュー）は、対象にしない（いままでどおり、バイナリとして 16 進で出る）。
/// - 履歴（Diff Time Machine）には、中身を残さない（行のデータが入りうる）。呼び出し側（`HistoryPolicy`）。
/// - **片方だけ** SQLite のときは、断らない。ふつうのバイナリの比較へ戻す（SQLite と、別の種類のファイルを並べる
///   のは、ありうる使い方で、秘密が出る経路でもない。行のデータは、どの経路でも、文章にしない）。
enum SQLiteText {
    struct Result {
        let left: String
        let right: String
        /// 変更・追加・削除の件数の合計（要約に出す）。
        let changed: Int
    }

    struct ReadError: LocalizedError {
        let why: String
        var errorDescription: String? { S.sqliteCannotRead(why) }
    }

    /// 両方が SQLite のファイルなら、スキーマを比べた文章を返す。**どちらかが違えば nil**（これまでの経路へ）。
    /// 読めなければ `ReadError`（壊れたファイルなど。バイナリとして出すよりも、読めない理由を言う）。
    static func compare(_ a: URL, _ b: URL, headA: Data, headB: Data) throws -> Result? {
        guard looksLikeSQLite(headA), looksLikeSQLite(headB) else { return nil }
        let sa: SQLiteSchema, sb: SQLiteSchema
        do {
            sa = try readSQLiteSchema(at: a)
            sb = try readSQLiteSchema(at: b)
        } catch {
            throw ReadError(why: String(describing: error))
        }
        let d = compareSQLiteSchemas(sa, sb)
        let (l, r) = texts(d)
        let n = d.tablesAdded.count + d.tablesRemoved.count + d.tablesChanged.count
            + d.indexesAdded.count + d.indexesRemoved.count + d.indexesChanged.count
            + d.viewsAdded.count + d.viewsRemoved.count + d.viewsChanged.count
            + d.triggersAdded.count + d.triggersRemoved.count + d.triggersChanged.count
        return Result(left: l, right: r, changed: n)
    }

    /// 先頭の 16 バイトだけで、SQLite のファイルかを見る（ファイル全体を、読まない）。
    static func isSQLiteFile(_ url: URL) -> Bool {
        guard let h = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? h.close() }
        let head = (try? h.read(upToCount: 16)) ?? Data()
        return looksLikeSQLite(head)
    }

    /// 左右の文章。消えたものは左に、足されたものは右に。変わったものは、両側に見出しを出し、変わった列を 1 行ずつ。
    static func texts(_ d: SQLiteSchemaDiff) -> (String, String) {
        var left: [String] = [], right: [String] = []
        func kind(_ k: String) -> String {
            switch k {
            case "table": return S.t("テーブル", "table")
            case "index": return S.t("索引", "index")
            case "view": return S.t("ビュー", "view")
            default: return S.t("トリガ", "trigger")
            }
        }
        func objects(_ k: String, added: [String], removed: [String], changed: [String]) {
            for n in removed { left.append("- \(kind(k)) \(n)") }
            for n in added { right.append("+ \(kind(k)) \(n)") }
            for n in changed {
                left.append("~ \(kind(k)) \(n)"); right.append("~ \(kind(k)) \(n)")
            }
        }
        objects("table", added: d.tablesAdded, removed: d.tablesRemoved, changed: [])
        for c in d.tablesChanged {
            left.append("~ \(kind("table")) \(c.table)")
            right.append("~ \(kind("table")) \(c.table)")
            for ch in c.columns {
                switch ch.kind {
                case .added:   right.append("    + \(S.t("列", "column")) \(ch.column): \(ch.shape ?? "")")
                case .removed: left.append("    - \(S.t("列", "column")) \(ch.column): \(ch.shape ?? "")")
                case .changed:
                    left.append("    ~ \(S.t("列", "column")) \(ch.column)")
                    right.append("    ~ \(S.t("列", "column")) \(ch.column): \(ch.details.joined(separator: "; "))")
                }
            }
            if c.definitionChanged {
                left.append("    \(S.sqliteDefinitionChanged)"); right.append("    \(S.sqliteDefinitionChanged)")
            }
        }
        objects("index", added: d.indexesAdded, removed: d.indexesRemoved, changed: d.indexesChanged)
        objects("view", added: d.viewsAdded, removed: d.viewsRemoved, changed: d.viewsChanged)
        objects("trigger", added: d.triggersAdded, removed: d.triggersRemoved, changed: d.triggersChanged)
        // 最後に、必ず言う: 行のデータは、比べていない。
        left.append(""); right.append("")
        left.append(S.sqliteRowsNotCompared); right.append(S.sqliteRowsNotCompared)
        return (left.joined(separator: "\n"), right.joined(separator: "\n"))
    }
}
