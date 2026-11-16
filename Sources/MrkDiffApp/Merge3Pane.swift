import AppKit
import MrDiffCore

/// 3-way マージの画面。上は「自分｜共通の元｜相手」（読むだけ・塊ごとに行をそろえる）、下は「結果」（編集できる）。
///
/// 結果は、自動マージの文章で始まる。競合の所は、標準の競合マーカー（`<<<<<<< MINE` …）で囲んで出す。
/// 競合の位置は、**結果の文章の中のマーカーを探して**見つける（手で編集しても、追跡が壊れない）。
/// マーカーが残っているあいだは「未解決」。
@MainActor
final class Merge3Pane: NSObject, DiffPane, NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate {

    // MARK: - 状態

    let merge: Merge3
    let names: (mine: String, base: String, theirs: String)
    /// 結果を書き出す先（git の MERGED など）。nil なら、保存のとき選んでもらう。
    var outputURL: URL?
    /// ステータスバーの「文字コード · 改行」。
    let infoText: String
    /// 結果を書き出すときの改行（自分のファイルに合わせる）。
    let lineEnding: String
    private(set) var savedText: String?
    var onDirtyChange: ((Bool) -> Void)?
    /// 解決・編集で、要約と違いの一覧を取り直したいとき。
    var onChanged: (() -> Void)?
    /// 結果の取り消し・やり直し（窓の管理者とは別に、この画面で持つ）。
    private let undoManager = UndoManager()

    private struct Row {
        let chunk: Int
        let k: Int
        let rows: Int          // その塊の行数
        let mine: String?, base: String?, theirs: String?
        let mineNo: Int?, baseNo: Int?, theirsNo: Int?
    }
    private var rows: [Row] = []
    private var chunkRows: [Range<Int>] = []     // 塊 → 上の表の行の範囲
    /// 一覧に出す塊（変わらない塊は出さない）。
    private let spotChunks: [Int]
    private var currentSpot: Int?

    // MARK: - 部品

    private let container = NSView()
    private let table = GridTableView()
    private let tableScroll = NSScrollView()
    private let resultBar = NSView()
    private let barLabel = NSTextField(labelWithString: "")
    private let resultText = LineBandTextView()
    private let resultScroll = NSScrollView()
    private let numbers = LineNumberView()
    private var resolveButtons: [(Merge3.Resolution, NSButton)] = []
    var view: NSView { container }
    var scrollView: NSScrollView { tableScroll }

    // MARK: - 初期化

