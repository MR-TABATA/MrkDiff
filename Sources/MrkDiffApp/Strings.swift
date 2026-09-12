import Foundation
import MrDiffCore

/// 文言。数が少ないうちは `.lproj` を持たず、日本語か否かだけで切り替える
/// （MrkEditor の `ProStrings` と同じ作り）。増えてきたら Resources/ を足して `Bundle.module` へ。
enum S {
    static var isJapanese: Bool {
        (Locale.preferredLanguages.first ?? "en").hasPrefix("ja")
    }

    static func t(_ ja: String, _ en: String) -> String { isJapanese ? ja : en }

    // MARK: - 左右

    /// 2 つの呼び名。A / B ではなく 左 / 右 ── 画面で見えている位置そのもので呼ぶ。
    static let left  = t("左", "Left")
    static let right = t("右", "Right")

    // MARK: - メニュー

    static let menuAbout        = t("MrkDiff Hex について", "About MrkDiff Hex")
    static let menuLicense      = t("ライセンス…", "License…")
    static let menuPreferences  = t("設定…", "Settings…")
    static let prefsTitle       = t("設定", "Settings")
    static let prefsBackground  = t("表と画像の背景色:", "Table / image background:")
    static let prefsHeaderBackground  = t("ヘッダーの背景色:", "Header background:")
    static let prefsSidebarBackground = t("右の一覧の背景色:", "Sidebar background:")
    static let prefsTextColor   = t("文字色:", "Text color:")
    static let prefsBackgroundSystem = t("システムに戻す", "Use system")
    static let prefsFontSize    = t("表の文字の大きさ:", "Table font size:")
    static let prefsBytesPerRow = t("Hex の 1 行のバイト数:", "Hex bytes per row:")
    static let prefsImageMode   = t("画像を開いたときの見方:", "Image view on open:")
    static let prefsImageTolerance = t("画像のしきい値の初期値:", "Image tolerance on open:")
    static let menuQuit         = t("MrkDiff Hex を終了", "Quit MrkDiff Hex")
    static let menuFile         = t("ファイル", "File")
    static let menuOpen         = t("2 つのファイルを開く…", "Open Two Files…")
    static let menuReplaceA     = t("左を変更…", "Change Left…")
    static let menuReplaceB     = t("右を変更…", "Change Right…")
    static let chooseA          = t("左に置くファイルを選ぶ", "Choose the file for the left")
    static let chooseB          = t("右に置くファイルを選ぶ", "Choose the file for the right")
    static let replaceAHint     = t("左を差し替え", "Replace left")
    static let replaceBHint     = t("右を差し替え", "Replace right")
    static let menuClear        = t("比較を消す", "Clear Comparison")
    static let menuClose        = t("閉じる", "Close")
    static let menuView         = t("表示", "View")
    static let menuNextSpot     = t("次の違い", "Next Difference")
    static let menuPrevSpot     = t("前の違い", "Previous Difference")
    static let menuWindow       = t("ウインドウ", "Window")

    // MARK: - ツールバー

    static let toolOpen         = t("開く", "Open")
    static let toolChangeA      = t("左を変更", "Change Left")
    static let toolChangeB      = t("右を変更", "Change Right")
    static let toolPrevious     = t("前の違い", "Previous")
    static let toolNext         = t("次の違い", "Next")
    static let toolClear        = t("消す", "Clear")

    // MARK: - 窓

    static let dropHint         = t("ここに 2 つのファイルをドロップ", "Drop two files here")
    static let openTitle        = t("比べる 2 つのファイルを選ぶ", "Choose the two files to compare")
    static let openTwo          = t("ファイルは 2 つ選んでください", "Please choose exactly two files")
    static let identical        = t("違いはありません", "No differences")
    static let spotsHeader      = t("違い", "Differences")
    static let onlyA            = t("左のみ", "left only")
    static let onlyB            = t("右のみ", "right only")

