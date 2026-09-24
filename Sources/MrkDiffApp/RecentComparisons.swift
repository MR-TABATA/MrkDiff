import Foundation

/// 直近に比べた組。**パスだけ覚える**（セキュリティスコープは持たない。ローカルの
/// ファイルを再選択する手間を省くだけの機能なので、消えていれば黙って弾くだけでいい）。
enum RecentComparisons {
    struct Entry: Codable, Equatable {
        let pathA: String
        let pathB: String
    }

    private static let key = "recentComparisons"
    static let limit = 6

    static func all() -> [Entry] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return entries
    }

    /// 記録する。同じ組（順序も込み）が既にあれば先頭へ動かすだけ。
    static func record(_ a: URL, _ b: URL) {
        let entry = Entry(pathA: a.path, pathB: b.path)
        var entries = all().filter { $0 != entry }
        entries.insert(entry, at: 0)
        if entries.count > limit { entries.removeLast(entries.count - limit) }
        save(entries)
    }

    /// ファイルが無くなっていた等、開けなかった組を消す。
    static func remove(_ entry: Entry) {
        save(all().filter { $0 != entry })
    }

    private static func save(_ entries: [Entry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
