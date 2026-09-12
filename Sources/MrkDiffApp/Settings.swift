import AppKit

/// 設定。**置き場は UserDefaults（バンドル ID ごと）、読み口はここ 1 か所。**
/// 変えたら `.settingsChanged` を投げ、開いている窓が表を組み直す。
@MainActor
enum Settings {
    private static let d = UserDefaults.standard

    enum Key {
        static let fontSize = "fontSize"
        static let bytesPerRow = "bytesPerRow"
        static let imageMode = "imageMode"
        static let imageTolerance = "imageTolerance"
        static let imageHighlight = "imageHighlight"
        static let background = "background"
    }

    /// 表と画像の下地の色。nil = システム（表は縞、画像は市松）。
    static var background: NSColor? {
        get {
            guard let data = d.data(forKey: Key.background),
                  let c = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data) else { return nil }
            return c
        }
        set {
            if let c = newValue, let data = try? NSKeyedArchiver.archivedData(withRootObject: c, requiringSecureCoding: true) {
                d.set(data, forKey: Key.background)
            } else {
                d.removeObject(forKey: Key.background)
            }
            changed()
        }
    }

    /// 表の文字の大きさ（Hex・テキスト）。
    static var fontSize: CGFloat {
        get { let v = d.double(forKey: Key.fontSize); return v == 0 ? 11 : CGFloat(v) }
        set { d.set(Double(newValue), forKey: Key.fontSize); changed() }
    }
    static let fontSizes: [CGFloat] = [10, 11, 12, 13, 14, 16]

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

    private static func changed() {
        NotificationCenter.default.post(name: .settingsChanged, object: nil)
    }
}

extension Notification.Name {
    static let settingsChanged = Notification.Name("MrkDiff.settingsChanged")
}
