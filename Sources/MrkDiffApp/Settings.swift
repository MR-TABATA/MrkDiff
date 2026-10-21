import AppKit

/// 設定。**置き場は UserDefaults（バンドル ID ごと）、読み口はここ 1 か所。**
/// 変えたら `.settingsChanged` を投げ、開いている窓が表を組み直す。
@MainActor
enum Settings {
    private static let d = UserDefaults.standard

    enum Key {
        static let fontSize = "fontSize"
        static let fontName = "fontName"
        static let bytesPerRow = "bytesPerRow"
        static let imageMode = "imageMode"
        static let imageTolerance = "imageTolerance"
        static let imageHighlight = "imageHighlight"
        static let textEditorBookmark = "textEditorBookmark"
        static let hexEditorBookmark = "hexEditorBookmark"
        static let ignoreWhitespace = "ignoreWhitespace"
        static let showInvisibles = "showInvisibles"
        static let unifiedText = "unifiedText"      // 旧設定（真偽値）。読むだけ
        static let textLayout = "textLayout"
        static let forceTextExtensions = "forceTextExtensions"
        static let timeMachineEnabled = "timeMachineEnabled"
        static let timeMachineMaxFileSize = "timeMachineMaxFileSize"
        static let timeMachineRetentionDays = "timeMachineRetentionDays"
    }

    // 色は Theme（プリセット ＋ カスタム 2 色）。ここは読み口だけ。
    static var theme: ColorTheme { Theme.current() }
    /// 表と画像の下地。システムなら nil（表は縞、画像は市松）。
    static var background: NSColor? { theme.isSystem ? nil : theme.background }
    static var text: NSColor { theme.text }
    static var dimText: NSColor { theme.chromeSecondaryText }

    /// 表の文字の大きさ（Hex・テキスト）。
    static var fontSize: CGFloat {
        get { let v = d.double(forKey: Key.fontSize); return v == 0 ? 11 : CGFloat(v) }
        set { d.set(Double(newValue), forKey: Key.fontSize); changed() }
    }
    static let fontSizes: [CGFloat] = [10, 11, 12, 13, 14, 16]

    /// 表のフォント（ファミリ名）。nil ＝ システムの既定の等幅フォント。
    static var fontName: String? {
        get { d.string(forKey: Key.fontName) }
        set {
            if let newValue { d.set(newValue, forKey: Key.fontName) } else { d.removeObject(forKey: Key.fontName) }
            changed()
        }
    }

    /// インストール済みの等幅フォント名。設定の窓の一覧に出す。
    static var fontNames: [String] {
        Array(Set(NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? [])).sorted()
    }

