import Foundation

/// フォルダ比較の行から、片方をもう片方へ揃える操作。**ファイルだけ**（ディレクトリは扱わない）。
/// 手元のフォルダ同士のときだけ呼ぶ（ssh 先・zip・クリップボードには書かない）。
enum FolderSync {

    enum Failure: Error, Equatable {
        case escapesRoot(String)
        case sourceMissing(String)
        case notAFile(String)
    }

    /// `root` の下の `relative`。**根の外へ出るパス（`..`・絶対パス）は拒む。**
    static func resolve(root: URL, relative: String) throws -> URL {
        let base = root.standardizedFileURL
        guard !relative.hasPrefix("/"), !relative.isEmpty else { throw Failure.escapesRoot(relative) }
        let url = base.appendingPathComponent(relative).standardizedFileURL
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard url.path.hasPrefix(prefix) else { throw Failure.escapesRoot(relative) }
        return url
    }

    /// `relative` のファイルを、`from` 側の根から `to` 側の根へ複製する。既にあれば置き換える。
    /// **置き換えは一時ファイル経由**（途中で失敗しても、元のファイルを壊さない）。
    static func copy(relative: String, from: URL, to: URL) throws {
        let src = try resolve(root: from, relative: relative)
        let dst = try resolve(root: to, relative: relative)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: src.path, isDirectory: &isDir) else { throw Failure.sourceMissing(relative) }
        guard !isDir.boolValue else { throw Failure.notAFile(relative) }
        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: dst.path) {
            let tmp = dst.deletingLastPathComponent().appendingPathComponent(".mrkdiff-\(UUID().uuidString).tmp")
            try fm.copyItem(at: src, to: tmp)
            do { _ = try fm.replaceItemAt(dst, withItemAt: tmp) }
            catch { try? fm.removeItem(at: tmp); throw error }
        } else {
            try fm.copyItem(at: src, to: dst)
        }
    }

    /// `relative` のファイルを、`root` の側からゴミ箱へ移す（元に戻せる）。
    /// 移した先（ゴミ箱の中）を返す。
    @discardableResult
    static func trash(relative: String, in root: URL) throws -> URL? {
        let url = try resolve(root: root, relative: relative)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { throw Failure.sourceMissing(relative) }
        guard !isDir.boolValue else { throw Failure.notAFile(relative) }
        var result: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &result)
        return result as URL?
    }
}
