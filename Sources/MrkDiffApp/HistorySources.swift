import Foundation
import MrDiffCore

extension TimeMachineStore: @unchecked Sendable {}

/// 履歴の出どころ。git・MrkDiff 自身の記録・macOS のファイルバージョンを、同じ形の行にして、日付の新しい順に並べる。
/// （Apple の Time Machine は、対象にしない。）
enum HistorySources {

    static func dateText(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f.string(from: d)
    }

    static func gitItems(root: URL, entries: [GitHistory.Entry]) -> [HistoryItem] {
        entries.map { e in
            HistoryItem(id: e.hash, badge: "git", badgeColor: .systemGreen, title: e.subject,
                        detail: "\(e.author) · \(dateText(e.date)) · \(e.shortHash)", date: e.date,
                        load: { GitHistory.content(of: e, in: root) })
        }
    }

    /// MrkDiff で [→][←] を適用した記録。「後」はその時の中身、「前」は適用する前の中身。
    static func mergeItems(for url: URL, store: TimeMachineStore) -> [HistoryItem] {
        store.mergeEntries(for: url).map { e in
            let title = S.t("違い #\(e.spotIndex + 1) を適用", "Applied difference #\(e.spotIndex + 1)")
                + (e.undone ? S.t("（取り消し済み）", " (undone)") : "")
            let afterHash = e.afterHash, beforeHash = e.beforeHash
            return HistoryItem(id: "mrk:\(e.id)", badge: "MrkDiff", badgeColor: .systemPurple, title: title,
                               detail: dateText(e.appliedAt), date: e.appliedAt,
                               load: { try? store.fetchBlob(hash: afterHash) },
                               before: (S.t("適用の前", "Before applying"), { try? store.fetchBlob(hash: beforeHash) }))
        }
    }

    /// macOS のファイルバージョン（書類として保存されたアプリが残した、古い版）。
    static func versionItems(for url: URL) -> [HistoryItem] {
        let versions = NSFileVersion.otherVersionsOfItem(at: url) ?? []
        return versions.compactMap { v in
            guard let date = v.modificationDate else { return nil }
            let vurl = v.url
            let by = v.localizedNameOfSavingComputer
            return HistoryItem(id: "ver:\(url.path)@\(date.timeIntervalSince1970)", badge: S.t("版", "Version"),
                               badgeColor: .systemOrange, title: v.localizedName ?? S.t("macOS が残した版", "Version kept by macOS"),
                               detail: [by, dateText(date)].compactMap { $0 }.joined(separator: " · "), date: date,
                               load: { try? Data(contentsOf: vurl) })
        }
    }

    /// 出どころをまたいで、新しい順に混ぜる。**各出どころの中の順序は、そのまま保つ**
    /// （git は、リベース・チェリーピックのあと、作者日付の順にならない。並べ直すと、「1 つ古い行」が、
    /// 親の版でなくなる）。同じ日付なら、渡した順。
    static func merged(_ lists: [[HistoryItem]]) -> [HistoryItem] {
        var heads = [Int](repeating: 0, count: lists.count)
        var out: [HistoryItem] = []
        while true {
            var pick: Int?
            for (i, list) in lists.enumerated() where heads[i] < list.count {
                if pick == nil || list[heads[i]].date > lists[pick!][heads[pick!]].date { pick = i }
            }
            guard let i = pick else { return out }
            out.append(lists[i][heads[i]])
            heads[i] += 1
        }
    }
}
