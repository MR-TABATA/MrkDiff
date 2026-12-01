import AppKit
import Foundation

/// ⌘O（開く）および ⌘⇧O（パスを指定して開く）の選択判定ロジック。
enum OpenSelection {

    /// 「選ぶ…」で選んだパスと、そのとき入力欄へ入れた文字列の組（特殊文字を含むパスを壊さないため）。
    struct PickedPath: Equatable {
        let text: String
        let url: URL
    }

    /// ⌘O の 1 回目の選択結果に応じた次の動き。
    enum FirstStep: Equatable {
        case none
        case needSecond(URL, isFolder: Bool)
        case openPair(URL, URL)
        case mixedTypes(URL, URL)
        case tooMany
    }

    /// 1 回目のパネルで選ばれた URL 群から、次に取るべき動きを決める。
    static func decideFirst(urls: [URL], isFolder: (URL) -> Bool = OpenSelection.isFolder) -> FirstStep {
        switch urls.count {
        case 0:
            return .none
        case 1:
            let first = urls[0]
            return .needSecond(first, isFolder: isFolder(first))
        case 2:
            let a = urls[0]
            let b = urls[1]
            if isFolder(a) != isFolder(b) { return .mixedTypes(a, b) }
            return .openPair(a, b)
        default:
            return .tooMany
        }
    }

    /// フォルダかどうかの判定。シンボリックリンクはリンク先を見、パッケージ（`.rtfd` 等）はファイル扱いとする。
    static func isFolder(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        let values = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }

    /// 2 回目のパネルに「左で選んだ項目」を示す短いラベル（同名ファイル識別のため親フォルダを 1 階層だけ添える）。
    static func leftContextLabel(for url: URL) -> String {
        let name = url.lastPathComponent
        let parent = url.deletingLastPathComponent().lastPathComponent
        if parent.isEmpty || parent == "/" || parent == "." { return name }
        return "\(parent)/\(name)"
    }

    /// ⌘⇧O の「選ぶ…」パネルの初期ディレクトリ。欄に実在するローカルパスがあるときだけ返す。
    static func initialDirectory(for rawPath: String) -> URL? {
        guard PathInput.parseRemote(rawPath) == nil, let url = try? PathInput.resolve(rawPath) else { return nil }
        return isFolder(url) ? url : url.deletingLastPathComponent()
    }

    /// ⌘⇧O の 1 欄を `Endpoint` に解決する。パネルで選んだまま未編集なら `PathInput.normalize` を通さず直接返す。
    static func resolvePathField(raw: String, picked: PickedPath?, pasteboard: NSPasteboard = .general) throws -> Endpoint? {
        if let picked, raw == picked.text {
            guard FileManager.default.fileExists(atPath: picked.url.path) else {
                throw PathInput.Failure.notFound(picked.url.path)
            }
            return .local(picked.url.standardizedFileURL)
        }
        return try PathInput.resolveEndpoint(raw, pasteboard: pasteboard)
    }

    /// 左右ともローカルのとき、片方だけフォルダ・片方だけファイルなら名前組を返す。
    static func localTypeMismatch(left: Endpoint?, right: Endpoint?, isFolder: (URL) -> Bool = OpenSelection.isFolder) -> (String, String)? {
        guard case .local(let a)? = left, case .local(let b)? = right else { return nil }
        guard isFolder(a) != isFolder(b) else { return nil }
        return (a.lastPathComponent, b.lastPathComponent)
    }
}
