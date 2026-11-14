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
    }

    private final class Node {
        let name: String
        let path: String
        var children: [String: Node] = [:]
        var diffIndex: Int?
        var status: TreeDiff.Status = .identical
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
        guard node.isDirectory else { return }
        var statuses = Set<StatusKey>()
        for c in node.children.values {
            aggregate(c)
            statuses.insert(StatusKey(c.status))
        }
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
        func fileVisible(_ n: Node) -> Bool {
            guard Self.matches(n.status, filter) else { return false }
            return q.isEmpty || n.path.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        func hasVisible(_ n: Node) -> Bool {
            n.isDirectory ? n.children.values.contains(where: hasVisible) : fileVisible(n)
        }
        var out: [Row] = []
        func walk(_ n: Node, depth: Int) {
            let sorted = n.children.values.sorted {
                if $0.isDirectory != $1.isDirectory { return $0.isDirectory }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            for c in sorted where hasVisible(c) {
                if c.isDirectory {
                    let open = filtering || expanded.contains(c.path)
                    out.append(Row(path: c.path, name: c.name, depth: depth, isDirectory: true,
                                   status: c.status, diffIndex: nil, isExpanded: open))
                    if open { walk(c, depth: depth + 1) }
                } else {
                    out.append(Row(path: c.path, name: c.name, depth: depth, isDirectory: false,
                                   status: c.status, diffIndex: c.diffIndex, isExpanded: false))
                }
            }
        }
        walk(root, depth: 0)
        return out
    }
}
