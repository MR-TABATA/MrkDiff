import Foundation

/// Tower の `CompareTools.plist` を組み立てる純粋な部分。
///
/// 公式ドキュメント（git-tower.com/help/guides/integration/custom-diff-tools/mac）と、
/// 独立した複数の gist（joewiz / tofi86 / sc0ttkclark、いずれも同一構造）で裏取り済み。
/// トップレベルは **dict の配列**、キー名は下記の 7 つ（大文字小文字も含めて一致）。
///
/// **`[String: Any]` のまま扱う**（Codable な struct にしない）── 中身を厳密な型で
/// デコードすると、Tower 自身や他のカスタムツールが足した「こちらの知らないキー」を含む
/// 既存エントリが 1 つでもデコードに失敗した瞬間、配列ごと空に丸めてしまい、
/// 他のツールの設定を消しかねない。**知らないキーは触らず素通りさせる**のが安全。
enum TowerCompareTools {
    static let identifier = "mrkdiff"
    static let scriptFilename = "mrkdiff-diff.sh"

    static func ourEntry(applicationIdentifier: String) -> [String: Any] {
        [
            "ApplicationIdentifier": applicationIdentifier,
            "ApplicationName": "MrkDiff Hex",
            "DisplayName": "MrkDiff Hex",
            "LaunchScript": scriptFilename,
            "Identifier": identifier,
            "SupportsMergeTool": false,
            "SupportsDiffChangeset": false,
        ]
    }

    static func isOurs(_ entry: [String: Any]) -> Bool {
        (entry["Identifier"] as? String) == identifier
    }

    /// 既存のエントリ配列に自分のエントリを差し込む。同じ `Identifier` があれば
    /// その場で置き換え、無ければ末尾に足す。**他のエントリの中身・並び順は変えない**。
    static func merging(_ ourEntry: [String: Any], into existing: [[String: Any]]) -> [[String: Any]] {
        var result = existing
        if let idx = result.firstIndex(where: { isOurs($0) }) {
            result[idx] = ourEntry
        } else {
            result.append(ourEntry)
        }
        return result
    }

    /// plist の Data を配列にする。トップレベルが配列でない・壊れている場合は投げる
    /// （呼び出し側は「読めなかった」を「空だった」と混同せず、上書きを止める）。
    static func decode(_ data: Data) throws -> [[String: Any]] {
        let obj = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let array = obj as? [[String: Any]] else {
            throw CocoaError(.propertyListReadCorrupt)
        }
        return array
    }

    static func encode(_ entries: [[String: Any]]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: entries, format: .xml, options: 0)
    }

    /// diff として呼ばれたときのラッパースクリプト（`LAUNCH_SCRIPT $LOCAL $REMOTE`）。
    static func wrapperScript(executablePath: String) -> String {
        "#!/bin/sh\n\"\(executablePath)\" \"$1\" \"$2\"\n"
    }
}

/// `CompareTools.plist` と付随スクリプトへの実際の読み書き。
/// ディレクトリを差し替え可能にしてあり、テストは実物の `~/Library` に触れない。
struct TowerRegistrar {
    let compareToolsDirectory: URL
    let executablePath: String
    let bundleIdentifier: String
    var fileManager: FileManager = .default

    static func standard(executablePath: String, bundleIdentifier: String) -> TowerRegistrar {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return TowerRegistrar(
            compareToolsDirectory: base
                .appendingPathComponent("Application Support")
                .appendingPathComponent("com.fournova.Tower3")
                .appendingPathComponent("CompareTools"),
            executablePath: executablePath,
            bundleIdentifier: bundleIdentifier
        )
    }

    private var plistURL: URL { compareToolsDirectory.appendingPathComponent("CompareTools.plist") }
    private var scriptURL: URL { compareToolsDirectory.appendingPathComponent(TowerCompareTools.scriptFilename) }

    /// 既に自分が登録済みか。読めない/壊れている場合は false（登録済みと誤認しない）。
    var isRegistered: Bool {
        guard let data = fileManager.contents(atPath: plistURL.path),
              let entries = try? TowerCompareTools.decode(data) else { return false }
        return entries.contains { TowerCompareTools.isOurs($0) }
    }

    /// 登録する。**既存ファイルが壊れていて読めない場合は上書きせず投げる**
    /// （空配列にすり替えて他のツールの設定を消さないため）。
    func register() throws {
        try fileManager.createDirectory(at: compareToolsDirectory, withIntermediateDirectories: true)

        var entries: [[String: Any]] = []
        if let data = fileManager.contents(atPath: plistURL.path) {
            entries = try TowerCompareTools.decode(data)
        }
        let ours = TowerCompareTools.ourEntry(applicationIdentifier: bundleIdentifier)
        let merged = TowerCompareTools.merging(ours, into: entries)
        let plistData = try TowerCompareTools.encode(merged)
        try plistData.write(to: plistURL, options: .atomic)

        let script = TowerCompareTools.wrapperScript(executablePath: executablePath)
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
    }
}
