import CoreGraphics
import Foundation

/// テキストの表の並べ方。VS Code の「Inline / Side by Side / Automatic」と同じ 3 択。
/// 自動は、表の幅が狭いときだけ 1 列にする（2 つ並べると 1 行が窮屈になる幅）。
enum TextLayout: String, CaseIterable {
    case automatic, sideBySide, unified

    /// 自動で 1 列に切り替える幅（pt）。VS Code の `renderSideBySideInlineBreakpoint` と同じ 900。
    static var breakpoint: CGFloat {
        #if DEBUG
        // 小さい画面でも切り替えを見られるようにする逃げ道。配布ビルドには存在しない。
        //   MRKDIFF_AUTO_BREAKPOINT=780 open -a "MrkDiff Hex"
        if let raw = ProcessInfo.processInfo.environment["MRKDIFF_AUTO_BREAKPOINT"], let v = Double(raw), v > 0 {
            return CGFloat(v)
        }
        #endif
        return 900
    }
    /// 切り替えの境目で行き来し続けないための余裕（pt）。1 列になったあと、この分だけ広がるまで戻さない。
    static let hysteresis: CGFloat = 40

    /// 今、1 列で見せるか。`current` は今の見せ方（自動のときだけ、境目の行き来を抑えるのに使う）。
    /// `width` が 0 以下（まだ配置されていない）なら、自動は今のまま ── 最初の 1 回でちらつかせない。
    func isUnified(width: CGFloat, current: Bool) -> Bool {
        switch self {
        case .unified:    return true
        case .sideBySide: return false
        case .automatic:
            guard width > 0 else { return current }
            return current ? width < Self.breakpoint + Self.hysteresis : width < Self.breakpoint
        }
    }

    /// 保存された値から決める。新しい値が無い（または読めない）ときは、旧設定の「1 列で表示」を引き継ぐ。
    static func stored(raw: String?, legacyUnified: Bool) -> TextLayout {
        if let raw, let value = TextLayout(rawValue: raw) { return value }
        return legacyUnified ? .unified : .sideBySide
    }
}