    init(mine: [String], base: [String], theirs: [String], names: (mine: String, base: String, theirs: String),
         outputURL: URL?, infoText: String, lineEnding: String) {
        let merge = Merge3(base: base, mine: mine, theirs: theirs)
        self.merge = merge
        self.names = names
        self.outputURL = outputURL
        self.infoText = infoText
        self.lineEnding = lineEnding
        self.spotChunks = merge.chunks.indices.filter { merge.chunks[$0].kind != .stable }
        super.init()
        buildRows()
        configureTable()
        configureResult()
        layout()
        setResult(Merge3.text(from: merge.merged()), registerUndo: false)
        if let url = outputURL, let existing = try? String(contentsOf: url, encoding: .utf8) {
            savedText = existing
        }
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadAll() }
        }
        // 最初の競合を選んでから、ボタンの有効・無効を決める（逆だと、開いた直後は、ボタンが押せない）。
        if let first = merge.conflictChunks.first, let spot = spotChunks.firstIndex(of: first) { currentSpot = spot; selectCurrentRows() }
        refreshState()
    }

    private func buildRows() {
        rows = []; chunkRows = []
        for (i, c) in merge.chunks.enumerated() {
            let h = max(c.base.count, c.mine.count, c.theirs.count)
            let start = rows.count
            for k in 0..<h {
                rows.append(Row(chunk: i, k: k, rows: h,
                                mine: k < c.mine.count ? Merge3.display(merge.mine[c.mine.lowerBound + k]) : nil,
                                base: k < c.base.count ? Merge3.display(merge.base[c.base.lowerBound + k]) : nil,
                                theirs: k < c.theirs.count ? Merge3.display(merge.theirs[c.theirs.lowerBound + k]) : nil,
                                mineNo: k < c.mine.count ? c.mine.lowerBound + k + 1 : nil,
                                baseNo: k < c.base.count ? c.base.lowerBound + k + 1 : nil,
                                theirsNo: k < c.theirs.count ? c.theirs.lowerBound + k + 1 : nil))
            }
            chunkRows.append(start..<rows.count)
        }
    }

    private var rowHeight: CGFloat { (Settings.fontSize * 1.4).rounded() }

    private func configureTable() {
        table.dataSource = self
        table.delegate = self
        table.selectionHighlightStyle = .none   // 選んだ塊は、セルが太い線で示す
        table.allowsMultipleSelection = false
        table.intercellSpacing = .zero
        table.gridStyleMask = []
        table.usesAlternatingRowBackgroundColors = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        let titles = [("nM", "", false), ("M", S.t("自分", "Mine") + " — " + names.mine, true),
                      ("nB", "", false), ("B", S.t("共通の元", "Base") + " — " + names.base, true),
                      ("nT", "", false), ("T", S.t("相手", "Theirs") + " — " + names.theirs, true)]
        for (id, title, flexible) in titles {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = title
            col.headerCell.font = .systemFont(ofSize: 11, weight: .semibold)
            col.width = flexible ? 300 : 48
            col.minWidth = flexible ? 80 : 48
            col.maxWidth = flexible ? 100_000 : 48
            col.resizingMask = []
            table.addTableColumn(col)
        }
        tableScroll.documentView = table
        tableScroll.hasVerticalScroller = true
        tableScroll.hasHorizontalScroller = false
        tableScroll.borderType = .noBorder
        // 窓の幅が変わるたびに、3 つの文字の列を、同じ幅に割り直す。
        tableScroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: tableScroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.fitColumns() }
        }
        reloadAll()
    }

    /// 行番号の列は固定、残りの幅を、自分・元・相手で三等分する。
    func fitColumns() {
        let available = tableScroll.contentView.bounds.width
        guard available > 0 else { return }
        let numbers: CGFloat = 48 * 3
        let each = max(80, ((available - numbers) / 3).rounded(.down))
        for col in table.tableColumns where ["M", "B", "T"].contains(col.identifier.rawValue) { col.width = each }
        table.sizeToFit()
    }

    private func configureResult() {
        resultText.isEditable = true
        resultText.isSelectable = true
        resultText.isRichText = false
        resultText.allowsUndo = true
        resultText.delegate = self
        resultText.usesFontPanel = false
        resultText.isAutomaticQuoteSubstitutionEnabled = false
        resultText.isAutomaticDashSubstitutionEnabled = false
        resultText.isAutomaticTextReplacementEnabled = false
        resultText.isAutomaticSpellingCorrectionEnabled = false
        resultText.isContinuousSpellCheckingEnabled = false
        resultText.textContainerInset = NSSize(width: 4, height: 0)
        resultText.isHorizontallyResizable = true
        resultText.isVerticallyResizable = true
        resultText.autoresizingMask = []
        resultText.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        resultText.textContainer?.widthTracksTextView = false
        resultText.textContainer?.containerSize = NSSize(width: 1_000_000, height: CGFloat.greatestFiniteMagnitude)
        resultScroll.documentView = resultText
        resultScroll.hasVerticalScroller = true
        resultScroll.hasHorizontalScroller = true
        resultScroll.borderType = .noBorder
        numbers.source = resultText
        resultScroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: resultScroll.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.numbers.needsDisplay = true }
        }
        applyTextAttributes()
    }

    private func applyTextAttributes() {
        let font = Settings.font(weight: .regular)
        let bg = Settings.background ?? .textBackgroundColor
        resultText.backgroundColor = bg
        resultText.insertionPointColor = Settings.text
        resultText.font = font
        resultText.typingAttributes = [.font: font, .foregroundColor: Settings.text]
        if let storage = resultText.textStorage, storage.length > 0 {
            storage.addAttributes([.font: font, .foregroundColor: Settings.text], range: NSRange(location: 0, length: storage.length))
        }
    }

    private func layout() {
        buildResultBar()
        let bar = resultBar
        let divider = NSBox()
        divider.boxType = .separator
        for v in [tableScroll, bar, numbers, resultScroll, divider] {
            v.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(v)
        }
        NSLayoutConstraint.activate([
            tableScroll.topAnchor.constraint(equalTo: container.topAnchor),
            tableScroll.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            tableScroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            divider.topAnchor.constraint(equalTo: tableScroll.bottomAnchor),
            divider.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bar.topAnchor.constraint(equalTo: divider.bottomAnchor),
            bar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 30),
            numbers.topAnchor.constraint(equalTo: bar.bottomAnchor),
            numbers.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            numbers.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            numbers.widthAnchor.constraint(equalToConstant: LineNumberView.width),
            resultScroll.topAnchor.constraint(equalTo: bar.bottomAnchor),
            resultScroll.leadingAnchor.constraint(equalTo: numbers.trailingAnchor),
            resultScroll.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            resultScroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            // 結果は、下の約 4 割（上の 3 画面を広く）。
            resultScroll.heightAnchor.constraint(equalTo: container.heightAnchor, multiplier: 0.36),
        ])
    }

    /// 結果の帯：題・件数・「自分／相手／両方／元」のボタン。
    private func buildResultBar() {
        let bar = resultBar
        let title = NSTextField(labelWithString: S.t("結果", "Result"))
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        barLabel.font = .systemFont(ofSize: 11)
        barLabel.textColor = .secondaryLabelColor
        var views: [NSView] = [title, barLabel]
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        views.append(spacer)
        for (r, label, tip) in [
            (Merge3.Resolution.mine, S.t("自分", "Mine"), S.t("この競合を、自分の側にする", "Resolve with mine")),
            (.theirs, S.t("相手", "Theirs"), S.t("この競合を、相手の側にする", "Resolve with theirs")),
            (.both, S.t("両方", "Both"), S.t("自分のあとに、相手を続ける", "Mine, then theirs")),
            (.base, S.t("元", "Base"), S.t("この競合を、共通の元に戻す", "Revert to base"))] {
            let b = NSButton(title: label, target: self, action: #selector(resolveTapped(_:)))
            b.bezelStyle = .rounded
            b.controlSize = .small
            b.toolTip = tip
            resolveButtons.append((r, b))
            views.append(b)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: bar.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
        ])
    }

    private func reloadAll() {
        fitColumns()
        table.rowHeight = rowHeight
        table.backgroundColor = Settings.background ?? .textBackgroundColor
        table.reloadData()
        applyTextAttributes()
        relayoutResult()
    }

    // MARK: - 上の表

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        tableView.makeRowView("merge3Row") { OutlineRowView() }
    }

    static let mineTint = NSColor.systemBlue.withAlphaComponent(0.20)
    static let theirsTint = NSColor.systemGreen.withAlphaComponent(0.22)
    static let sameTint = NSColor.systemPurple.withAlphaComponent(0.18)
    static let conflictTint = NSColor.systemRed.withAlphaComponent(0.20)
    static let baseTint = NSColor.systemGray.withAlphaComponent(0.16)

    static func edgeColor(_ kind: Merge3.Kind) -> NSColor? {
        switch kind {
        case .stable: return nil
        case .mineOnly: return .systemBlue
        case .theirsOnly: return .systemGreen
        case .same: return .systemPurple
        case .conflict: return .systemRed
        }
    }

    /// 塊の種類と、どの列かで、地の色を決める。ゴースト（その側に行が無い）は、薄い灰色。
    static func tint(kind: Merge3.Kind, column: Character, present: Bool) -> NSColor? {
        guard kind != .stable else { return nil }
        guard present else { return NSColor.secondaryLabelColor.withAlphaComponent(0.10) }
        switch (kind, column) {
        case (.conflict, _): return conflictTint
        case (.mineOnly, "M"): return mineTint
        case (.theirsOnly, "T"): return theirsTint
        case (.same, "M"), (.same, "T"): return sameTint
        case (_, "B"): return baseTint
        default: return nil
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row), let id = tableColumn?.identifier.rawValue else { return nil }
        let cellID = NSUserInterfaceItemIdentifier("cell")
        let cell = (tableView.makeView(withIdentifier: cellID, owner: nil) as? GridCellView) ?? {
            let v = GridCellView(); v.identifier = cellID; return v
        }()
        let r = rows[row]
        let kind = merge.chunks[r.chunk].kind
        let text: String, present: Bool, isNumber: Bool
        switch id {
        case "M": text = r.mine ?? ""; present = r.mine != nil; isNumber = false
        case "B": text = r.base ?? ""; present = r.base != nil; isNumber = false
        case "T": text = r.theirs ?? ""; present = r.theirs != nil; isNumber = false
        case "nM": text = r.mineNo.map(String.init) ?? ""; present = r.mineNo != nil; isNumber = true
        case "nB": text = r.baseNo.map(String.init) ?? ""; present = r.baseNo != nil; isNumber = true
        default: text = r.theirsNo.map(String.init) ?? ""; present = r.theirsNo != nil; isNumber = true
        }
        let column = Character(String(id.last!))
        cell.configureMerge(text: text, tint: Self.tint(kind: kind, column: column, present: present),
                            edgeColor: Self.edgeColor(kind), top: r.k == 0, bottom: r.k == r.rows - 1,
                            rightAligned: isNumber, dim: isNumber, current: emphasizedChunk == r.chunk,
                            stripe: row % 2 == 1 && present ? ListPane.Tint.stripe.withAlphaComponent(0.7) : nil)   // 交互の縞（行の無い側の空白には敷かない）
        return cell
    }

    /// 行を押したら、その塊を「いま見ている塊」にする（変わらない塊は対象外）。
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        guard rows.indices.contains(row), let spot = spotChunks.firstIndex(of: rows[row].chunk) else { return false }
        currentSpot = spot
        selectCurrentRows()
        refreshState()
        onChanged?()
        return false
    }

    /// いま見ている塊（太い線で囲む）。
    private var emphasizedChunk: Int? { currentSpot.flatMap { spotChunks.indices.contains($0) ? spotChunks[$0] : nil } }
    private var drawnChunk: Int?

    private func selectCurrentRows() {
        let now = emphasizedChunk
        var indexes = IndexSet()
        for c in [drawnChunk, now] { if let c { indexes.insert(integersIn: chunkRows[c]) } }
        drawnChunk = now
        table.reloadData(forRowIndexes: indexes, columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
    }

    // MARK: - 結果

    private static let markerOpen = Merge3.openMarker, markerClose = Merge3.closeMarker

    var resultString: String { resultText.string }

    /// `needle` で始まる行の、先頭の位置（文字）を、順に返す。全文を 1 度なぞるだけ（行ごとの文字列は作らない）。
    private func lineStarts(_ needle: String) -> [Int] {
        let ns = resultText.string as NSString
        var out: [Int] = []
        var from = 0
        while from < ns.length {
            let r = ns.range(of: needle, options: [], range: NSRange(location: from, length: ns.length - from))
            if r.location == NSNotFound { break }
            if r.location == 0 || ns.character(at: r.location - 1) == 0x0A { out.append(r.location) }
            from = NSMaxRange(r)
        }
        return out
    }

    /// 結果に残っている競合の数。開きマーカーだけでなく、**閉じマーカーが残っていても**未解決とする
    /// （片方だけ手で消して、解決したことにならないように）。
    var unresolvedCount: Int {
        max(lineStarts(Self.markerOpen).count, lineStarts(Self.markerClose).count)
    }

    /// 結果にまだ競合のまま残っている塊の番号（開きマーカーの `#番号` から）。全文を 1 度なぞる。
    private func unresolvedChunkSet() -> Set<Int> {
        let ns = resultText.string as NSString
        var out = Set<Int>()
        for start in lineStarts(Self.markerOpen + " #") {
            var end = start + Self.markerOpen.count + 2
            var digits = 0
            while end < ns.length, let d = Optional(ns.character(at: end)), d >= 0x30, d <= 0x39 { digits = digits * 10 + Int(d - 0x30); end += 1 }
            out.insert(digits)
        }
        return out
    }

    var isDirty: Bool { savedText != resultText.string }

    private func setResult(_ text: String, registerUndo: Bool) {
        resultText.string = text
        applyTextAttributes()
        if !registerUndo { undoManager.removeAllActions() }
        relayoutResult()
    }

    /// 行の位置・番号・色（競合のマーカーの範囲を赤く）を、いまの文章から作り直す。
    private func relayoutResult() {
        guard let storage = resultText.textStorage else { return }
        let paragraphs = TextEditPane.scan(storage)
        let starts = paragraphs.map(\.start)
        var tints = [NSColor?](repeating: nil, count: paragraphs.count)
        /// 文字の位置 → 段落の番号（二分探索）。
        func paragraph(at location: Int) -> Int {
            var lo = 0, hi = starts.count
            while lo < hi { let mid = (lo + hi) / 2; if starts[mid] <= location { lo = mid + 1 } else { hi = mid } }
            return max(0, lo - 1)
        }
        let closes = lineStarts(Self.markerClose)
        for open in lineStarts(Self.markerOpen) {
            let from = paragraph(at: open)
            let to = closes.first(where: { $0 > open }).map(paragraph(at:)) ?? from
            if from < tints.count { for i in from...min(to, tints.count - 1) { tints[i] = Self.conflictTint } }
        }
        resultText.layout(tints: tints, ghosts: Array(repeating: false, count: paragraphs.count), starts: starts)
        numbers.labels = (0..<paragraphs.count).map { String($0 + 1) }
        numbers.needsDisplay = true
    }

    /// 打っているあいだは、全文の処理（行の位置・番号・色・競合の数・一覧）をしない。止まってから、まとめて 1 度。
    /// （4 万行で 1 打鍵 約 0.65 秒かかっていた。`TextEditPane` と同じ、0.3 秒の遅延。）
    func textDidChange(_ notification: Notification) {
        onDirtyChange?(isDirty)
        refreshTimer?.invalidate()
        refreshTimer = Timer.scheduledTimer(withTimeInterval: Self.refreshDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshNow() }
        }
    }

    private var refreshTimer: Timer?
    static let refreshDelay: TimeInterval = 0.3

    /// 待っている更新を、いますぐ行う（解決ボタンのあと・保存や閉じる前）。
    func refreshNow() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        relayoutResult()
        refreshState()
        onChanged?()
    }

    // MARK: - 解決

    /// 塊 `chunk` の競合を、`resolution` で解決する。結果の文章から、その競合のマーカーの塊を探して置き換える。
    /// 手で書き換えられていて見つからなければ、何もしない（false）。
    @discardableResult
    func resolve(chunk: Int, as resolution: Merge3.Resolution) -> Bool {
        guard merge.chunks.indices.contains(chunk), merge.chunks[chunk].kind == .conflict else { return false }
        let range = (resultText.string as NSString).range(of: unresolvedBlock(chunk))
        guard range.location != NSNotFound else { return false }
        let new = Merge3.text(from: merge.lines(ofChunk: chunk, resolution: resolution))
        guard resultText.shouldChangeText(in: range, replacementString: new) else { return false }
        resultText.textStorage?.replaceCharacters(in: range, with: new)
        applyTextAttributes()
        resultText.didChangeText()
        refreshNow()
        return true
    }

    /// 結果に出している、この競合のマーカーの塊（塊の番号つきなので、同じ内容の競合があっても、取り違えない）。
    private func unresolvedBlock(_ chunk: Int) -> String {
        Merge3.text(from: merge.lines(ofChunk: chunk, resolution: nil))
    }

    /// 塊が、結果にまだ競合のまま残っているか。
    func isUnresolved(chunk: Int) -> Bool {
        guard merge.chunks.indices.contains(chunk), merge.chunks[chunk].kind == .conflict else { return false }
        return (resultText.string as NSString).range(of: unresolvedBlock(chunk)).location != NSNotFound
    }

    @objc private func resolveTapped(_ sender: NSButton) {
        guard let spot = currentSpot, spotChunks.indices.contains(spot),
              let r = resolveButtons.first(where: { $0.1 === sender })?.0 else { NSSound.beep(); return }
        if !resolve(chunk: spotChunks[spot], as: r) { NSSound.beep() }
    }

    /// 次の未解決の競合へ（無ければ nil）。
    func revealNextUnresolved() -> Int? {
        let start = (currentSpot ?? -1) + 1
        let order = Array(start..<spotChunks.count) + Array(0..<min(start, spotChunks.count))
        let unresolved = unresolvedChunkSet()
        guard let spot = order.first(where: { unresolved.contains(spotChunks[$0]) }) else { return nil }
        reveal(spot: spot)
        return spot
    }

    private func refreshState() {
        let current = currentSpot.flatMap { spotChunks.indices.contains($0) ? spotChunks[$0] : nil }
        let canResolve = current.map(isUnresolved(chunk:)) ?? false
        for (_, b) in resolveButtons { b.isEnabled = canResolve }
        let unresolved = unresolvedCount
        barLabel.stringValue = merge.conflictCount == 0
            ? S.t("競合なし", "No conflicts")
            : S.t("競合 \(merge.conflictCount) 件・未解決 \(unresolved) 件", "\(merge.conflictCount) conflicts · \(unresolved) unresolved")
        barLabel.textColor = unresolved > 0 ? .systemRed : .secondaryLabelColor
        onDirtyChange?(isDirty)
    }

    // MARK: - 保存

    /// 保存する中身（改行は、自分のファイルに合わせる）。
    func dataToSave() -> Data {
        let text = resultText.string
        return Data((lineEnding == "\n" ? text : text.replacingOccurrences(of: "\n", with: lineEnding)).utf8)
    }

    func didSave() {
        savedUnresolved = unresolvedCount
        savedData = dataToSave()
        savedText = resultText.string
        onDirtyChange?(isDirty)
    }

    /// 最後に保存したときに残っていた競合の数（まだ保存していなければ nil）。
    private(set) var savedUnresolved: Int?

    /// 最後に保存したときの、書き出した中身。
    private var savedData: Data?

    /// `git mergetool` に返す終了コード：競合を残さず保存できていれば 0、そうでなければ 1。
    /// **内部の記録だけを信じず、書き出し先の実際の中身も読み直して確かめる**
    /// （書き込みが失敗したのに、保存した扱いになっていたり、あとで書き換えられていたりしても、0 を返さない）。
    var exitStatus: Int32 {
        guard savedUnresolved == 0, savedText == resultText.string, let savedData,
              let url = outputURL, let onDisk = try? Data(contentsOf: url), onDisk == savedData else { return 1 }
        return 0
    }

    func discardChanges() {
        savedText = resultText.string
        onDirtyChange?(false)
    }

    // MARK: - 取り消し

    var canUndo: Bool { undoManager.canUndo }
    var canRedo: Bool { undoManager.canRedo }
    func undo() { undoManager.undo() }
    func redo() { undoManager.redo() }

    func undoManager(for view: NSTextView) -> UndoManager? { undoManager }

    // MARK: - DiffPane

    var summary: String {
        let auto = merge.chunks.filter { $0.kind == .mineOnly || $0.kind == .theirsOnly || $0.kind == .same }.count
        return merge.conflictCount == 0
            ? S.t("競合なし・自動で取り込み \(auto) 件", "No conflicts · \(auto) merged automatically")
            : S.t("競合 \(merge.conflictCount) 件（未解決 \(unresolvedCount)）・自動で取り込み \(auto) 件",
                  "\(merge.conflictCount) conflicts (\(unresolvedCount) unresolved) · \(auto) merged automatically")
    }

    var spotTitles: [String] {
        let unresolved = unresolvedChunkSet()
        return spotChunks.map { i in
            let c = merge.chunks[i]
            let line = c.base.lowerBound + 1
            switch c.kind {
            case .conflict:
                return (unresolved.contains(i) ? "⚠︎ " : "✓ ") + S.t("競合", "Conflict") + "  " + S.t("元 \(line) 行目", "base line \(line)")
            case .mineOnly: return S.t("自分が変更", "Mine changed") + "  " + S.t("元 \(line) 行目", "base line \(line)")
            case .theirsOnly: return S.t("相手が変更", "Theirs changed") + "  " + S.t("元 \(line) 行目", "base line \(line)")
            case .same: return S.t("同じ変更", "Same change") + "  " + S.t("元 \(line) 行目", "base line \(line)")
            case .stable: return ""
            }
        }
    }

    func reveal(spot index: Int) {
        guard spotChunks.indices.contains(index) else { return }
        currentSpot = index
        selectCurrentRows()
        let range = chunkRows[spotChunks[index]]
        table.scrollRowToCenter(range.lowerBound)
        // 未解決の競合なら、結果も、その位置へ。
        let chunk = spotChunks[index]
        if isUnresolved(chunk: chunk) {
            let r = (resultText.string as NSString).range(of: unresolvedBlock(chunk))
            if r.location != NSNotFound { resultText.scrollRangeToVisible(r); resultText.setSelectedRange(NSRange(location: r.location, length: 0)) }
        }
        refreshState()
    }

    func revealNextSpot() -> Int? {
        let next = currentSpot.map { $0 + 1 < spotChunks.count ? $0 + 1 : nil } ?? (spotChunks.isEmpty ? nil : 0)
        guard let next else { return nil }
        reveal(spot: next); return next
    }

    func revealPreviousSpot() -> Int? {
        let prev = currentSpot.map { $0 > 0 ? $0 - 1 : nil } ?? (spotChunks.isEmpty ? nil : spotChunks.count - 1)
        guard let prev else { return nil }
        reveal(spot: prev); return prev
    }

    // 試験用の読み口。
    var resolveButtonsEnabledForTesting: Bool { resolveButtons.allSatisfy { $0.1.isEnabled } }
    var rowCountForTesting: Int { rows.count }
    var currentSpotForTesting: Int? { currentSpot }
    var resultViewForTesting: NSTextView { resultText }
    var spotChunksForTesting: [Int] { spotChunks }
}

