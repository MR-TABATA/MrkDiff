import Foundation

/// Diff Time Machine で過去スナップショットを比較するために展開する一時ファイルの管理。
/// タブを閉じれば消し、アプリ起動時と終了時にも残骸を自動掃除する。
enum TimeMachineScratch {
    static let prefix = "MrkDiffHex-timemachine-"

    /// 新しい一時置き場
    static func newRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString)
    }

    /// 残骸を掃除する
    static func removeAll() {
        let temp = FileManager.default.temporaryDirectory
        let items = (try? FileManager.default.contentsOfDirectory(at: temp, includingPropertiesForKeys: nil)) ?? []
        for item in items where item.lastPathComponent.hasPrefix(prefix) {
            try? FileManager.default.removeItem(at: item)
        }
    }

    /// スナップショットの blob データを一時ファイルに書き出し、その URL を返す。
    static func exportSnapshot(
        data: Data,
        originalURL: URL,
        timestamp: Date
    ) throws -> URL {
        let root = newRoot()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let timeStr = formatter.string(from: timestamp)

        let baseName = originalURL.deletingPathExtension().lastPathComponent
        let ext = originalURL.pathExtension
        let fileName: String
        if ext.isEmpty {
            fileName = "\(baseName) (\(S.timeMachineSnapshotPrefix) \(timeStr))"
        } else {
            fileName = "\(baseName) (\(S.timeMachineSnapshotPrefix) \(timeStr)).\(ext)"
        }

        let target = root.appendingPathComponent(fileName)
        try data.write(to: target)
        return target
    }
}
