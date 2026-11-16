import Foundation

/// フォルダ比較の行から、片方をもう片方へ揃える操作。**ファイルだけ**（ディレクトリは扱わない）。
/// 手元のフォルダ同士のときだけ呼ぶ（ssh 先・zip・クリップボードには書かない）。
enum FolderSync {

    enum Failure: Error, Equatable {
        case escapesRoot(String)
        case sourceMissing(String)
        case notAFile(String)
        /// 書き込み先が、ディレクトリ（ファイルで置き換えると、中身ごと消える）。
        case destinationIsDirectory(String)
        /// シンボリックリンク（リンク先が、根の外かもしれない）。
        case isSymlink(String)
    }

    private static func isSymlink(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.type] as? FileAttributeType == .typeSymbolicLink
    }

    /// `root` の下の `relative`。**根の外へ出るパス（`..`・絶対パス）は拒む。**
    static func resolve(root: URL, relative: String) throws -> URL {
        let base = root.standardizedFileURL
        guard !relative.hasPrefix("/"), !relative.isEmpty else { throw Failure.escapesRoot(relative) }
        let url = base.appendingPathComponent(relative).standardizedFileURL
        let prefix = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard url.path.hasPrefix(prefix) else { throw Failure.escapesRoot(relative) }
        // 字面だけでなく、**リンクを解決した実体**も、根の中か（根の中のリンクが、外のフォルダを指していても、外へ出ない）。
        // まだ無いパス（これから作る先）は、実在する一番深い親まで遡って、解決する。
        let fm = FileManager.default
        var existing = url
        var rest: [String] = []
        while !fm.fileExists(atPath: existing.path), !isSymlink(existing), existing.path != "/" {
            rest.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        var real = existing.resolvingSymlinksInPath()
        for component in rest { real.appendPathComponent(component) }
        let realBase = base.resolvingSymlinksInPath().path
        guard real.path.hasPrefix(realBase.hasSuffix("/") ? realBase : realBase + "/") else { throw Failure.escapesRoot(relative) }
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
        // リンクそのものは複製しない（リンクだけが、もう片方へ写って、中身は写らない）。
        guard !isSymlink(src) else { throw Failure.isSymlink(relative) }
        var dstIsDir: ObjCBool = false
        if fm.fileExists(atPath: dst.path, isDirectory: &dstIsDir) {
            // ディレクトリを、ファイルで置き換えない（中身が、ゴミ箱にも行かず、消える）。
            guard !dstIsDir.boolValue else { throw Failure.destinationIsDirectory(relative) }
            guard !isSymlink(dst) else { throw Failure.isSymlink(relative) }
        }
        try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: dst.path) {
            let tmp = dst.deletingLastPathComponent().appendingPathComponent(".mrkdiff-\(UUID().uuidString).tmp")
            // 複製の途中で失敗しても、置き換えに失敗しても、一時ファイルを残さない（残ると、次の比較で「片方だけ」の行になる）。
            do {
                try fm.copyItem(at: src, to: tmp)
                _ = try fm.replaceItemAt(dst, withItemAt: tmp)
            } catch {
                try? fm.removeItem(at: tmp)
                throw error
            }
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