// MARK: - ファイルから作る

extension Merge3Pane {
    /// テキストを行に分ける（CRLF・CR も改行。末尾の改行の後ろに、空の行は作らない）。
    nonisolated static func splitLines(_ text: String) -> [String] {
        if text.isEmpty { return [] }
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines = unified.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    /// 行に分ける。最後の行に改行が無ければ、その行に印を付ける（`foo` と `foo⏎` を、違う行として比べるため）。
    nonisolated static func splitMarkingEOF(_ text: String) -> [String] {
        var lines = splitLines(text)
        // 改行の判定は、バイトで行う（`String.hasSuffix("\n")` は、CRLF を 1 文字として扱うので、CRLF の末尾を見落とす）。
        let lastByte = text.utf8.last
        if let last = lines.last, lastByte != 0x0A, lastByte != 0x0D { lines[lines.count - 1] = last + Merge3.noEOL }
        return lines
    }

    static let byteLimit = 4_000_000

    enum LoadError: Error, Equatable {
        case unreadable(String)
        case notUTF8(String)
        case tooLarge(String)

        var message: String {
            switch self {
            case .unreadable(let n): return S.t("「\(n)」を読めません。", "Cannot read “\(n)”.")
            case .notUTF8(let n): return S.t("「\(n)」は UTF-8 のテキストではないので、3-way マージできません。", "“\(n)” is not UTF-8 text, so it cannot be merged.")
            case .tooLarge(let n): return S.t("「\(n)」は大きすぎます（4MB まで）。", "“\(n)” is too large (up to 4 MB).")
            }
        }
    }

    /// 3 つのファイルから、画面を作る。UTF-8 のテキストだけ（それ以外は、理由を返す）。
    /// `allowMissingBase`: 共通の元が存在しないパスで渡されたとき、空の元として扱うか。
    /// git mergetool は、両方が足したとき、存在しないパスを渡す。**それ以外の起動で許すと、パスの打ち間違いが、
    /// 「両方が足した」競合として、黙って開く。**
    static func load(mine: URL, base: URL, theirs: URL, output: URL?, allowMissingBase: Bool = false) -> Result<Merge3Pane, LoadError> {
        var texts: [String] = []
        var mineData = Data()
        for (i, url) in [mine, base, theirs].enumerated() {
            // 共通の元が無い（両方が足した）ときは、git が存在しないパスを渡す。空の元として扱う。
            let data: Data
            if i == 1, allowMissingBase, !FileManager.default.fileExists(atPath: url.path) {
                data = Data()
            } else if let read = try? Data(contentsOf: url) {
                data = read
            } else {
                return .failure(.unreadable(url.lastPathComponent))
            }
            guard data.count <= byteLimit else { return .failure(.tooLarge(url.lastPathComponent)) }
            guard let text = String(data: data, encoding: .utf8) else { return .failure(.notUTF8(url.lastPathComponent)) }
            if i == 0 { mineData = data }
            texts.append(text)
        }
        let eol = texts[0].contains("\r\n") ? "\r\n" : (texts[0].contains("\r") && !texts[0].contains("\n") ? "\r" : "\n")
        let pane = Merge3Pane(mine: splitMarkingEOF(texts[0]), base: splitMarkingEOF(texts[1]), theirs: splitMarkingEOF(texts[2]),
                              names: (mine.lastPathComponent, base.lastPathComponent, theirs.lastPathComponent),
                              outputURL: output, infoText: StatusInfo.describe(mineData), lineEnding: eol)
        return .success(pane)
    }
}
