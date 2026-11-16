import AppKit
import MrDiffCore

/// 違いの塊の上端・下端に引く細い線（Kaleidoscope のような、左右・背骨をつらぬく線）。
/// 帯だけだと「どこからどこまでが 1 つの違いか」が分かりにくいので、塊の境を色の線で示す。
enum HunkEdges {
    static let thickness: CGFloat = 2

    /// 上下の色の線を引くか。**引かない**（色の帯・縞・選んでいる違いの青い枠で足りて、線は、うるさいため・2026-11-16）。
    /// 戻すときは `true` に。全画面（テキスト・編集・CSV）が、`draw` を通るので、ここ 1 か所で切り替わる。
    static let isEnabled = false

    /// 種類が変わる所が塊の境。`equal` には線を引かない。
    static func edges(kinds: [TextRows.Kind]) -> [(top: Bool, bottom: Bool)] {
        kinds.indices.map { i in
            let k = kinds[i]
            guard k != .equal else { return (false, false) }
            let top = i == 0 || kinds[i - 1] != k
            let bottom = i == kinds.count - 1 || kinds[i + 1] != k
            return (top, bottom)
        }
    }

    /// 青＝変わった、緑＝足された、赤＝消えた。
    static func color(for kind: TextRows.Kind) -> NSColor? {
        switch kind {
        case .changed: return NSColor.systemBlue
        case .added: return NSColor.systemGreen
        case .removed: return NSColor.systemRed
        case .equal: return nil
        }
    }

    /// `rect` の上端・下端に線を引く（`isFlipped` が真の座標系）。
    static func draw(in rect: NSRect, kind: TextRows.Kind, top: Bool, bottom: Bool) {
        guard isEnabled, let color = color(for: kind) else { return }
        color.setFill()
        if top { NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: thickness).fill() }
        if bottom { NSRect(x: rect.minX, y: rect.maxY - thickness, width: rect.width, height: thickness).fill() }
    }
}
