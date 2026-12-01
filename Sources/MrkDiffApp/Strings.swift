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

    static let menuAbout        = t("MrkDiff について", "About MrkDiff")
    static let menuLicense      = t("ライセンス…", "License…")
    static let menuPreferences  = t("設定…", "Settings…")
    static let prefsTitle       = t("設定", "Settings")
    static let prefsTheme       = t("配色:", "Theme:")
    static let prefsCustomText  = t("文字", "Text")
    static let prefsCustomBackground = t("背景", "Background")
    static let prefsFontSize    = t("表の文字の大きさ:", "Table font size:")
    static let prefsFontName    = t("表のフォント:", "Table font:")
    static let prefsBytesPerRow = t("Hex の 1 行のバイト数:", "Hex bytes per row:")
    static let prefsImageMode   = t("画像を開いたときの見方:", "Image view on open:")
    static let prefsImageTolerance = t("画像のしきい値の初期値:", "Image tolerance on open:")
    static let prefsIgnoreWhitespace = t("空白の違いを無視", "Ignore whitespace")
    static let prefsShowInvisibles   = t("不可視文字を表示", "Show invisible characters")
    static let prefsTextLayout       = t("テキストの並べ方", "Text layout")
    static let layoutAutomatic       = t("自動（幅が狭いときだけ1列）", "Automatic (one column when narrow)")
    static let layoutSideBySide      = t("左右に並べる", "Side by side")
    static let layoutUnified         = t("1列（統合表示）", "One column (unified)")
    static let menuTextLayout        = t("テキストの並べ方", "Text Layout")
    static let menuLayoutAutomatic   = t("自動", "Automatic")
    static let menuLayoutSideBySide  = t("左右に並べる", "Side by Side")
    static let menuLayoutUnified     = t("1列", "Inline")
    static let prefsForceText        = t("拡張子を強制的にテキスト扱い:", "Always treat these extensions as text:")
    static let prefsForceTextPlaceholder = t("例: log, dat（カンマ区切り）", "e.g. log, dat (comma separated)")
    static let prefsTextEditor     = t("テキストエディタ:", "Text editor:")
    static let prefsHexEditor      = t("バイナリエディタ:", "Binary editor:")
    static let prefsChooseEditor   = t("選ぶ…", "Choose…")
    static let prefsResetEditor    = t("既定に戻す", "Use Default")
    static let prefsSystemDefault  = t("システムの既定", "System Default")
    static let prefsNotSet         = t("未設定", "Not Set")

    static let prefsTimeMachine    = t("Diff Time Machine:", "Diff Time Machine:")
    static let prefsTimeMachineEnable = t("比較履歴とマージの永続Undo記録を保存", "Save comparison history & persistent Undo")
    static let prefsTimeMachineMaxFileSize = t("1ファイルの保存上限:", "Per-file size limit:")
    static let prefsTimeMachineRetention = t("履歴の保持期間:", "Retention period:")
    static let prefsTimeMachinePurgeNow = t("今すぐ整理", "Clean Up Now")
    static let prefsTimeMachineUsage = t("現在の使用容量:", "Current storage:")
    static let prefsUnlimited      = t("無制限", "Unlimited")
    static func prefsDays(_ n: Int) -> String { n == 0 ? prefsUnlimited : t("\(n) 日間", "\(n) days") }
    static let chooseEditorTitle   = t("エディタを選ぶ", "Choose an Editor")
    static let menuQuit         = t("MrkDiff を終了", "Quit MrkDiff")
    static let menuFile         = t("ファイル", "File")
    static let menuOpen         = t("2 つのファイルを開く…", "Open Two Files…")
    static let menuTimeMachine  = t("過去のスナップショットと比較…", "Compare with Snapshot…")
    static let menuCompareClipboard = t("クリップボードと比較…", "Compare with Clipboard…")
    static let menuReplaceA     = t("左を選び直す…", "Choose Another Left…")
    static let menuReplaceB     = t("右を選び直す…", "Choose Another Right…")
    static let menuPasteA       = t("クリップボードで左を置き換える", "Replace Left with Clipboard")
    static let menuPasteB       = t("クリップボードで右を置き換える", "Replace Right with Clipboard")
    static let clipboard        = t("クリップボード", "Clipboard")
    static let emptyClipboard   = t(
        "クリップボードが空です（または比べられるものが入っていません）",
        "The clipboard is empty (or holds nothing that can be compared)")
    static let chooseA          = t("左に置くファイルを選ぶ", "Choose the file for the left")
    static let chooseB          = t("右に置くファイルを選ぶ", "Choose the file for the right")
    static let replaceAHint     = t("左を差し替え", "Replace left")
    static let replaceBHint     = t("右を差し替え", "Replace right")
    static let menuOpenEditorA  = t("左をエディタで開く", "Open Left in Editor")
    static let menuOpenEditorB  = t("右をエディタで開く", "Open Right in Editor")
    static let menuClear        = t("比較を消す", "Clear Comparison")
    static let menuReopenClosed = t("閉じた比較を開き直す", "Reopen Closed Comparison")
    static let menuClose        = t("閉じる", "Close")
    static let menuEdit         = t("編集", "Edit")
    static let menuCut          = t("切り取り", "Cut")
    static let menuCopy         = t("コピー", "Copy")
    static let menuPaste        = t("ペースト", "Paste")
    static let menuSelectAll    = t("すべてを選択", "Select All")
    static let menuView         = t("表示", "View")
    static let menuScrollTop    = t("先頭へ", "Scroll to Top")
    static let menuScrollBottom = t("末尾へ", "Scroll to Bottom")
    static let menuNextSpot     = t("次の違い", "Next Difference")
    static let menuPrevSpot     = t("前の違い", "Previous Difference")
    static let menuMerge        = t("マージ", "Merge")
    static let menuApplyToRight = t("左の内容を右へ適用", "Apply Left to Right")
    static let menuApplyToLeft  = t("右の内容を左へ適用", "Apply Right to Left")
    static let menuUndoMerge    = t("適用を元に戻す", "Undo Apply")
    static let menuRedoMerge    = t("適用をやり直す", "Redo Apply")
    static let mergeRedoFailedTitle = t("やり直せませんでした", "Could Not Redo")
    static let mergeUndoFailedTitle = t("元に戻せませんでした", "Could Not Undo")
    static func mergeUndoChanged(_ path: String) -> String {
        t("\(path)\n\nこのファイルは、適用のあとに別の場所で書き換えられています。上書きしないよう、戻すのをやめました。",
          "\(path)\n\nThis file was changed elsewhere after the apply. Undo was cancelled so nothing is overwritten.")
    }
    static let mergeWriteFailedTitle = t("書き込めませんでした", "Could Not Write File")
    static func mergeWriteFailed(_ path: String, _ why: String) -> String {
        t("\(path)\n\(why)", "\(path)\n\(why)")
    }
    static let menuWindow       = t("ウインドウ", "Window")

    // MARK: - ツールバー

    static let toolOpen         = t("開く", "Open")
    static let toolTimeMachine  = t("タイムマシン", "Time Machine")

    // MARK: - タイムマシン

    static let timeMachineTitle = t("過去のスナップショットと比較", "Compare with Snapshot")
    static let timeMachineTargetFile = t("対象ファイル:", "Target file:")
    static let timeMachineNotKept = t("この比較は、秘密の値を守るため、履歴に残していません（Terraform の state / plan）",
                                      "This comparison is not kept in the history, to protect secret values (Terraform state / plan)")
    static let timeMachineEmpty = t("このファイルの過去のスナップショットはありません", "No snapshots available for this file")
    static let timeMachineCompareButton = t("新しいタブで比較", "Compare in New Tab")
    static let timeMachineDate  = t("記録日時", "Timestamp")
    static let timeMachineOperation = t("操作 / 内容", "Event / Note")
    static let timeMachineSize  = t("サイズ", "Size")
    static let timeMachineSnapshotPrefix = t("スナップショット", "Snapshot")
    static let timeMachineCurrent = t("現在（最新）", "Current (Latest)")
    static let timeMachineRestore = t("この時点に復元", "Restore")
    static let timeMachineRestoreConfirm = t("このスナップショットの内容をファイルに書き戻しますか？", "Restore this snapshot to file?")
    static let timeMachineClose   = t("閉じる", "Close")
    static let timeMachineShowAll = t("全体を表示", "Show Entire File")

    // MARK: - 窓

    static let dropHint         = t("ここに 2 つのファイルをドロップ", "Drop two files here")
    static let dropHintAlt      = t("または ⌘O で選ぶ", "or press ⌘O to choose")
    static let recentHeader     = t("最近の比較", "Recent comparisons")
    static let closeTab         = t("このタブを閉じる", "Close Tab")
    static let newTabTitle      = t("新規", "New")
    static let menuOpenByPath   = t("パスを指定して開く…", "Open by Path…")
    static let pathDialogTitle  = t("パスを指定して開く", "Open by Path")
    static let pathDialogMessage = t("パスを貼り付けるか、「選ぶ…」から指定します。ssh 先は host:/パス でも指定できます。片方だけなら、もう片方は今のままです。",
                                     "Paste paths or click “Choose…”. A server can be given as host:/path. If you fill only one, the other stays as it is.")
    static let pathPlaceholder  = t("空のままなら今のまま（~/ も使えます）", "Leave empty to keep the current one (~/ works)")
    static let pathOpen         = t("開く", "Open")
    static let pathCancel       = t("キャンセル", "Cancel")
    static let pathNeedOne      = t("パスを 1 つ以上入れてください。", "Enter at least one path.")
    static func pathNotFound(_ p: String) -> String { t("見つかりません: \(p)", "Not found: \(p)") }
    static func pathNotAbsolute(_ p: String) -> String {
        t("絶対パスか ~/ で始めてください: \(p)", "Start with an absolute path or ~/ : \(p)")
    }
    static let openTitle        = t("比べる 2 つのファイルを選ぶ", "Choose the two files to compare")
    static let openFirstMessage = t("2 つ選んで開くか、1 つ（左）を選んで続けて右を選びます",
                                    "Choose two items to open now, or one for the left to choose the right next.")
    static let openSecondTitle  = t("右を選ぶ（2 / 2）", "Choose the Right (2 of 2)")
    static func openSecondMessage(left: String, isFolder: Bool) -> String {
        if isFolder {
            return t("左: \(left) — 右に置くフォルダを選ぶ", "Left: \(left) — Choose the folder for the right")
        }
        return t("左: \(left) — 右に置くファイルを選ぶ", "Left: \(left) — Choose the file for the right")
    }
    static let openSecondPrompt = t("開く", "Open")
    static let openTooMany      = t("1 つ（左）か 2 つ選んでください", "Please choose one item (for the left) or two items.")
    static let identical        = t("違いはありません", "No differences")
    static let spotsHeader      = t("違い", "Differences")
    static let structuredRoot   = t("（ルート）", "(root)")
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
    static func hunkAdded(_ n: Int) -> String { t("\(n) 行を追加", "\(n) added") }
    static func collapsedLines(_ n: Int) -> String { t("⋯ 同じ \(n) 行 ⋯", "⋯ \(n) identical lines ⋯") }
    // 画像
    static let highlightDifferences = t("違う画素に印", "Highlight differences")
    static let modeSideBySide       = t("並べる", "Side by side")
    static let modeOnion            = t("透かす", "Onion skin")
    static let modeSwipe            = t("拭く", "Swipe")
    static let zoomFit              = t("全体", "Fit")
    static let toleranceTitle       = t("しきい値", "Tolerance")
    static let autoAlign            = t("自動位置合わせ", "Auto Align")
    static let autoAlignFailed      = t("信頼できる位置合わせが見つかりませんでした。手動でずらして比較してください。",
                                        "Couldn't find a reliable alignment. Adjust the image position manually.")
    static let offsetReset          = t("ずらしを戻す", "Reset offset")
    static func offsetLabel(_ x: Int, _ y: Int) -> String { t("ずらし (\(x), \(y))", "offset (\(x), \(y))") }
    static func comparedShifted(_ x: Int, _ y: Int, overlap: Int?) -> String {
        let o = overlap.map { "  ·  " + t("重なった \(fmt($0)) 画素だけ", "\(fmt($0)) overlapping pixels only") } ?? ""
        return t("右を (\(x), \(y)) にずらして比較", "right shifted by (\(x), \(y))") + o
    }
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
    // フォルダ・zip の一覧
    static let listPath    = t("パス", "Path")
    static let listSame    = t("同じ", "same")
    static let listChanged = t("違う", "changed")
    static func listIdentical(_ n: Int, kind: ListKind) -> String {
        switch kind {
        case .archive: return t("違いはありません ── 中の \(fmt(n)) 個が一致", "No differences — \(fmt(n)) files inside match")
        case .folder:  return t("違いはありません ── \(fmt(n)) 個が一致", "No differences — \(fmt(n)) files match")
        }
    }
    static let listOpenHint = t("行をダブルクリックで、その 2 本を開く", "Double-click a row to open that pair")
    // Word
    static func docxOthers(_ n: Int) -> String {
        t("本文以外の部品が \(n) 個違う（書式・画像・プロパティ）", "\(n) other parts differ (formatting, media, properties)")
    }
    // MARK: - SQLite（スキーマだけ。行のデータは、読まない・出さない）

    static let sqliteRowsNotCompared = t("行のデータは比べていません（スキーマだけ）", "Row data was not compared (schema only)")
    static let sqliteDefinitionBefore = t("定義（制約・外部キーなど）: 変更前", "definition (constraints, foreign keys, …): before")
    static let sqliteDefinitionAfter = t("定義（制約・外部キーなど）: 変更後", "definition (constraints, foreign keys, …): after")
    /// `why` は、`SQLiteText.ReadError`（すでに「SQLite のスキーマを読めません（…）」の形）をそのまま受ける。
    static func sqliteFellBack(_ why: String) -> String { t("\(why)。16 進で並べています", "\(why). Showing hex instead") }
    static func sqliteCannotRead(_ why: String) -> String { t("SQLite のスキーマを読めません（\(why)）", "Cannot read the SQLite schema (\(why))") }
    static let sqliteKept = t("この比較は、行のデータが入りうるため、履歴に残していません（SQLite）",
                              "This comparison is not kept in the history, because row data may be in the files (SQLite)")
    static func sqliteSummary(_ n: Int) -> String { t("SQLite のスキーマ: \(n) 件の違い", "SQLite schema: \(n) difference(s)") }

    // MARK: - Terraform の state / plan（秘密は常に伏せる）

    static let terraformRoot          = t("(全体)", "(root)")
    static let terraformActions       = t("動作", "actions")
    static let terraformSecret        = t("(秘密の値)", "(sensitive value)")
    static let terraformSecretChanged = t("(秘密の値が変わった)", "(sensitive value changed)")
    static let terraformSecretAdded   = t("(秘密の値が増えた)", "(sensitive value added)")
    static let terraformSecretRemoved = t("(秘密の値が消えた)", "(sensitive value removed)")
    static let terraformMixed = t("片方だけが Terraform の state / plan です（または、state と plan の取り合わせです）。秘密の値を画面に出さないため、比べません。",
                                  "Only one of the two is a Terraform state or plan (or one is a state and the other a plan). Not compared, to keep secret values out of view.")
    static func terraformHidden(_ n: Int) -> String {
        t("秘密の値 \(n) 件を伏せています（画面にも履歴にも残しません）", "\(n) sensitive value(s) hidden — kept out of the window and the history")
    }

    static func docxIdentical(_ n: Int) -> String { t("本文に違いはありません（\(n) 段落）", "No differences in the text (\(n) paragraphs)") }
    // PDF
    static let pdfModeVisual = t("見た目", "Rendering")
    static let pdfModeText   = t("文字", "Text")
    static func pdfPageCount(_ a: Int, _ b: Int) -> String { t("ページ数が違う ── \(a) と \(b)", "Page count differs — \(a) vs \(b)") }
    static func pdfCommonSame(_ n: Int) -> String { t("共通の \(n) ページに違いはない", "the \(n) pages in common are identical") }
    static func pdfSummary(differing: Int, of n: Int) -> String { t("\(n) ページ中 \(differing) ページが違う", "\(differing) of \(n) pages differ") }
    static let pdfTextSame  = t("文字は同じ ── 違うのは見た目だけ", "text identical — only the rendering differs")
    static func pdfTextDiffers(_ n: Int) -> String { t("文字が \(n) 行違う", "text differs in \(n) lines") }
    static let pdfNoText    = t("比べる文字が無い（スキャン？）", "no text to compare (scanned?)")
    static func pdfRegion(_ r: PDFRegion) -> String {
        let mm = { (v: Double) in String(Int(v.rounded())) }
        return t("上 \(mm(r.top)) mm 左 \(mm(r.left)) mm  \(mm(r.width)) × \(mm(r.height)) mm",
                 "top \(mm(r.top)) mm, left \(mm(r.left)) mm, \(mm(r.width)) × \(mm(r.height)) mm")
    }
    static func pdfPageSize(_ a: PDFPageSize, _ b: PDFPageSize) -> String {
        let mm = { (v: Double) in String(Int(v.rounded())) }
        return t("紙の大きさが違う ── \(mm(a.width)) × \(mm(a.height)) と \(mm(b.width)) × \(mm(b.height)) mm",
                 "page size differs — \(mm(a.width)) × \(mm(a.height)) vs \(mm(b.width)) × \(mm(b.height)) mm")
    }
    static func pdfRenderedAt(_ dpi: Int) -> String { t("\(dpi) dpi で描いて重ねる。位置は紙の上の mm", "rendered at \(dpi) dpi; positions in mm on the page") }
    static let pdfTextNote  = t("文字を 1 行ずつ。[p.N] がページの境。注釈も含む", "text line by line; [p.N] marks pages; annotations included")
    // フォント
    static let fontColChar    = t("文字", "Character")
    static let fontColOverlay = t("重ね", "Overlay")
    static func fontIdentical(_ n: Int) -> String { t("違いはありません ── \(fmt(n)) 字の字形が同じ", "No differences — \(fmt(n)) glyphs render the same") }
    static func fontSameGlyphs(_ n: Int) -> String { t("両方が持つ \(fmt(n)) 字の字形は同じ", "the \(fmt(n)) glyphs both have render the same") }
    static func fontSummary(changed: Int, of n: Int) -> String { t("\(fmt(n)) 字中 \(fmt(changed)) 字の字形が違う", "\(fmt(changed)) of \(fmt(n)) glyphs render differently") }
    static func fontOnly(_ side: String, _ n: Int) -> String { "\(side) \(fmt(n))" }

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
    static let remoteConnecting  = t("ssh 先へ繋いでいます…", "Connecting over ssh…")
    static func remoteMissing(_ what: String) -> String { t("ssh 先に見つかりません: \(what)", "Not found over ssh: \(what)") }
    static func remoteMismatch(_ a: String, _ b: String) -> String {
        t("フォルダとファイルは比べられません: \(a) と \(b)", "Can’t compare a folder with a file: \(a) and \(b)")
    }
    static func remoteFailed(_ what: String, _ why: String) -> String {
        t("ssh で取れませんでした: \(what)\n\(why)", "Couldn’t reach it over ssh: \(what)\n\(why)")
    }
    static let remoteNeedsBoth   = t("ssh 先は、もう片方も指定してください（今のタブにもう片方が無いので）。",
                                     "Enter the other side too (this tab has no other side to pair with).")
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

    // MARK: - Git 連携

    static let prefsGitIntegration   = t("Git連携:", "Git integration:")
    static let gitNoClientsFound     = t("gitクライアントが見つかりませんでした", "No git clients were found")
    static let gitUnsupported        = t("非対応", "Unsupported")
    static let gitRegistered         = t("登録済み", "Registered")
    static let gitNotRegistered      = t("未登録", "Not registered")
    static let gitRegisterButton     = t("登録", "Register")
    static let gitUnregisterButton   = t("解除", "Unregister")
    static let gitShowInstructions   = t("手順を見る…", "Show instructions…")
    static let gitCopyCommand        = t("コピー", "Copy")
    static let cancel                = t("キャンセル", "Cancel")
    static let gitOverwriteConfirmTitle = t("上書きしますか？", "Overwrite existing setting?")
    static func gitOverwriteConfirmMessage(_ existing: String) -> String {
        t("現在 diff.tool には「\(existing)」が設定されています。MrkDiff に置き換えますか？",
          "diff.tool is currently set to “\(existing)”. Replace it with MrkDiff?")
    }
    static let gitOverwriteConfirmOK  = t("置き換える", "Replace")
    static let gitRegisteredTitle     = t("登録しました", "Registered")
    static let gitNoExecutable = t("MrkDiff の実行ファイルの場所が分からないため、登録しませんでした。アプリを /Applications に置いて、起動し直してください",
                                   "Could not find MrkDiff's executable, so nothing was registered. Move the app to /Applications and relaunch")
    static func gitPartialRegistration(_ leftover: String) -> String {
        t("登録に失敗し、設定を元に戻すことにも失敗しました。次の設定が、git に残っています: \(leftover)。ターミナルで `git config --global --edit` を開いて、確かめてください",
          "Registration failed and the rollback failed too. These settings are still in git: \(leftover). Open `git config --global --edit` in a terminal to check")
    }
    static let gitConfigWriteFailed   = t("git の設定を書き込めませんでした（git が見つからないか、コマンドが失敗しました）",
                                          "Could not write the git configuration (git was not found, or the command failed)")
    static func gitTowerWriteFailed(_ error: Error) -> String {
        t("Tower の設定を書き込めませんでした: \(error.localizedDescription)",
          "Could not write Tower's configuration: \(error.localizedDescription)")
    }
    static func gitInstructionsTitle(_ client: String) -> String {
        t("\(client) への設定方法", "How to set this up in \(client)")
    }
}
