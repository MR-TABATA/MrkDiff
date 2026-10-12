import Foundation

/// 閉じた比較の組を、閉じた順に積んでおく（ブラウザの「閉じたタブを開き直す」と同じ形）。
/// 押すたびに 1 件ずつ、いちばん新しく閉じたものから戻す。**パスだけ覚える**（`RecentComparisons` と同じ
/// 考え方。セキュリティスコープは持たない）。窓ごとに持ち、アプリを閉じれば消える。
struct ClosedComparisons {
    struct Entry: Equatable {
        let a: URL
        let b: URL
    }

    static let limit = 20
    private(set) var stack: [Entry] = []

    var isEmpty: Bool { stack.isEmpty }

    /// 閉じた組を積む。同じ組（順序も込み）が既にあれば、そちらを消して新しい位置へ積み直す。
    mutating func push(_ entry: Entry) {
        stack.removeAll { $0 == entry }
        stack.append(entry)
        if stack.count > Self.limit { stack.removeFirst(stack.count - Self.limit) }
    }

    /// いちばん新しい組を取り出す。**ファイルが無くなっていた組は黙って捨てて、その前の組へ進む**
    /// （戻せない組で止まると、次に戻せるものまで押せなくなる）。何も無ければ nil。
    mutating func pop(exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> Entry? {
        while let last = stack.popLast() {
            if exists(last.a) && exists(last.b) { return last }
        }
        return nil
    }
}
