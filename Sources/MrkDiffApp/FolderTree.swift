import Foundation
import MrDiffCore

/// フォルダ比較の結果（`TreeDiff` の平らな行）を、ツリーにして、絞り込んで、見える行へ並べる。
/// 画面に依らない純関数。`ListPane` は、ここが返す行を描くだけ。
struct FolderTree {

    enum Filter: Int, CaseIterable {
        case all, different, leftOnly, rightOnly, same
    }

    /// 画面に出す 1 行。
    struct Row: Equatable {
        let path: String          // ルートからの相対パス（ディレクトリも）
        let name: String
        let depth: Int
        let isDirectory: Bool
        let status: TreeDiff.Status
        /// ファイルのときだけ、`TreeDiff.rows` の添字。
        let diffIndex: Int?
        /// ディレクトリのときだけ、いま開いているか。
        let isExpanded: Bool
        /// この行が、左・右に存在するか（ディレクトリは、配下のどれかが存在すれば存在）。
        /// 片側にしか無いとき、反対側は、空欄（灰色）で出す。
        var hasLeft = true
        var hasRight = true
    }

    private final class Node {
        let name: String
        let path: String
        var children: [String: Node] = [:]
        var diffIndex: Int?
        var status: TreeDiff.Status = .identical
        var hasLeft = true
        var hasRight = true
        /// 大文字小文字・濁点などを無視する比較用に、パスを 1 度だけ正規化して覚える
        /// （打つたびに、5 万ファイルぶんを正規化しながら検索すると、1 回 0.3 秒かかる）。
        lazy var searchBytes: [UInt8] = Array(Self.fold(path).utf8)
        static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }
        init(name: String, path: String) { self.name = name; self.path = path }
        var isDirectory: Bool { diffIndex == nil }
    }

    private let root = Node(name: "", path: "")
    let rows: [TreeDiff.Row]

    init(rows: [TreeDiff.Row]) {
        self.rows = rows
        for (i, r) in rows.enumerated() {
            let parts = r.path.split(separator: "/").map(String.init)
            guard !parts.isEmpty else { continue }
            var node = root
            var path = ""
            for (n, part) in parts.enumerated() {
                path = path.isEmpty ? part : path + "/" + part
                let child = node.children[part] ?? Node(name: part, path: path)
                node.children[part] = child
                node = child
                if n == parts.count - 1 { node.diffIndex = i; node.status = r.status }
            }
        }
        Self.aggregate(root)
    }

    /// ディレクトリの状態。配下がすべて同じ状態ならそれ、すべて同一なら同一、混ざれば「違う」。
    private static func aggregate(_ node: Node) {
        guard node.isDirectory else {
            node.hasLeft = node.status != .onlyRight
            node.hasRight = node.status != .onlyLeft
            return
        }
        var statuses = Set<StatusKey>()
        node.hasLeft = false
        node.hasRight = false
        for c in node.children.values {
            aggregate(c)
            statuses.insert(StatusKey(c.status))
            if c.hasLeft { node.hasLeft = true }
            if c.hasRight { node.hasRight = true }
        }
        // 中身の無いディレクトリは、どちらにも、あるものとして扱う（片側の空ディレクトリは、比較の対象に出ない）。
        if node.children.isEmpty { node.hasLeft = true; node.hasRight = true }
        if statuses.count == 1, let only = statuses.first { node.status = only.status }
        else if statuses.isEmpty { node.status = .identical }
        else { node.status = .changed }
    }

    /// `TreeDiff.Status` は Hashable でないので、集合に入れる用。
    private struct StatusKey: Hashable {
        let raw: Int
        init(_ s: TreeDiff.Status) {
            switch s { case .identical: raw = 0; case .changed: raw = 1; case .onlyLeft: raw = 2; case .onlyRight: raw = 3 }
        }
        var status: TreeDiff.Status { [.identical, .changed, .onlyLeft, .onlyRight][raw] }
    }

    /// 最初に開いておくディレクトリ（違いを含むもの）。同一だけのディレクトリは畳んでおく。
    var defaultExpanded: Set<String> {
        var out = Set<String>()
        func walk(_ n: Node) {
            for c in n.children.values where c.isDirectory {
                if c.status != .identical { out.insert(c.path) }
                walk(c)
            }
        }
        walk(root)
        return out
    }

    private static func matches(_ status: TreeDiff.Status, _ filter: Filter) -> Bool {
        switch filter {
        case .all: return true
        case .different: return status != .identical
        case .leftOnly: return status == .onlyLeft
        case .rightOnly: return status == .onlyRight
        case .same: return status == .identical
        }
    }

    /// 絞り込み中（種類・名前）は、ディレクトリを全部開く（当たった行が畳まれて隠れない）。
    static func isFiltering(_ filter: Filter, query: String) -> Bool {
        filter != .all || !query.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// 画面に出す行。ディレクトリを先に、名前の順（Finder と同じ並び）。
    func visibleRows(expanded: Set<String>, filter: Filter, query: String) -> [Row] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let filtering = Self.isFiltering(filter, query: q)
        let needle = Array(Node.fold(q).utf8)
        func fileVisible(_ n: Node) -> Bool {
            guard Self.matches(n.status, filter) else { return false }
            if q.isEmpty { return true }
            // Swift の文字列検索は遅いので、正規化済みのバイト列を、C の部分列検索で探す。
            return n.searchBytes.withUnsafeBufferPointer { hay in
                needle.withUnsafeBufferPointer { nd in
                    hay.baseAddress != nil && nd.baseAddress != nil && memmem(hay.baseAddress, hay.count, nd.baseAddress, nd.count) != nil
                }
            }
        }
        // 「配下に当たりがあるか」は、木を 1 度なぞって決めて覚える
        // （都度、再帰で調べると、同じ枝を深さの回数ぶん調べ直し、5 万ファイルで 1 回 0.3〜0.5 秒かかっていた）。
        var visibleNodes = Set<ObjectIdentifier>()
        @discardableResult
        func mark(_ n: Node) -> Bool {
            var any = false
            if n.isDirectory { for c in n.children.values where mark(c) { any = true } } else { any = fileVisible(n) }
            if any { visibleNodes.insert(ObjectIdentifier(n)) }
            return any
        }
        mark(root)
        func hasVisible(_ n: Node) -> Bool { visibleNodes.contains(ObjectIdentifier(n)) }
        var out: [Row] = []
        func walk(_ n: Node, depth: Int) {
            // 見える子だけを並べ替える（名前の比較は重い。見えない子まで並べ替えると、5 万ファイルで時間の大半を使う）。
            let sorted = n.children.values.filter(hasVisible).sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            for c in sorted {
                if c.isDirectory {
                    let open = filtering || expanded.contains(c.path)
                    out.append(Row(path: c.path, name: c.name, depth: depth, isDirectory: true,
                                   status: c.status, diffIndex: nil, isExpanded: open,
                                   hasLeft: c.hasLeft, hasRight: c.hasRight))
                    if open { walk(c, depth: depth + 1) }
                } else {
                    out.append(Row(path: c.path, name: c.name, depth: depth, isDirectory: false,
                                   status: c.status, diffIndex: c.diffIndex, isExpanded: false,
                                   hasLeft: c.hasLeft, hasRight: c.hasRight))
                }
            }
        }
        walk(root, depth: 0)
        return out
    }
}
