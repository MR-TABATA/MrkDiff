import AppKit
import MrDiffCore

/// 片側のファイルについて、編集・保存に要る事実。**元のバイト列に必ず戻せる側だけ**編集を許す。
struct EditSource {
    let url: URL?
    /// 読み込んだときの中身（保存の前に、ディスクがこのままかを確かめる。変更の有無の基準でもある）。
    var original: Data
    /// 書き戻すときの改行。
    let eol: String
    /// 元のファイルの末尾に改行があったか（無ければ、無いまま書く）。
    let hadFinalNewline: Bool
    let editable: Bool
    /// 編集できない理由（編集できるときは nil）。
    let note: String?

    /// 表の本文（各行の後ろに LF）を、元の流儀（改行・末尾改行）のバイト列にする。
    func data(forRealText text: String) -> Data {
        if text.isEmpty { return Data() }
        let out = eol == "\n" ? text : text.replacingOccurrences(of: "\n", with: eol)
        var d = Data(out.utf8)
        let tail = Data(eol.utf8)
        if !hadFinalNewline, d.suffix(tail.count) == tail { d.removeLast(tail.count) }
        return d
    }

    /// `isLocalFile` は、手元の普通のファイルか（ssh 先・クリップボードは false）。
    static func make(url: URL?, source: TextSource, isLocalFile: Bool) -> EditSource {
        let data = source.data
        let kind = StatusInfo.lineEnding(of: data)
        let eol = kind == .crlf ? "\r\n" : (kind == .cr ? "\r" : "\n")
        let last = data.last
        let probe = EditSource(url: url, original: data, eol: eol, hadFinalNewline: last == 0x0A || last == 0x0D,
                               editable: false, note: nil)
        func no(_ note: String) -> EditSource {
            EditSource(url: url, original: data, eol: eol, hadFinalNewline: probe.hadFinalNewline, editable: false, note: note)
        }
        guard isLocalFile, url != nil else { return no(S.t("手元のファイルではないので編集できません", "Not a local file")) }
        guard String(data: data, encoding: .utf8) != nil else { return no(S.t("UTF-8 ではないので編集できません", "Not UTF-8")) }
        // 表の本文から書き戻した結果が、元のバイト列と一致する側だけ（改行の混在などは、ここで落ちる）。
        let text = (0..<source.count).map { source.line($0) + "\n" }.joined()
        guard probe.data(forRealText: text) == data else { return no(S.t("改行などを元のまま戻せないので編集できません", "Cannot be written back unchanged")) }
        return EditSource(url: url, original: data, eol: eol, hadFinalNewline: probe.hadFinalNewline, editable: true, note: nil)
    }
}

/// 編集できる 2 画面のテキスト比較（WinMerge の形）。小さいファイルだけ。
///
/// 左右とも `NSTextView`。**行をそろえる**ために、片側にしか無い行の反対側には、本文ではない
/// 「ゴースト行」（空の 1 行）を入れて、左右の行数を同じにする。行の高さは固定にして、
/// 日本語などで 1 行だけ高くなって、左右がずれることを防ぐ。
/// 保存のときは、ゴースト行を除いて書く（`ghostRows`）。
///
/// 手順 1（いまここ）は、見るだけ。見た目を `TextTable` と同じにして、左右を同期スクロールする。
@MainActor
final class TextEditPane: NSObject, DiffPane, NSTextViewDelegate {

    private let container = NSView()
    private let leftScroll = NSScrollView()
    private let rightScroll = NSScrollView()
    private let leftText = LineBandTextView()
    private let rightText = LineBandTextView()
    private let leftNumbers = LineNumberView()
    private let rightNumbers = LineNumberView()
    private let spine = EditSpineView()
    let map = DiffMapView()
    var view: NSView { container }
    var scrollView: NSScrollView { rightScroll }

    /// ゴースト行の目印（ゴーストの改行の文字に付ける）。
    nonisolated static let ghostKey = NSAttributedString.Key("mrkdiff.ghost")

    private(set) var rows: TextRows
    /// 入力が止まってから、比較をやり直すまでの待ち。
    private var settleTimer: Timer?
    static let settleDelay: TimeInterval = 0.3
    private var rebuilding = false
    private var baseAttributes: [NSAttributedString.Key: Any] = [:]
    private var currentSpot: Int? { didSet { map.currentSpan = currentSpot } }
    private var syncing = false

    /// 表示の行 → ゴースト行か（左・右）。
    private(set) var leftGhost: [Bool] = []
    private(set) var rightGhost: [Bool] = []

    /// 左右の、編集・保存に要る事実。保存したら、`original` を新しい中身に替える。
    private(set) var leftSource: EditSource
    private(set) var rightSource: EditSource
    private var dirtyCache = false
    /// 「保存しない」と答えたあと、確認を繰り返さないための印。
    private var discarded = false
    /// 未保存の有無が変わったとき。
    var onDirtyChange: ((Bool) -> Void)?

    /// 取り消しの履歴（入力が止まるたびの、左右の本文）。
    private struct EditState: Equatable { var left: String; var right: String }
    private var history: [EditState] = []
    private var historyIndex = 0
    private static let historyByteBudget = 64_000_000

    init(rows: TextRows, left: EditSource, right: EditSource) {
        self.rows = rows
        self.leftSource = left
        self.rightSource = right
        super.init()
        configure(leftText, in: leftScroll, showsVerticalScroller: false)
        configure(rightText, in: rightScroll, showsVerticalScroller: false)   // 縦のバーは出さない（右端の違いの地図が、位置の枠のドラッグで、バーの代わりをする。2 本は、しつこい・2026-11-16）
        layout()
        rebuild()
        leftText.isEditable = left.editable
        rightText.isEditable = right.editable
        history = [EditState(left: Self.realText(of: leftText), right: Self.realText(of: rightText))]
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
    }

