import AppKit

/// 配色。**MrEditor の EditorTheme と同じ作り**（プリセット ＋ カスタムは文字と背景の 2 色、
/// 周辺は 2 色の混色で派生）。同じ作者の道具で配色の決め方が違うと、両方使う人が戸惑う。
struct ColorTheme {
    /// 表の文字。
    var text: NSColor
    /// 表と画像の下地。
    var background: NSColor
    /// ヘッダー・右の一覧の地。
    var chromeBackground: NSColor
    /// ヘッダーの主な文字。
    var chromeText: NSColor
    /// 薄い文字（行番号・オフセット・要約・一覧）。
    var chromeSecondaryText: NSColor
    /// 窓に強制する明暗。nil = OS 追従（システムのとき）。
    var appearanceName: NSAppearance.Name?
    /// システム配色か（表は縞、画像は市松のまま）。
    var isSystem: Bool { appearanceName == nil }
}

enum ThemePreset: String, CaseIterable {
    case system, solarizedDark, solarizedLight, monokai, dracula, nord, grass, redSands, custom

    var title: String {
        switch self {
        case .system:         return S.t("システム（自動）", "System (Automatic)")
        case .solarizedDark:  return "Solarized Dark"
        case .solarizedLight: return "Solarized Light"
        case .monokai:        return "Monokai"
        case .dracula:        return "Dracula"
        case .nord:           return "Nord"
        case .grass:          return "Grass"
        case .redSands:       return "Red Sands"
        case .custom:         return S.t("カスタム", "Custom")
        }
    }
}

@MainActor
enum Theme {
    private static let d = UserDefaults.standard
    private static let presetKey = "themePreset"
    private static let customTextKey = "themeCustom.text"
    private static let customBackgroundKey = "themeCustom.background"

    static var preset: ThemePreset {
        get { ThemePreset(rawValue: d.string(forKey: presetKey) ?? "") ?? .system }
        set { d.set(newValue.rawValue, forKey: presetKey); changed() }
    }

    static func current() -> ColorTheme { builtin(preset) }

    static func builtin(_ p: ThemePreset) -> ColorTheme {
        switch p {
        case .system:
            return ColorTheme(text: .labelColor, background: .controlBackgroundColor,
                              chromeBackground: .windowBackgroundColor, chromeText: .labelColor,
                              chromeSecondaryText: .secondaryLabelColor, appearanceName: nil)
        case .solarizedDark:  return themed(fg: hex(0x93A1A1), bg: hex(0x002B36))
        case .solarizedLight: return themed(fg: hex(0x586E75), bg: hex(0xFDF6E3))
        case .monokai:        return themed(fg: hex(0xF8F8F2), bg: hex(0x272822))
        case .dracula:        return themed(fg: hex(0xF8F8F2), bg: hex(0x282A36))
        case .nord:           return themed(fg: hex(0xD8DEE9), bg: hex(0x2E3440))
        case .grass:          return themed(fg: hex(0xFFF0A5), bg: hex(0x13773D))
        case .redSands:       return themed(fg: hex(0xD7C9A7), bg: hex(0x7A251E))
        case .custom:         return themed(fg: customText, bg: customBackground)
        }
    }

    // MARK: - カスタム（文字と背景の 2 色）

    static var customText: NSColor {
        get { color(customTextKey) ?? NSColor(srgbRed: 0.1, green: 0.1, blue: 0.1, alpha: 1) }
    }
    static var customBackground: NSColor {
        get { color(customBackgroundKey) ?? NSColor(srgbRed: 0.98, green: 0.98, blue: 0.97, alpha: 1) }
    }

    /// カスタムの 1 色を決めて、プリセットをカスタムに切り替える。
    static func setCustom(text: NSColor? = nil, background: NSColor? = nil) {
        if let text, let data = try? NSKeyedArchiver.archivedData(withRootObject: text, requiringSecureCoding: true) {
            d.set(data, forKey: customTextKey)
        }
        if let background, let data = try? NSKeyedArchiver.archivedData(withRootObject: background, requiringSecureCoding: true) {
            d.set(data, forKey: customBackgroundKey)
        }
        d.set(ThemePreset.custom.rawValue, forKey: presetKey)
        changed()
    }

    private static func color(_ key: String) -> NSColor? {
        guard let data = d.data(forKey: key) else { return nil }
        return try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data)
    }

    // MARK: - 派生（MrEditor と同じ比率）

    /// 文字と背景の 2 色から周辺の色を作る。周辺は文字寄りに 0.14 混色 ── 本文と濃淡が付く。
    /// 背景の相対輝度で窓の明暗を決める。
    private static func themed(fg: NSColor, bg: NSColor) -> ColorTheme {
        let bgS = bg.usingColorSpace(.sRGB) ?? bg
        let fgS = fg.usingColorSpace(.sRGB) ?? fg
        func blend(_ t: CGFloat) -> NSColor { mix(bgS, fgS, t) }
        let lum = 0.2126 * bgS.redComponent + 0.7152 * bgS.greenComponent + 0.0722 * bgS.blueComponent
        return ColorTheme(text: fg, background: bg,
                          chromeBackground: blend(0.14), chromeText: blend(0.90),
                          chromeSecondaryText: blend(0.58),
                          appearanceName: lum < 0.5 ? .darkAqua : .aqua)
    }

    private static func mix(_ a: NSColor, _ b: NSColor, _ t: CGFloat) -> NSColor {
        NSColor(srgbRed: a.redComponent + (b.redComponent - a.redComponent) * t,
                green: a.greenComponent + (b.greenComponent - a.greenComponent) * t,
                blue: a.blueComponent + (b.blueComponent - a.blueComponent) * t,
                alpha: 1)
    }

    private static func hex(_ rgb: Int) -> NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 0xFF) / 255, green: CGFloat((rgb >> 8) & 0xFF) / 255,
                blue: CGFloat(rgb & 0xFF) / 255, alpha: 1)
    }

    private static func changed() {
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }
}
