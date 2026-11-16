import Foundation

/// フォルダ比較の 1 行の、片側のファイルの事実（サイズと更新日時）。
struct FileFacts: Equatable {
    var size: Int64?
    var date: Date?
}

/// フォルダ比較の表に出す、サイズ・日時の書式と、強調の決め方（画面に依らない純関数）。
enum FolderFacts {

    enum Side: Equatable { case left, right }

    struct Emphasis: Equatable {
        /// 更新日時が新しいほう（同じなら nil）。
        var newerDate: Side?
        /// 両方にあって、サイズが違う。
        var sizeDiffers: Bool
    }

    /// ファイルシステムの更新日時の粒度（秒）。これ以内の差は、同じとみなす。
    static let dateTolerance: TimeInterval = 1

    static func emphasis(left: FileFacts?, right: FileFacts?) -> Emphasis {
        var newer: Side?
        if let l = left?.date, let r = right?.date {
            let d = l.timeIntervalSince(r)
            if d > dateTolerance { newer = .left } else if d < -dateTolerance { newer = .right }
        }
        var differs = false
        if let l = left?.size, let r = right?.size { differs = l != r }
        return Emphasis(newerDate: newer, sizeDiffers: differs)
    }

    private static let sizeFormatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        f.includesUnit = true
        return f
    }()

    /// 1,000 バイト未満はバイトのまま（`370 bytes`）。それ以上は、KB・MB など。
    static func sizeText(_ bytes: Int64) -> String {
        if bytes < 1000 { return "\(bytes) " + (Locale.current.identifier.hasPrefix("ja") ? "バイト" : "bytes") }
        return sizeFormatter.string(fromByteCount: bytes)
    }

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .short
        f.doesRelativeDateFormatting = true     // 「今日 16:01」「昨日 16:01」
        return f
    }()

    static func dateText(_ date: Date) -> String { dateFormatter.string(from: date) }

    /// ファイルのサイズと更新日時（読めなければ nil。ディレクトリは対象外）。
    static func load(_ url: URL) -> FileFacts? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return FileFacts(size: (attrs[.size] as? NSNumber)?.int64Value, date: attrs[.modificationDate] as? Date)
    }
}
