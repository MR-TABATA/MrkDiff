import Foundation

/// 「パスを指定して開く」で入力された（多くは貼り付けられた）文字列を、開けるパスに直す。
///
/// ターミナルや AI の回答からコピーしたパスは、そのままでは開けないことが多い
/// （外側の引用符・スペースの `\ `・`~/`・`file://`・末尾の改行）。ここで吸収する。
/// **相対パスは受けない**（基準のディレクトリが決められない）。絶対パスと `~/` だけ。
enum PathInput {

    enum Failure: Error, Equatable {
        case notAbsolute(String)
        case notFound(String)
    }

    /// 文字列を、ファイルシステムのパスにする。空（空白だけ含む）なら nil。ディスクは見ない。
    static func normalize(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if s.count >= 2, let first = s.first, let last = s.last, first == last, first == "'" || first == "\"" {
            // 外側の引用符。中は、そのままのパス（スペースも含めて）として扱う。
            s = String(s.dropFirst().dropLast())
        } else if s.hasPrefix("file://"), let url = URL(string: s), url.isFileURL {
            s = url.path
        } else {
            s = unescapeShell(s)
        }
        s = (s as NSString).expandingTildeInPath
        return s.isEmpty ? nil : s
    }

    /// 入力欄の文字列から、開く URL を得る。空なら nil（その側は指定なし）。
    /// 絶対パスでない・存在しないときは `Failure` を投げる。
    static func resolve(_ raw: String) throws -> URL? {
        guard let path = normalize(raw) else { return nil }
        guard path.hasPrefix("/") else { throw Failure.notAbsolute(path) }
        guard FileManager.default.fileExists(atPath: path) else { throw Failure.notFound(path) }
        return URL(fileURLWithPath: path).standardizedFileURL
    }

    /// シェルの `\ `（スペース）・`\(` などのエスケープを外す。末尾の `\` だけは残す。
    private static func unescapeShell(_ s: String) -> String {
        var out = ""
        var escaped = false
        for ch in s {
            if escaped { out.append(ch); escaped = false }
            else if ch == "\\" { escaped = true }
            else { out.append(ch) }
        }
        if escaped { out.append("\\") }
        return out
    }
}