    // MARK: - 組み立て

    private func configure(_ tv: LineBandTextView, in scroll: NSScrollView, showsVerticalScroller: Bool) {
        tv.isEditable = true
        tv.isSelectable = true
        tv.delegate = self
        tv.isRichText = true
        tv.allowsUndo = false     // 標準の取り消しは、ゴースト行の入れ直しで壊れる（自前の履歴は手順 3）
        tv.usesFontPanel = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.textContainerInset = NSSize(width: 4, height: 0)
        // 折り返さない（折り返すと、左右の行の高さが変わって、そろわない）。
        tv.isHorizontallyResizable = true
        tv.isVerticallyResizable = true
        tv.autoresizingMask = []
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.textContainer?.widthTracksTextView = false
        tv.textContainer?.containerSize = NSSize(width: 1_000_000, height: CGFloat.greatestFiniteMagnitude)
        scroll.documentView = tv
        scroll.hasVerticalScroller = showsVerticalScroller
        scroll.hasHorizontalScroller = true
        scroll.borderType = .noBorder
        scroll.contentView.postsBoundsChangedNotifications = true
    }

    private func layout() {
        leftNumbers.source = leftText
        rightNumbers.source = rightText
        for v in [leftNumbers, leftScroll, spine, rightNumbers, rightScroll, map] {
            v.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(v)
        }
        NSLayoutConstraint.activate([
            leftNumbers.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            leftNumbers.topAnchor.constraint(equalTo: container.topAnchor),
            leftNumbers.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            leftNumbers.widthAnchor.constraint(equalToConstant: LineNumberView.width),
            leftScroll.leadingAnchor.constraint(equalTo: leftNumbers.trailingAnchor),
            leftScroll.topAnchor.constraint(equalTo: container.topAnchor),
            leftScroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            spine.leadingAnchor.constraint(equalTo: leftScroll.trailingAnchor),
            spine.topAnchor.constraint(equalTo: container.topAnchor),
            spine.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            spine.widthAnchor.constraint(equalToConstant: MergeGutterCell.width),
            rightNumbers.leadingAnchor.constraint(equalTo: spine.trailingAnchor),
            rightNumbers.topAnchor.constraint(equalTo: container.topAnchor),
            rightNumbers.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            rightNumbers.widthAnchor.constraint(equalToConstant: LineNumberView.width),
            rightScroll.leadingAnchor.constraint(equalTo: rightNumbers.trailingAnchor),
            rightScroll.topAnchor.constraint(equalTo: container.topAnchor),
            rightScroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            rightScroll.widthAnchor.constraint(equalTo: leftScroll.widthAnchor),
            map.leadingAnchor.constraint(equalTo: rightScroll.trailingAnchor),
            map.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            map.topAnchor.constraint(equalTo: rightScroll.contentView.topAnchor),
            map.bottomAnchor.constraint(equalTo: rightScroll.contentView.bottomAnchor),
            map.widthAnchor.constraint(equalToConstant: DiffMapView.width),
        ])
        spine.source = leftText
        spine.onToggle = { [weak self] index, target in self?.toggleCheck(hunk: index, target: target) }
        map.onJump = { [weak self] row in self?.scrollTo(row: row, centered: true) }
        map.onAlign = { [weak self] rows, y in self?.scrollTo(rows: rows, centerAtY: y) }
        map.onLayout = { [weak self] in self?.updateMapViewport() }
        map.onScrollTop = { [weak self] row in self?.scrollTo(row: row, centered: false) }
        for (clip, other) in [(leftScroll.contentView, rightScroll.contentView), (rightScroll.contentView, leftScroll.contentView)] {
            NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scrolled(from: clip, to: other) }
            }
        }
    }

    /// 縦は左右で同じ位置に保つ（横は別々）。
    private func scrolled(from clip: NSClipView, to other: NSClipView) {
        guard !syncing else { return }
        if abs(other.bounds.origin.y - clip.bounds.origin.y) > 0.5 {
            syncing = true
            other.scroll(to: NSPoint(x: other.bounds.origin.x, y: clip.bounds.origin.y))
            (other.superview as? NSScrollView)?.reflectScrolledClipView(other)
            syncing = false
        }
        spine.needsDisplay = true
        leftNumbers.needsDisplay = true
        rightNumbers.needsDisplay = true
        updateMapViewport()
    }

    private var rowHeight: CGFloat { (Settings.fontSize * 1.4).rounded() }

    /// 左右の本文を組み直す。ゴースト行を入れて、行数をそろえる。
    private func rebuild() {
        let font = Settings.font(weight: .regular)
        let bold = Settings.font(weight: .bold)
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = rowHeight
        style.maximumLineHeight = rowHeight
        style.lineBreakMode = .byClipping
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Settings.text, .paragraphStyle: style]
        baseAttributes = base
        for tv in [leftText, rightText] { tv.typingAttributes = base }
        let bg = Settings.background ?? .textBackgroundColor
        for tv in [leftText, rightText] { tv.backgroundColor = bg; tv.insertionPointColor = Settings.text }

        let l = buildSide(.left, base: base, bold: bold), r = buildSide(.right, base: base, bold: bold)
        if !checks.isEmpty { checks = [:]; onChecksChanged?(0) }   // 比べ直したら、違いの番号がずれる。チェックは、持ち越さない
        rebuilding = true
        leftText.textStorage?.setAttributedString(l.text)
        rightText.textStorage?.setAttributedString(r.text)
        rebuilding = false
        let kinds = rows.rows.map(\.kind)
        leftText.layout(tints: l.tints, ghosts: l.ghosts, starts: l.starts, kinds: kinds)
        rightText.layout(tints: r.tints, ghosts: r.ghosts, starts: r.starts, kinds: kinds)
        leftGhost = l.ghosts; rightGhost = r.ghosts
        leftNumbers.labels = l.labels
        rightNumbers.labels = r.labels
        spine.kinds = rows.rows.map(\.kind)
        spine.hunkRows = rows.hunks.map(\.row)
        spine.canLeft = leftSource.editable
        spine.canRight = rightSource.editable
        map.totalRows = rows.rowCount
        map.spans = DiffMapView.spans(from: rows.hunks) { $0 }
        updateMapViewport()
    }

    /// 片側（左か右）の本文と、行ごとの色・空白行の印・行の頭の位置・行番号。
    private struct BuiltSide {
        let text: NSAttributedString
        let tints: [NSColor?]
        let ghosts: [Bool]
        let starts: [Int]
        let labels: [String]
    }

    private func buildSide(_ side: TextTable.Side, base: [NSAttributedString.Key: Any], bold: NSFont) -> BuiltSide {
        let out = NSMutableAttributedString()
        var tints: [NSColor?] = [], ghosts: [Bool] = [], starts: [Int] = [], labels: [String] = []
        for r in rows.rows {
            let text = side == .left ? rows.leftText(r) : rows.rightText(r)
            let number = side == .left ? r.left : r.right
            starts.append(out.length)
            let changed = r.kind == .changed
            let line = NSMutableAttributedString(string: (text ?? "") + "\n", attributes: base)
            if changed, text != nil { line.addAttribute(.foregroundColor, value: TextTable.Tint.changedText, range: NSRange(location: 0, length: line.length)) }
            if let text, !text.isEmpty {
                let (l, rr) = rows.inlineRanges(r)
                let chars = Array(text)
                for range in (side == .left ? l : rr) {
                    let lo = min(range.lowerBound, chars.count), hi = min(range.upperBound, chars.count)
                    guard hi > lo else { continue }
                    let ns = NSRange(location: String(chars[0..<lo]).utf16.count, length: String(chars[lo..<hi]).utf16.count)
                    line.addAttribute(.backgroundColor, value: TextTable.Tint.inline, range: ns)
                    if changed { line.addAttribute(.font, value: bold, range: ns) }
                }
            }
            if text == nil {   // ゴースト行：改行の文字に目印
                line.addAttribute(Self.ghostKey, value: true, range: NSRange(location: line.length - 1, length: 1))
            }
            out.append(line)
            ghosts.append(text == nil)
            tints.append(TextTable.tint(for: r.kind, side: side))
            labels.append(number.map { String($0 + 1) } ?? "")
        }
        return BuiltSide(text: out, tints: tints, ghosts: ghosts, starts: starts, labels: labels)
    }

    private func updateMapViewport() {
        let rect = rightText.visibleRect
        let visible = rightText.paragraphs(in: rect)
        map.visible = visible.first.flatMap { f in visible.last.map { f.index..<($0.index + 1) } }
        // 文書が見える高さより短いときは、地図の上のほうだけを使う（行の位置と、帯の位置をそろえる）。
        let clip = rightScroll.contentView.bounds.height
        if let lm = rightText.layoutManager, let tc = rightText.textContainer, clip > 0 {
            let doc = lm.usedRect(for: tc).height + rightText.textContainerOrigin.y
            map.contentFraction = doc > 0 ? min(1, doc / clip) : 1
        }
    }

    // MARK: - 編集

    func textDidChange(_ notification: Notification) {
        guard !rebuilding else { return }
        // 行の位置（段落の先頭）は、打つたびに取り直す。行数が変わったら、帯と番号は、組み直すまで出さない。
        for (tv, numbers) in [(leftText, leftNumbers), (rightText, rightNumbers)] {
            // 呼び出しが、段落の位置を更新する（副作用）ので、`where` に入れず、`if` で呼ぶ。
            // swiftlint:disable:next for_where
            if tv.refreshStarts() { numbers.labels = []; spine.kinds = [] }
        }
        spine.hunkRows = []   // 反映するまで、矢印は出さない（違いの番号が入れ替わるため）
        scheduleSettle()
    }

    /// 文字が入るすべての道（貼り付け・「書式を合わせて貼り付け」・ドラッグ・サービス）で、改行を LF にそろえる。
    /// CR・CRLF・U+2028/9 がそのまま入ると、行の数え方が、比較とずれ、保存で改行が混ざる。
    func textView(_ textView: NSTextView, shouldChangeTextIn affectedCharRange: NSRange, replacementString: String?) -> Bool {
        guard let s = replacementString, s.utf8.contains(0x0D) || s.contains("\u{2028}") || s.contains("\u{2029}") else { return true }
        textView.insertText(Self.normalizeNewlines(s), replacementRange: affectedCharRange)   // そろえた文字列は、もう一度ここへ来ても、通る
        return false
    }

    /// CR・CRLF・U+2028/9 を、LF にそろえる。
    nonisolated static func normalizeNewlines(_ s: String) -> String {
        s.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n").replacingOccurrences(of: "\u{2029}", with: "\n")
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !rebuilding, let tv = notification.object as? LineBandTextView else { return }
        tv.typingAttributes = baseAttributes   // 隣の行の目印・太字・背景を、打つ文字に引き継がない
    }

    private func scheduleSettle() {
        settleTimer?.invalidate()
        settleTimer = Timer.scheduledTimer(withTimeInterval: Self.settleDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.settle() }
        }
    }

    /// 入力が止まって、変換中でもないとき：左右の本文から比較をやり直し、ゴースト行を入れ直す。
    /// カーソルと、縦横のスクロール位置は保つ。
    func settle() {
        settleTimer?.invalidate()
        guard !leftText.hasMarkedText(), !rightText.hasMarkedText() else { scheduleSettle(); return }
        let carets = [(leftText, Self.carets(of: leftText)), (rightText, Self.carets(of: rightText))]
        let scrolls = [leftScroll.contentView.bounds.origin, rightScroll.contentView.bounds.origin]
        let leftReal = Self.realText(of: leftText), rightReal = Self.realText(of: rightText)
        recordHistory(EditState(left: leftReal, right: rightReal))
        rows = TextRows(diff: Self.compare(leftReal, rightReal, ignoreWhitespace: Settings.ignoreWhitespace), collapseIdentical: false)
        currentSpot = nil
        rebuild()
        syncing = true
        for (clip, o) in zip([leftScroll.contentView, rightScroll.contentView], scrolls) {
            clip.scroll(to: o)
            (clip.superview as? NSScrollView)?.reflectScrolledClipView(clip)
        }
        syncing = false
        for (tv, c) in carets { restore(c, in: tv, side: tv === leftText ? .left : .right) }
        spine.needsDisplay = true
        leftNumbers.needsDisplay = true
        rightNumbers.needsDisplay = true
        updateMapViewport()
        refreshDirty()
        onChanged?()
    }

    // MARK: - 未保存・保存

    /// 保存されていない変更があるか（「保存しない」と答えたあとは false）。
    /// 入力の反映待ち・変換中は、キャッシュが古いので、その場で計算する（⌘S や閉じるの確認が、取りこぼさない）。
    var isDirty: Bool {
        guard !discarded else { return false }
        if settleTimer?.isValid == true || leftText.hasMarkedText() || rightText.hasMarkedText() { return computeDirty() }
        return dirtyCache
    }

    private func computeDirty() -> Bool {
        (leftSource.editable && leftSource.data(forRealText: Self.realText(of: leftText)) != leftSource.original)
            || (rightSource.editable && rightSource.data(forRealText: Self.realText(of: rightText)) != rightSource.original)
    }

    /// 入力が、まだ反映待ちなら、いま反映する（保存・閉じるの前に呼ぶ）。
    func flushPending() {
        if settleTimer?.isValid == true { settle() }
    }

    private func refreshDirty() {
        let was = isDirty
        dirtyCache = computeDirty()
        if discarded && dirtyCache { discarded = false }
        if was != isDirty { onDirtyChange?(isDirty) }
    }

    /// 書き出すもの（変更のある、編集できる側だけ）。
    func pendingWrites() -> [(left: Bool, url: URL, data: Data, original: Data)] {
        flushPending()
        var out: [(Bool, URL, Data, Data)] = []
        if leftSource.editable, let url = leftSource.url {
            let d = leftSource.data(forRealText: Self.realText(of: leftText))
            if d != leftSource.original { out.append((true, url, d, leftSource.original)) }
        }
        if rightSource.editable, let url = rightSource.url {
            let d = rightSource.data(forRealText: Self.realText(of: rightText))
            if d != rightSource.original { out.append((false, url, d, rightSource.original)) }
        }
        return out
    }

    /// 書き込みが済んだ。以後の基準を、書いた中身にする（取り消しの履歴は残す）。
    func didSave(left: Bool, data: Data) {
        if left { leftSource.original = data } else { rightSource.original = data }
        refreshDirty()
    }

    /// 「保存しない」：確認を繰り返さない。
    func discardChanges() {
        discarded = true
        onDirtyChange?(false)
    }

    /// 編集できない側があれば、その理由（ステータスバーに出す）。
    var notEditableNote: String? {
        switch (leftSource.note, rightSource.note) {
        case (nil, nil): return nil
        case (let l?, nil): return "\(S.left): \(l)"
        case (nil, let r?): return "\(S.right): \(r)"
        case (let l?, let r?): return l == r ? l : "\(S.left): \(l) / \(S.right): \(r)"
        }
    }

    // MARK: - 違いの適用（[→][←]）

    /// 選んでいる違い（無ければ nil）。メニューの「右へ適用・左へ適用」が使う。
    /// 真ん中の矢印（▷ ◁）でチェックを入れた違い（違いの添字 → 書き換える側）。比べ直すたびに、空に戻る。
    private(set) var checks: [Int: TextRows.MergeTarget] = [:] { didSet { spine.checks = checks } }
    /// チェックが増減したとき（件数）。窓の「適用」ボタンの出し分けに使う。
    var onChecksChanged: ((Int) -> Void)?

    func toggleCheck(hunk: Int, target: TextRows.MergeTarget) {
        guard rows.hunks.indices.contains(hunk), canApply(into: target) else { NSSound.beep(); return }
        if checks[hunk] == target { checks[hunk] = nil } else { checks[hunk] = target }
        onChecksChanged?(checks.count)
    }

    func clearChecks() {
        guard !checks.isEmpty else { return }
        checks = [:]
        onChecksChanged?(0)
    }

    /// チェックした違いを、後ろから順に適用する（前の違いの番号は、後ろを適用してもずれない）。
    /// メモリ上の本文への適用なので、1 件ごとに取り消せる（⌘Z）。途中で適用できなければ、そこで止める。
    func applyChecked() {
        for (index, target) in checks.sorted(by: { $0.key > $1.key }) where !applyHunk(index, into: target) { break }
    }

    var selectedHunk: Int? { currentSpot }

    /// この向きへ適用できるか（書き込める側だけ）。
    func canApply(into target: TextRows.MergeTarget) -> Bool {
        target == .left ? leftSource.editable : rightSource.editable
    }

    /// 違い `index` を、`target` の側へ適用する。**保存はしない**（画面の本文だけを書き換える）。
    /// 取り消し・やり直しの履歴に積むので、⌘Z で戻せる。適用できたら true。
    @discardableResult
    func applyHunk(_ index: Int, into target: TextRows.MergeTarget) -> Bool {
        guard canApply(into: target) else { NSSound.beep(); return false }
        // 入力の反映待ちがあると、違いの番号がずれている。反映だけして、押し直してもらう。
        if settleTimer?.isValid == true { settle(); NSSound.beep(); return false }
        guard rows.hunks.indices.contains(index),
              let result = rows.mergeResult(hunk: index, into: target),
              let merged = String(data: result.data, encoding: .utf8) else { NSSound.beep(); return false }
        let old = history[historyIndex]
        var state = old
        if target == .left { state.left = merged } else { state.right = merged }
        guard state != old else { return false }
        recordHistory(state)
        apply(state, from: old)
        return true
    }

    // MARK: - 取り消し・やり直し

    /// 状態を積む。直前と同じなら積まない。やり直しの先は捨てる。容量を超えたら、古いものから捨てる。
    private func recordHistory(_ state: EditState) {
        guard state != history[historyIndex] else { return }
        // 変わっていない側は、前の文字列をそのまま使う（同じ領域を共有して、容量を食わない）。
        var s = state
        let prev = history[historyIndex]
        if s.left == prev.left { s.left = prev.left }
        if s.right == prev.right { s.right = prev.right }
        history.removeSubrange((historyIndex + 1)...)
        history.append(s)
        historyIndex = history.count - 1
        while history.count > 2, history.reduce(0, { $0 + $1.left.utf8.count + $1.right.utf8.count }) > Self.historyByteBudget {
            history.removeFirst(); historyIndex -= 1
        }
    }

    var canUndo: Bool { settleTimer?.isValid == true || historyIndex > 0 }
    var canRedo: Bool { settleTimer?.isValid != true && historyIndex < history.count - 1 }

    func undo() {
        flushPending()
        guard historyIndex > 0 else { NSSound.beep(); return }
        historyIndex -= 1
        apply(history[historyIndex], from: history[historyIndex + 1])
    }

    func redo() {
        guard historyIndex < history.count - 1 else { NSSound.beep(); return }
        historyIndex += 1
        apply(history[historyIndex], from: history[historyIndex - 1])
    }

    /// 状態を画面に戻す。カーソルは、変わった最初の行へ。
    private func apply(_ state: EditState, from old: EditState) {
        settleTimer?.invalidate()
        let scrolls = [leftScroll.contentView.bounds.origin, rightScroll.contentView.bounds.origin]
        rows = TextRows(diff: Self.compare(state.left, state.right, ignoreWhitespace: Settings.ignoreWhitespace), collapseIdentical: false)
        currentSpot = nil
        rebuild()
        syncing = true
        for (clip, o) in zip([leftScroll.contentView, rightScroll.contentView], scrolls) {
            clip.scroll(to: o)
            (clip.superview as? NSScrollView)?.reflectScrolledClipView(clip)
        }
        syncing = false
        let leftChanged = state.left != old.left
        let (tv, side, a, b) = leftChanged ? (leftText, TextTable.Side.left, state.left, old.left)
                                           : (rightText, TextTable.Side.right, state.right, old.right)
        let line = Self.firstDifferentLine(a, b)
        restore((Caret(line: line, column: 0), Caret(line: line, column: 0)), in: tv, side: side)
        refreshDirty()
        onChanged?()
    }

    /// 2 つの本文の、最初に違う行（0 始まり）。
    nonisolated static func firstDifferentLine(_ a: String, _ b: String) -> Int {
        let x = a.split(separator: "\n", omittingEmptySubsequences: false)
        let y = b.split(separator: "\n", omittingEmptySubsequences: false)
        for i in 0..<min(x.count, y.count) where x[i] != y[i] { return i }
        return min(x.count, y.count)
    }

    /// 比べ直す（読み込んだときと同じ、「空白を無視」の設定で）。
    static func compare(_ left: String, _ right: String, ignoreWhitespace: Bool) -> TextDiff {
        compareText(TextSource(text: left, ignoreWhitespace: ignoreWhitespace), TextSource(text: right, ignoreWhitespace: ignoreWhitespace))
    }

    /// 編集で比較が組み直されたとき（窓が、要約・違いの一覧を取り直す）。
    var onChanged: (() -> Void)?

    /// 本文の段落を数える。`ghost` は「空で、改行に目印がある行」だけ。
    /// 戻りは、各段落の（先頭の位置, ゴーストか）。末尾の改行の後ろの空は、段落に数えない。
    nonisolated static func scan(_ storage: NSTextStorage) -> [(start: Int, ghost: Bool)] {
        let ns = storage.string as NSString
        var out: [(Int, Bool)] = []
        var start = 0
        while start < ns.length {
            let nl = ns.range(of: "\n", options: [], range: NSRange(location: start, length: ns.length - start))
            if nl.location == NSNotFound { out.append((start, false)); break }
            let ghost = nl.location == start && storage.attribute(ghostKey, at: nl.location, effectiveRange: nil) != nil
            out.append((start, ghost))
            start = nl.location + 1
        }
        return out
    }

    /// 段落 `i` の中身の終わり（改行を含まない）。最後の段落は、末尾の改行があればそれも除く。
    nonisolated static func contentEnd(_ i: Int, _ paragraphs: [(start: Int, ghost: Bool)], _ ns: NSString) -> Int {
        if i + 1 < paragraphs.count { return paragraphs[i + 1].start - 1 }
        return ns.length > 0 && ns.character(at: ns.length - 1) == 0x0A ? ns.length - 1 : ns.length
    }

    /// ゴースト行を除いた、そのファイルの本文（各行の後ろに改行）。
    static func realText(of tv: NSTextView) -> String {
        guard let storage = tv.textStorage else { return "" }
        let ns = storage.string as NSString
        let paragraphs = scan(storage)
        var out = ""
        for (i, p) in paragraphs.enumerated() where !p.ghost {
            let end = contentEnd(i, paragraphs, ns)
            out += ns.substring(with: NSRange(location: p.start, length: max(0, end - p.start))) + "\n"
        }
        return out
    }

    /// カーソル（選択の始まりと終わり）を、「本物の何行目の何文字目か」で控える。
    private struct Caret { var line: Int; var column: Int }
    private static func carets(of tv: NSTextView) -> (Caret, Caret) {
        guard let storage = tv.textStorage else { return (Caret(line: 0, column: 0), Caret(line: 0, column: 0)) }
        let paragraphs = scan(storage)
        let sel = tv.selectedRange()
        func caret(at location: Int) -> Caret {
            var p = 0
            for (i, para) in paragraphs.enumerated() where para.start <= location { p = i }
            guard paragraphs.indices.contains(p) else { return Caret(line: paragraphs.filter { !$0.ghost }.count, column: 0) }
            let realBefore = paragraphs[..<p].filter { !$0.ghost }.count
            // ゴースト行にいたら、次の本物の行の頭へ。
            return paragraphs[p].ghost ? Caret(line: realBefore, column: 0)
                                       : Caret(line: realBefore, column: location - paragraphs[p].start)
        }
        return (caret(at: sel.location), caret(at: sel.location + sel.length))
    }

    private func restore(_ carets: (Caret, Caret), in tv: LineBandTextView, side: TextTable.Side) {
        guard let storage = tv.textStorage else { return }
        var rowOfLine: [Int: Int] = [:]
        for (k, r) in rows.rows.enumerated() { if let n = side == .left ? r.left : r.right { rowOfLine[n] = k } }
        let paragraphs = Self.scan(storage)
        func location(_ c: Caret) -> Int {
            guard let row = rowOfLine[c.line], paragraphs.indices.contains(row) else { return storage.length }
            let end = Self.contentEnd(row, paragraphs, storage.string as NSString)
            return paragraphs[row].start + min(c.column, max(0, end - paragraphs[row].start))
        }
        let a = location(carets.0), b = location(carets.1)
        rebuilding = true
        tv.setSelectedRange(NSRange(location: min(a, b), length: abs(b - a)))
        rebuilding = false
        tv.typingAttributes = baseAttributes
    }

    // MARK: - DiffPane

    var summary: String {
        let d = rows.diff
        return d.isIdentical ? S.identical : S.textSummary(changed: d.changed, added: d.added, removed: d.removed)
    }

    var spotTitles: [String] { TextTable.spotTitles(rows: rows, structuredLabels: nil) }

    func reveal(spot index: Int) {
        guard rows.hunks.indices.contains(index) else { return }
        currentSpot = index
        scrollTo(row: rows.hunks[index].row, centered: true)
    }

    private var topRow: Int { rightText.paragraphs(in: rightText.visibleRect).first?.index ?? 0 }

    func revealNextSpot() -> Int? {
        let next = currentSpot.map { $0 + 1 < rows.hunks.count ? $0 + 1 : nil } ?? rows.hunks.firstIndex { $0.row >= topRow }
        guard let next else { return nil }
        reveal(spot: next); return next
    }

    func revealPreviousSpot() -> Int? {
        let prev = currentSpot.map { $0 > 0 ? $0 - 1 : nil } ?? rows.hunks.lastIndex { $0.row < topRow }
        guard let prev else { return nil }
        reveal(spot: prev); return prev
    }

    /// 表示の `row` 行目へ。`centered` なら、画面の真ん中に。
    /// 行の範囲 `span` の中心が、本文の領域の上端から `y` の高さに来るように動かす（地図の帯を押したとき）。
    private func scrollTo(rows span: Range<Int>, centerAtY y: CGFloat) {
        guard rows.rowCount > 0 else { return }
        let first = min(max(span.lowerBound, 0), rows.rowCount - 1)
        let last = min(max(span.upperBound - 1, first), rows.rowCount - 1)
        guard let top = rightText.rect(ofParagraph: first), let bottom = rightText.rect(ofParagraph: last) else { return }
        let clip = rightScroll.contentView
        let target = NSRect(x: clip.bounds.origin.x, y: (top.minY + bottom.maxY) / 2 - y, width: clip.bounds.width, height: clip.bounds.height)
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        rightScroll.reflectScrolledClipView(clip)
    }

    private func scrollTo(row: Int, centered: Bool) {
        guard rows.rowCount > 0, let rect = rightText.rect(ofParagraph: min(max(row, 0), rows.rowCount - 1)) else { return }
        let clip = rightScroll.contentView
        let y = max(0, centered ? rect.midY - clip.bounds.height / 2 : rect.minY)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        rightScroll.reflectScrolledClipView(clip)
    }

    // 試験用の読み口。
    var leftString: String { leftText.string }
    var rightString: String { rightText.string }
    var lineCountForTesting: Int { rows.rowCount }
    var leftTextView: NSTextView { leftText }
    var rightTextView: NSTextView { rightText }
}