    static func summary(regions: Int, bytes: Int, common: Int) -> String {
        t("\(regions) 箇所 ── \(fmt(bytes)) / \(fmt(common)) バイトが違う",
          "\(regions) regions — \(fmt(bytes)) of \(fmt(common)) bytes differ")
    }
    static func textSummary(changed: Int, added: Int, removed: Int) -> String {
        t("変更 \(changed) 行・追加 \(added) 行・削除 \(removed) 行",
          "\(changed) changed, \(added) added, \(removed) removed")
    }
    static func hunkChanged(_ n: Int) -> String { t("\(n) 行を変更", "\(n) changed") }
    static func hunkRemoved(_ n: Int) -> String { t("\(n) 行を削除", "\(n) removed") }
    static func hunkAdded(_ n: Int) -> String   { t("\(n) 行を追加", "\(n) added") }
    // 画像
    static let highlightDifferences = t("違う画素に印", "Highlight differences")
    static let modeSideBySide       = t("並べる", "Side by side")
    static let modeOnion            = t("透かす", "Onion skin")
    static let modeSwipe            = t("拭く", "Swipe")
    static let zoomFit              = t("全体", "Fit")
    static let toleranceTitle       = t("しきい値", "Tolerance")
    static let toleranceExact       = t("完全一致", "exact")
    static func comparedWith(_ n: Int) -> String {
        t("±\(n) で比較", "compared with ±\(n) per channel")
    }
    static func toneShift(_ t: ToneDifference) -> String {
        let n = abs(Int(t.overall.rounded()))
        let ch = t.mean.map { String(format: "%+.0f", $0) }.joined(separator: " ")
        return t.overall > 0
            ? self.t("右は全体に約 \(n) 明るい（R G B: \(ch)）", "Right is brighter overall by about \(n) (R G B: \(ch))")
            : self.t("右は全体に約 \(n) 暗い（R G B: \(ch)）", "Right is darker overall by about \(n) (R G B: \(ch))")
    }
    static func regionTitle(_ r: PixelRegion) -> String {
        "(\(r.x),\(r.y)) \(r.width)×\(r.height) \(fmt(r.count))px"
    }
    static func imageSizes(_ a: MrDiffCore.Size, _ b: MrDiffCore.Size) -> String {
        t("寸法が違う ── \(a.width)×\(a.height) と \(b.width)×\(b.height)",
          "Sizes differ — \(a.width)×\(a.height) vs \(b.width)×\(b.height)")
    }
    static func imageSummary(changed: Int, total: Int, percent: String?, regions: Int, maxGap: Int) -> String {
        let count = percent.map { "\(fmt(changed)) / \(fmt(total)) (\($0)%)" } ?? "\(fmt(changed)) / \(fmt(total))"
        return t("\(count) 画素が違う  ·  \(regions) 箇所  ·  チャンネル差の最大 \(maxGap)",
                 "\(count) pixels differ  ·  \(regions) regions  ·  largest per-channel gap \(maxGap)")
    }
    static func sizes(_ a: Int, _ b: Int) -> String {
        t("長さが違う ── \(fmt(a)) と \(fmt(b)) バイト", "Sizes differ — \(fmt(a)) vs \(fmt(b)) bytes")
    }
    static func cannotOpen(_ path: String, _ why: String) -> String {
        t("開けません: \(path)\n\(why)", "Cannot open \(path)\n\(why)")
    }
    static func fmt(_ n: Int) -> String {
        let f = NumberFormatter(); f.numberStyle = .decimal
        return f.string(from: NSNumber(value: n)) ?? String(n)
    }

    // MARK: - 試用

    static let trialOver         = t("試用は終わりました", "Trial over")
    static let trialOverTitle    = t("14 日の試用が終わりました", "The 14-day trial is over")
    static let trialOverBody     = t("ここまで使ってくださってありがとうございます。続けるにはライセンスをどうぞ。購入後に届くキーを「ライセンス…」から入れると、そのまま使えます。",
                                     "Thank you for trying it. To keep going, please buy a license — paste the key from your purchase email under “License…” and everything comes back.")
    static func trialUntil(_ until: Date) -> String {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short
        return t("試用中 ── \(f.string(from: until)) まで", "Trial — until \(f.string(from: until))")
    }

    // MARK: - ライセンス（MrkEditor と同じ文言）

    static let windowTitle       = t("ライセンス", "License")
    static let keyPlaceholder    = "XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX"
    static let activate          = t("有効化", "Activate")
    static let deactivate        = t("この Mac から外す", "Remove from this Mac")
    static let purchase          = t("購入…", "Buy…")
    static let working           = t("確認中…", "Checking…")
    static let statusNone        = t("未購入", "Not purchased")
    static let statusActive      = t("有効", "Active")
    static let statusLapsed      = t("期限切れ。もう一度インターネットに繋いで有効化してください。",
                                     "Lapsed. Connect to the internet and activate again.")
    static let statusRevoked     = t("このキーは無効になりました（返金・失効）。",
                                     "This key is no longer valid (refunded or revoked).")
    static let notSellable       = t("販売の準備中です。まだキーを発行していません。",
                                     "Sales are not set up yet — no keys have been issued.")
    static let failed            = t("有効化できませんでした", "Could not activate")
    static let deactivatedButSlotHeld = t(
        "この Mac からは外しました。ただしインターネットに繋がらなかったので、台数の枠は使われたままです。繋がるときにもう一度押すと戻ります。",
        "Removed from this Mac. The activation slot was not released because the network was unreachable — press it again when you are online.")

    static func statusActive(until: Date) -> String {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none
        return t("有効（\(f.string(from: until)) まで）", "Active until \(f.string(from: until))")
    }
    static func statusGrace(until: Date) -> String {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none
        return t("有効（オフラインのまま使用中。\(f.string(from: until)) までに接続してください）",
                 "Active offline — please connect before \(f.string(from: until)).")
    }
    static func keySuffix(_ suffix: String) -> String {
        t("キー ····\(suffix)", "Key ····\(suffix)")
    }
}
