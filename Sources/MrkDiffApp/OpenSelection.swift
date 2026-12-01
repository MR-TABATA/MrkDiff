import AppKit
import Foundation
import MrDiffCore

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

    /// ⌘O の 2 回目の選択結果に応じた動き。
    enum SecondStep: Equatable {
        case openPair(URL, URL)
        case mixedTypes(URL, URL)
    }

    /// 2 回目のパネルで選ばれた URL と 1 つ目の組が開けるかを判定する。
    static func decideSecond(
        first: URL,
        second: URL,
        isDirectory: (URL) -> Bool = OpenSelection.isDirectory
    ) -> SecondStep {
        if isTypeMismatch(first, second, isDirectory: isDirectory) {
            return .mixedTypes(first, second)
        }
        return .openPair(first, second)
    }

    /// 1 回目のパネルで選ばれた URL 群から、次に取るべき動きを決める。
    /// 1 件選択時の 2 回目パネル種別は `isFolder`（パッケージはファイル側）、2 件選択時の異種判定は `isDirectory`（パッケージ含む実体ディレクトリ）を使う。
    static func decideFirst(
        urls: [URL],
        isFolder: (URL) -> Bool = OpenSelection.isFolder,
        isDirectory: (URL) -> Bool = OpenSelection.isDirectory
    ) -> FirstStep {
        switch urls.count {
        case 0:
            return .none
        case 1:
            let first = urls[0]
            return .needSecond(first, isFolder: isFolder(first))
        case 2:
            let a = urls[0]
            let b = urls[1]
            if isTypeMismatch(a, b, isDirectory: isDirectory) { return .mixedTypes(a, b) }
            return .openPair(a, b)
        default:
            return .tooMany
        }
    }

    /// 実体がディレクトリかどうかの判定（パッケージ `.rtfd` 等も含む。シンボリックリンクはリンク先を見る）。
    static func isDirectory(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        let values = try? resolved.resourceValues(forKeys: [.isDirectoryKey])
        return values?.isDirectory == true
    }

    /// `NSOpenPanel` のフォルダ選択モード判定。シンボリックリンクはリンク先を見、パッケージ（`.rtfd` 等）はファイル扱いとする。
    static func isFolder(_ url: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath()
        let values = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }

    /// 2 つの URL がディレクトリ（パッケージ含む）と通常ファイルの異種混在か判定する。
    static func isTypeMismatch(_ a: URL, _ b: URL, isDirectory: (URL) -> Bool = OpenSelection.isDirectory) -> Bool {
        isDirectory(a) != isDirectory(b)
    }

    /// 手元のフォルダ比較用の指紋一覧を取る。ルート自体がシンボリックリンクでも中身を走査できるよう実体パスへ解決して渡す。
    static func localTreeFingerprints(_ url: URL) throws -> [String: String] {
        try RemoteTree.local(url.resolvingSymlinksInPath())
    }

    /// 2 回目のパネルに「左で選んだ項目」を示す短いラベル（同名ファイル識別のため親フォルダを 1 階層だけ添える）。
    static func leftContextLabel(for url: URL) -> String {
        let name = url.lastPathComponent
        let parent = url.deletingLastPathComponent().lastPathComponent
        if parent.isEmpty || parent == "/" || parent == "." { return name }
        return "\(parent)/\(name)"
    }

    /// ⌘⇧O の「選ぶ…」パネルの初期ディレクトリ。欄に実在するローカルパスがあるときだけ返す（`picked` 未編集時は特殊文字を保護）。
    static func initialDirectory(for rawPath: String, picked: PickedPath? = nil) -> URL? {
        if let picked, rawPath == picked.text {
            guard FileManager.default.fileExists(atPath: picked.url.path) else { return nil }
            let url = picked.url.standardizedFileURL
            return isFolder(url) ? url : url.deletingLastPathComponent()
        }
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

    /// 左右ともローカルのとき、片方だけディレクトリ（パッケージ含む）・片方だけ通常ファイルなら名前組を返す。
    static func localTypeMismatch(left: Endpoint?, right: Endpoint?, isDirectory: (URL) -> Bool = OpenSelection.isDirectory) -> (String, String)? {
        guard case .local(let a)? = left, case .local(let b)? = right else { return nil }
        guard isTypeMismatch(a, b, isDirectory: isDirectory) else { return nil }
        return (a.lastPathComponent, b.lastPathComponent)
    }
}