// MARK: - 行の帯を描く NSTextView

/// 段落（＝表示の 1 行）ごとに、行の幅いっぱいの色の帯を描く。ゴースト行は、薄い灰色の地。
@MainActor
final class LineBandTextView: NSTextView {
    private var tints: [NSColor?] = []
    private var ghosts: [Bool] = []
    private var kinds: [TextRows.Kind] = []
    /// 各段落の先頭の文字位置（UTF-16）。
    private var starts: [Int] = []

    init() {
        let storage = NSTextStorage()
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 1_000_000, height: CGFloat.greatestFiniteMagnitude))
        storage.addLayoutManager(manager)
        manager.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    func layout(tints: [NSColor?], ghosts: [Bool], starts: [Int], kinds: [TextRows.Kind] = []) {
        self.tints = tints; self.ghosts = ghosts; self.starts = starts; self.kinds = kinds
        needsDisplay = true
    }

    /// 打ったあとに、段落の先頭の位置を取り直す。行数が変わっていたら、帯と番号は古くなるので捨てる（戻り値 true）。
    @discardableResult
    func refreshStarts() -> Bool {
        guard let storage = textStorage else { return false }
        let paragraphs = TextEditPane.scan(storage)
        let changed = paragraphs.count != starts.count
        starts = paragraphs.map(\.start)
        if changed { tints = []; ghosts = []; kinds = [] }
        needsDisplay = true
        return changed
    }

    /// 貼り付けは、書式なしで。改行の種類（CR・CRLF・U+2028/9）は、LF にそろえる（行の数え方が、ずれないように）。
    override func paste(_ sender: Any?) {
        guard let raw = NSPasteboard.general.string(forType: .string) else { return }
        insertText(TextEditPane.normalizeNewlines(raw), replacementRange: selectedRange())
    }

    /// 段落 `index` の行の外枠（このビューの座標）。
    func rect(ofParagraph index: Int) -> NSRect? {
        guard let lm = layoutManager, starts.indices.contains(index), lm.numberOfGlyphs > 0 else { return nil }
        let glyph = lm.glyphIndexForCharacter(at: min(starts[index], max(0, (textStorage?.length ?? 1) - 1)))
        var r = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        r.origin.x = 0; r.origin.y += textContainerOrigin.y
        r.size.width = max(bounds.width, enclosingScrollView?.contentView.bounds.width ?? 0)
        return r
    }

    /// 段落 `index` の本文のベースライン（このビューの座標）。行番号を、本文と同じ高さに描くため。
    func baseline(ofParagraph index: Int) -> CGFloat? {
        guard let lm = layoutManager, starts.indices.contains(index), lm.numberOfGlyphs > 0 else { return nil }
        let glyph = lm.glyphIndexForCharacter(at: min(starts[index], max(0, (textStorage?.length ?? 1) - 1)))
        let line = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return line.minY + lm.location(forGlyphAt: glyph).y + textContainerOrigin.y
    }

    /// `rect`（このビューの座標）に掛かっている段落。
    func paragraphs(in rect: NSRect) -> [(index: Int, rect: NSRect)] {
        guard !starts.isEmpty, let lm = layoutManager, let tc = textContainer, lm.numberOfGlyphs > 0 else { return [] }
        var inner = rect; inner.origin.y -= textContainerOrigin.y
        let glyphs = lm.glyphRange(forBoundingRect: inner, in: tc)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // chars.location を含む段落（starts は昇順）。
        var lo = 0, hi = starts.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if starts[mid] <= chars.location { lo = mid } else { hi = mid - 1 }
        }
        var out: [(Int, NSRect)] = []
        var i = lo
        while i < starts.count, starts[i] < NSMaxRange(chars) || i == lo {
            if let r = self.rect(ofParagraph: i) { out.append((i, r)) }
            i += 1
        }
        return out
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        // 奇数行＝縞（フォルダ比較と同じ青の濃淡）。色の付いた行は、その上に重なる。
        for (i, r) in paragraphs(in: rect) where i % 2 == 1 && !(ghosts.indices.contains(i) && ghosts[i]) {   // 空白の行には、縞を敷かない（まだらになる）
            ListPane.Tint.stripe.withAlphaComponent(0.7).setFill()
            NSRect(x: 0, y: r.minY, width: bounds.width, height: r.height).fill()
        }
        for (i, r) in paragraphs(in: rect) where tints.indices.contains(i) {
            if ghosts.indices.contains(i), ghosts[i] {
                NSColor.secondaryLabelColor.withAlphaComponent(0.10).setFill()
                r.fill()
            } else if let tint = tints[i] {
                tint.setFill()
                r.fill()
            }
        }
        let edges = HunkEdges.edges(kinds: kinds)
        for (i, r) in paragraphs(in: rect) where kinds.indices.contains(i) {
            HunkEdges.draw(in: NSRect(x: 0, y: r.minY, width: bounds.width, height: r.height),
                           kind: kinds[i], top: edges[i].top, bottom: edges[i].bottom)
        }
    }
}

