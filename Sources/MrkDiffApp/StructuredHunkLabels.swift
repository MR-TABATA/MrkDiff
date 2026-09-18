import MrDiffCore

/// JSON / YAML の 2 画面テキスト表示で、各 hunk（⌘↓ / ⌘↑ で飛ぶ塊）に「どのパスが
/// どう変わったか」のラベルを付ける。行 diff の hunk 境界（reveal の対象）はそのまま
/// ── `compareStructured`（`StructuredDiff`）と `prettyPrintWithPaths` の行→パス対応を
/// 突き合わせて、ラベルだけ差し替える。一致するパスが 1 つも無い hunk は nil
/// （呼び出し側は今までどおりの「N 行を変更」に戻る）。
///
/// hunk とパスは別々のアルゴリズム（行 diff と値の diff）で作るので、境界がぴったり
/// 揃わないことがある ── そのときは見つかった分だけ並べる。0 件なら nil。
func structuredHunkLabel(
    hunk: TextRows.Hunk,
    rows: [TextRows.Row],
    linePathsA: [String],
    linePathsB: [String],
    changesByPath: [String: StructuredChange]
) -> String? {
    var paths: [String] = []
    var seen = Set<String>()
    for i in hunk.row..<min(hunk.row + hunk.rows, rows.count) {
        let r = rows[i]
        if let l = r.left, linePathsA.indices.contains(l), seen.insert(linePathsA[l]).inserted {
            paths.append(linePathsA[l])
        }
        if let rr = r.right, linePathsB.indices.contains(rr), seen.insert(linePathsB[rr]).inserted {
            paths.append(linePathsB[rr])
        }
    }
    let labels = paths.compactMap { changesByPath[$0] }.map(describeStructuredChange)
    return labels.isEmpty ? nil : labels.joined(separator: "; ")
}

/// CLI の `renderStructured`（`Sources/mrdiff/TextRender.swift`）と同じ記号・言い回し。
private func describeStructuredChange(_ c: StructuredChange) -> String {
    let label = c.path.isEmpty ? S.structuredRoot : c.path
    switch c.kind {
    case .removed:
        return "− \(label): \(c.before.map { shortDescription($0) } ?? "")"
    case .added:
        return "+ \(label): \(c.after.map { shortDescription($0) } ?? "")"
    case .changed:
        let before = c.before.map { shortDescription($0) } ?? "?"
        let after = c.after.map { shortDescription($0) } ?? "?"
        return "~ \(label): \(before) → \(after)"
    }
}