    /// 表に使うフォント。`fontName` が未設定・消えたフォントならシステムの既定（等幅）に戻る。
    static func font(weight: NSFont.Weight = .regular) -> NSFont {
        if let name = fontName, let base = NSFont(name: name, size: fontSize) {
            guard weight == .bold else { return base }
            return NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)
        }
        return .monospacedSystemFont(ofSize: fontSize, weight: weight)
    }

    /// Hex の 1 行のバイト数。
    static var bytesPerRow: Int {
        get { let v = d.integer(forKey: Key.bytesPerRow); return bytesPerRowChoices.contains(v) ? v : 16 }
        set { d.set(newValue, forKey: Key.bytesPerRow); changed() }
    }
    static let bytesPerRowChoices = [8, 16, 32]

    /// 画像を開いたときの見方。
    static var imageMode: ImageCanvas.Mode {
        get {
            switch d.string(forKey: Key.imageMode) {
            case "onion": return .onion
            case "swipe": return .swipe
            default:      return .sideBySide
            }
        }
        set {
            let s: String
            switch newValue { case .sideBySide: s = "sideBySide"; case .onion: s = "onion"; case .swipe: s = "swipe" }
            d.set(s, forKey: Key.imageMode); changed()
        }
    }

    /// 画像のしきい値の初期値（0 = 完全一致）。起動引数 --tolerance=N はこれより優先。
    static var imageTolerance: Int {
        get { max(0, min(64, d.integer(forKey: Key.imageTolerance))) }
        set { d.set(newValue, forKey: Key.imageTolerance); changed() }
    }

    /// 画像を開いたとき、違う画素に印を付けるか。
    static var imageHighlight: Bool {
        get { d.object(forKey: Key.imageHighlight) == nil ? true : d.bool(forKey: Key.imageHighlight) }
        set { d.set(newValue, forKey: Key.imageHighlight); changed() }
    }

    /// 「エディタで開く」（テキスト側）で使うエディタ。未設定なら nil（そのファイルの既定アプリ）。
    static var textEditorURL: URL? {
        get { bookmarkedURL(Key.textEditorBookmark) }
        set { setBookmarkedURL(newValue, Key.textEditorBookmark) }
    }

    /// 「エディタで開く」（Hex／バイナリ側）で使うエディタ。**未設定なら開かない**
    /// （システムの既定アプリでバイナリを開いても文字化けして見えるだけなので、
    /// テキスト側と違ってフォールバックしない ── ボタンごとグレーアウトする）。
    static var hexEditorURL: URL? {
        get { bookmarkedURL(Key.hexEditorBookmark) }
        set { setBookmarkedURL(newValue, Key.hexEditorBookmark) }
    }

    /// テキスト差分で、スペース・タブの違いだけの行を「同じ行」として扱うか。
    ///
    /// 効くのは行の同一判定（ハッシュ）だけ ── 表示は常に元のバイトのまま
    /// （`MrDiffCore.TextSource` の注記のとおり）。**diff を取り直す必要がある**ので、
    /// 表の塗り直しだけで済む他の設定と違い `.textOptionsChanged` を投げる。
    static var ignoreWhitespace: Bool {
        get { d.bool(forKey: Key.ignoreWhitespace) }
        set { d.set(newValue, forKey: Key.ignoreWhitespace); textOptionsChanged() }
    }

    /// テキストの表で、スペース・タブを記号にして見せるか（行の見た目だけ）。
    static var showInvisibles: Bool {
        get { d.bool(forKey: Key.showInvisibles) }
        set { d.set(newValue, forKey: Key.showInvisibles); changed() }
    }

    /// テキストの表の並べ方（左右・1 列・幅で自動）。既定は左右に並べる。
    /// 表の並べ方だけ ── diff は取り直さない。
    /// 以前の「1 列で表示」（真偽値）を使っていた人の設定は、新しい値が無いあいだ引き継ぐ。
    static var textLayout: TextLayout {
        get {
            TextLayout.stored(raw: d.string(forKey: Key.textLayout),
                              legacyUnified: d.bool(forKey: Key.unifiedText))
        }
        set { d.set(newValue.rawValue, forKey: Key.textLayout); changed() }
    }

    /// 拡張子ごとの「強制テキスト扱い」。**中身での判定（`detectKind`）への手動上書き**
    /// ── 誤ってバイナリ扱いされるテキスト（UTF-16 など）を、拡張子で救う。
    /// カンマ区切りの生の文字列（設定の窓の入力欄の値そのもの）。
    static var forceTextExtensionsRaw: String {
        get { d.string(forKey: Key.forceTextExtensions) ?? "" }
        set { d.set(newValue, forKey: Key.forceTextExtensions); textOptionsChanged() }
    }

    /// `forceTextExtensionsRaw` を、拡張子（先頭の `.` は落とし小文字化）の集合にしたもの。
    static var forceTextExtensions: Set<String> { parseExtensions(forceTextExtensionsRaw) }

    /// カンマ・空白区切りの文字列を、拡張子（先頭の `.` は落とし小文字化）の集合にする。
    /// `UserDefaults` を経由しない純関数にしてある ── テストしやすくするため。
    static func parseExtensions(_ raw: String) -> Set<String> {
        Set(raw
            .split(whereSeparator: { $0 == "," || $0 == " " })
            .map { $0.hasPrefix(".") ? String($0.dropFirst()) : String($0) }
            .map { $0.lowercased() }
            .filter { !$0.isEmpty })
    }

    /// `textEditorURL` の表示名（アプリ名。拡張子は落とす）。未設定なら nil。
    static var textEditorDisplayName: String? { displayName(textEditorURL) }
    static var hexEditorDisplayName: String? { displayName(hexEditorURL) }

    /// Diff Time Machine の有効/無効
    static var timeMachineEnabled: Bool {
        get { d.object(forKey: Key.timeMachineEnabled) == nil ? true : d.bool(forKey: Key.timeMachineEnabled) }
        set {
            d.set(newValue, forKey: Key.timeMachineEnabled)
            syncTimeMachineConfig()
            changed()
        }
    }

    /// 1 ファイルのスナップショット保存上限（バイト数）。既定は 10MB。
    static var timeMachineMaxFileSize: Int64 {
        get {
            let v = d.object(forKey: Key.timeMachineMaxFileSize) as? NSNumber
            return v?.int64Value ?? (10 * 1024 * 1024)
        }
        set {
            d.set(NSNumber(value: newValue), forKey: Key.timeMachineMaxFileSize)
            syncTimeMachineConfig()
            changed()
        }
    }
    static let timeMachineMaxFileSizeChoices: [Int64] = [
        5 * 1024 * 1024,
        10 * 1024 * 1024,
        20 * 1024 * 1024,
        50 * 1024 * 1024,
        100 * 1024 * 1024,
    ]

    /// 履歴の保持日数（0 = 無制限）。既定は 30日。
    static var timeMachineRetentionDays: Int {
        get {
            let v = d.object(forKey: Key.timeMachineRetentionDays) as? NSNumber
            return v?.intValue ?? 30
        }
        set {
            d.set(newValue, forKey: Key.timeMachineRetentionDays)
            syncTimeMachineConfig()
            changed()
        }
    }
    static let timeMachineRetentionDaysChoices: [Int] = [7, 14, 30, 90, 0]

    /// TimeMachineStore の設定を Settings の値と同期する
    static func syncTimeMachineConfig() {
        TimeMachineStore.shared.updateConfig(
            TimeMachineStore.Config(
                enabled: timeMachineEnabled,
                maxFileSize: timeMachineMaxFileSize,
                retentionDays: timeMachineRetentionDays
            )
        )
    }

    private static func displayName(_ url: URL?) -> String? {
        url.map { FileManager.default.displayName(atPath: $0.path) }
    }

    private static func bookmarkedURL(_ key: String) -> URL? {
        guard let data = d.data(forKey: key) else { return nil }
        var stale = false
        let url = try? URL(resolvingBookmarkData: data, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
        return url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    private static func setBookmarkedURL(_ url: URL?, _ key: String) {
        guard let url, let data = try? url.bookmarkData() else {
            d.removeObject(forKey: key); changed(); return
        }
        d.set(data, forKey: key)
        changed()
    }

    private static func changed() {
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }

    /// 塗り直しでは済まない設定（比較そのものが変わる）。開いているタブを読み直す。
    private static func textOptionsChanged() {
        NotificationCenter.default.post(name: .textOptionsChanged, object: nil)
    }
}

extension Notification.Name {
    static let settingsChanged = Notification.Name("MrkDiff.settingsChanged")
    static let textOptionsChanged = Notification.Name("MrkDiff.textOptionsChanged")
}