// MARK: - 行番号

/// 段落ごとの行番号（ゴースト行は空）。本文の横に置く独立の部品（横スクロールしても動かない）。
@MainActor
final class LineNumberView: NSView {
    static let width: CGFloat = 56
    weak var source: LineBandTextView?
    var labels: [String] = [] { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        (Settings.background ?? .textBackgroundColor).setFill()
        bounds.fill()
        guard let tv = source else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: Settings.font(weight: .regular), .foregroundColor: Settings.dimText]
        for (i, r) in tv.paragraphs(in: tv.visibleRect) where labels.indices.contains(i) {
            if i % 2 == 1, !labels[i].isEmpty {   // 番号の無い行（空白）には、縞を敷かない
                let top = convert(NSPoint(x: 0, y: r.minY), from: tv).y
                ListPane.Tint.stripe.withAlphaComponent(0.7).setFill()
                NSRect(x: 0, y: top, width: bounds.width, height: r.height).fill()
            }
            if labels[i].isEmpty { continue }
            let s = NSAttributedString(string: labels[i], attributes: attrs)
            let font = Settings.font(weight: .regular)
            let base = tv.baseline(ofParagraph: i) ?? (r.minY + font.ascender)
            let y = convert(NSPoint(x: 0, y: base), from: tv).y - font.ascender
            s.draw(at: NSPoint(x: bounds.width - 8 - s.size().width, y: y))
        }
    }
}

