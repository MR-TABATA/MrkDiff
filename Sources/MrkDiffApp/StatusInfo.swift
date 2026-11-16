import Foundation
import MrDiffCore

/// ステータスバーとパスの階層に出す、画面に依らない判定。
enum StatusInfo {

    /// 文字コードと改行の見立て。先頭の一部だけを見る（巨大なファイルでも、一瞬で済ませる）。
    /// 表示は UTF-8 前提なので、UTF-8 として読めないときは、そう言う（読み違えていることを隠さない）。
    static func describe(_ data: Data, probe: Int = 262_144) -> String {
        var head = data.prefix(probe)
        var encoding: String
        if head.starts(with: [0xEF, 0xBB, 0xBF]) { encoding = "UTF-8 (BOM)" }
        else if head.starts(with: [0xFF, 0xFE]) || head.starts(with: [0xFE, 0xFF]) { return "UTF-16" }
        else {
            // 切り口で文字の途中になっていても、不正とは見なさない（末尾の 3 バイトまで落として確かめる）。
            var ok = String(data: head, encoding: .utf8) != nil
            var cut = 0
            while !ok, cut < 3, head.count > 1 { head = head.dropLast(); cut += 1; ok = String(data: head, encoding: .utf8) != nil }
            encoding = ok ? "UTF-8" : "UTF-8 以外？"
        }
        return encoding + " · " + eol(of: head)
    }

    enum LineEnding: Equatable { case none, lf, crlf, cr, mixed }

    /// 改行の種類を数える。
    static func lineEnding(of data: Data) -> LineEnding {
        var lf = 0, crlf = 0, cr = 0
        var prev: UInt8 = 0
        for b in data {
            if b == 0x0A { if prev == 0x0D { crlf += 1; cr -= 1 } else { lf += 1 } }
            else if b == 0x0D { cr += 1 }
            prev = b
        }
        cr = max(cr, 0)
        let kinds = [lf > 0, crlf > 0, cr > 0].filter { $0 }.count
        if kinds == 0 { return .none }
        if kinds > 1 { return .mixed }
        return crlf > 0 ? .crlf : (cr > 0 ? .cr : .lf)
    }

    /// 改行の種類。混ざっていれば「混在」、改行が無ければ「改行なし」。
    static func eol(of data: Data) -> String {
        switch lineEnding(of: data) {
        case .none: return S.t("改行なし", "no line breaks")
        case .mixed: return S.t("改行が混在", "mixed line endings")
        case .crlf: return "CRLF"
        case .cr: return "CR"
        case .lf: return "LF"
        }
    }

    /// プレビューを 16 進で出すか。**比べるデータの中身で決める**（いま開いている画面の種類ではない）。
    /// 空のデータ（最初の版の「前」）は、テキスト扱い。
    static func previewIsBinary(_ left: Data, _ right: Data) -> Bool {
        detectKind(left) == .other || detectKind(right) == .other
    }

    /// 左右の見立てを 1 つにまとめる（同じなら 1 つ、違えば「左 …／右 …」）。
    static func combine(left: String, right: String) -> String {
        left == right ? left : "\(S.left) \(left)  /  \(S.right) \(right)"
    }

    /// パスの階層。ホームの下なら `~` から。長ければ、先頭を `…` にして、最後の `keep` 個だけ。
    /// 戻りは（表示名, その階層の URL）。最後がファイル。
    static func breadcrumb(for url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser, keep: Int = 4)
        -> [(title: String, url: URL)] {
        let path = url.standardizedFileURL.pathComponents
        let homePath = home.standardizedFileURL.pathComponents
        var items: [(String, URL)] = []
        var startIndex = 1
        var current = URL(fileURLWithPath: "/")
        if path.count > homePath.count, Array(path.prefix(homePath.count)) == homePath {
            current = home.standardizedFileURL
            items.append(("~", current))
            startIndex = homePath.count
        }
        for part in path[startIndex...] {
            current = current.appendingPathComponent(part)
            items.append((part, current))
        }
        guard items.count > keep, keep >= 1 else { return items }
        let tail = Array(items.suffix(keep))
        return [("…", tail[0].1.deletingLastPathComponent())] + tail
    }
}