// MARK: - 背骨

/// 左右の間の列。差分の行を、種類の色で塗って、左右をつなぐ（`TextTable` の背骨と同じ見た目）。
@MainActor
final class EditSpineView: NSView {
    weak var source: LineBandTextView?
    var kinds: [TextRows.Kind] = [] { didSet { needsDisplay = true } }
    /// 違い（`hunks` の添字）ごとの、先頭の行。矢印を、その行に出す。
    var hunkRows: [Int] = [] { didSet { needsDisplay = true } }
    var canLeft = false, canRight = false
    /// チェックを入れた違い（違いの添字 → 書き換える側）。
    var checks: [Int: TextRows.MergeTarget] = [:] { didSet { needsDisplay = true } }
    /// ▷ ◁ が押されたとき（違いの添字、書き換える側）。チェックの入れ外し。
    var onToggle: ((Int, TextRows.MergeTarget) -> Void)?

    override var isFlipped: Bool { true }

    private static func arrow(_ name: String, _ color: NSColor, pointSize: CGFloat, weight: NSFont.Weight) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
            .applying(.init(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }

    /// 矢印の当たり（左が「←」＝左へ適用、右が「→」＝右へ適用）。
    private func arrowRects(centerY y: CGFloat) -> (left: NSRect, right: NSRect) {
        (NSRect(x: 1, y: y - 10, width: 18, height: 20), NSRect(x: bounds.width - 19, y: y - 10, width: 18, height: 20))
    }

    private func visibleHunks() -> [(index: Int, centerY: CGFloat, kind: TextRows.Kind)] {
        guard let tv = source else { return [] }
        let firstRows = Dictionary(hunkRows.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return tv.paragraphs(in: tv.visibleRect).compactMap { (i, r) in
            guard let h = firstRows[i], kinds.indices.contains(i) else { return nil }
            return (h, convert(NSPoint(x: 0, y: r.midY), from: tv).y, kinds[i])
        }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        for h in visibleHunks() {
            let rects = arrowRects(centerY: h.centerY)
            let checked = checks[h.index]
            if canLeft, checked != .right, rects.left.contains(p) { onToggle?(h.index, .left); return }
            if canRight, checked != .left, rects.right.contains(p) { onToggle?(h.index, .right); return }
        }
        super.mouseDown(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.withAlphaComponent(0.85).setFill()
        bounds.fill()
        drawBands()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
        drawArrows()
    }

    /// 縞と、違いの行の色の帯（見えている段落だけ）。上下の色の線は、`HunkEdges` が、有効のときだけ引く。
    private func drawBands() {
        guard let tv = source else { return }
        let paragraphs = tv.paragraphs(in: tv.visibleRect)
        func band(_ r: NSRect, _ color: NSColor) {
            color.setFill()
            NSRect(x: 0, y: convert(NSPoint(x: 0, y: r.minY), from: tv).y, width: bounds.width, height: r.height).fill()
        }
        for (i, r) in paragraphs where i % 2 == 1 { band(r, ListPane.Tint.stripe.withAlphaComponent(0.7)) }
        for (i, r) in paragraphs where kinds.indices.contains(i) {
            switch kinds[i] {
            case .removed: band(r, NSColor.systemRed.withAlphaComponent(0.32))
            case .added: band(r, NSColor.systemGreen.withAlphaComponent(0.34))
            case .changed: band(r, NSColor(calibratedRed: 0.96, green: 0.71, blue: 0.16, alpha: 0.38))
            case .equal: break
            }
        }
        let edges = HunkEdges.edges(kinds: kinds)
        for (i, r) in paragraphs where kinds.indices.contains(i) {
            let y = convert(NSPoint(x: 0, y: r.minY), from: tv).y
            HunkEdges.draw(in: NSRect(x: 0, y: y, width: bounds.width, height: r.height),
                           kind: kinds[i], top: edges[i].top, bottom: edges[i].bottom)
        }
    }

    /// 違いの先頭行の、▷ ◁。未チェックは薄い灰色の輪郭、チェック済みはアクセント色の塗りつぶし（選んだ向きだけ残す）。
    private func drawArrows() {
        let faint = NSColor.secondaryLabelColor.withAlphaComponent(0.6)
        for h in visibleHunks() {
            let rects = arrowRects(centerY: h.centerY)
            let checked = checks[h.index]
            if canLeft, checked != .right {
                let on = checked == .left
                Self.arrow(on ? "arrowtriangle.left.fill" : "arrowtriangle.left", on ? .controlAccentColor : faint,
                           pointSize: on ? 15 : 12, weight: on ? .heavy : .regular)?.draw(in: rects.left.insetBy(dx: 1, dy: 3))
            }
            if canRight, checked != .left {
                let on = checked == .right
                Self.arrow(on ? "arrowtriangle.right.fill" : "arrowtriangle.right", on ? .controlAccentColor : faint,
                           pointSize: on ? 15 : 12, weight: on ? .heavy : .regular)?.draw(in: rects.right.insetBy(dx: 1, dy: 3))
            }
        }
    }
}
