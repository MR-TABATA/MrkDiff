import AppKit

/// 2 画面テキストの表。**表は 1 つで、左右を同じ行に並べる**（Hex と同じ設計）。
///
/// 1 行は 4 列: 左の行番号 | 左の行 | 右の行番号 | 右の行。
/// 消えた行は左だけ、足された行は右だけに文字があり、反対側は空のまま色だけ付く。
/// 置き換えの行は、行内で変わった範囲だけを濃く塗る ── 行ごと赤く塗るだけでは、
/// `status=200 → 500` の 1 文字が探せない（CLI と同じ考え）。
@MainActor
final class TextTable: NSObject, NSTableViewDataSource, NSTableViewDelegate, DiffPane, TextMergeCapable {

    let tableView = NSTableView()
    let scrollView = NSScrollView()
    /// 表の右に、違いの地図（ロケーションペイン）を並べた入れ物。
    private let container = NSView()
    let map = DiffMapView()
    var view: NSView { container }

    let rows: TextRows
    /// 要約に添える 1 句（Word の「本文以外の部品が N 個違う」）。
    var extraSummary: String?
    /// JSON/YAML のとき、`rows.hunks` と同じ添字で「どのパスがどう変わったか」を持つ。
    /// `MainWindowController` が正規化テキストを作ったときだけ渡す（`StructuredHunkLabels.swift`）。
    /// 一致するパスが無い hunk は nil のまま ── その添字は既定のラベルに戻る。
    var structuredLabels: [String?]?
    /// merge を出してよいか（`MainWindowController` が生のテキスト diff のときだけ立てる）。
    var isMergeable = false { didSet { if oldValue != isMergeable { updateGutterVisibility() } } }
    /// 真ん中の矢印（▷ ◁）でチェックを入れた違い（違いの添字 → 書き換える側）。窓の「適用」ボタンがまとめて使う。
    /// 表は、読み直すたびに作り直すので、適用や再読み込みのあとは、空に戻る（添字がずれた印を残さない）。
    private(set) var checks: [Int: TextRows.MergeTarget] = [:]
    /// チェックが増減したとき（件数）。
    var onChecksChanged: ((Int) -> Void)?

    /// 違い `hunk` を、`target` へ写す対象に入れる／外す（同じ向きをもう一度押すと外れる。別の向きなら向きを替える）。
    func toggleCheck(hunk: Int, target: TextRows.MergeTarget) {
        guard isMergeable, rows.hunks.indices.contains(hunk) else { return }
        if checks[hunk] == target { checks[hunk] = nil } else { checks[hunk] = target }
        if let row = rows.hunks.indices.contains(hunk) ? rows.hunks[hunk].row : nil, row < tableView.numberOfRows {
            tableView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns))
        }
        onChecksChanged?(checks.count)
    }

    func clearChecks() {
        guard !checks.isEmpty else { return }
        let rowsToDraw = IndexSet(checks.keys.compactMap { rows.hunks.indices.contains($0) ? rows.hunks[$0].row : nil }.filter { $0 < tableView.numberOfRows })
        checks = [:]
        tableView.reloadData(forRowIndexes: rowsToDraw, columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns))
        onChecksChanged?(0)
    }
    /// 表の行 → その行から始まる違い（[→][←] は違いの先頭行にだけ出す）。
    private lazy var hunkAtRow: [Int: Int] = Dictionary(uniqueKeysWithValues: rows.hunks.enumerated().map { ($1.row, $0) })
    var textRows: TextRows { rows }
    var currentHunkIndex: Int? { currentSpot }
    private var currentSpot: Int? { didSet { map.currentSpan = currentSpot } }
    /// 表の行をクリックして違いが選ばれたとき（右の一覧の選択を合わせるため）。違いの外なら nil。
    var onSpotSelected: ((Int?) -> Void)?
    private var selectingProgrammatically = false

    /// 統合表示（1 列）のとき、表の 1 行ごとの中身と、`rows` の各行が最初に現れる表の行。
    /// 左右表示のときは空（表の行 ＝ `rows` の添字）。
    private var isUnified = false
    /// 今、1 列で見せているか（自動のときは幅で変わる）。名前ラベルの印などが読む。
    var isUnifiedLayout: Bool { isUnified }
    /// 見せ方（左右／1 列）が変わったとき。幅で自動に切り替わった場合も呼ぶ。
    var onLayoutChanged: (() -> Void)?
    private var unifiedLines: [TextRows.UnifiedLine] = []
    private var unifiedFirstLine: [Int] = []

    private var font = Settings.font(weight: .regular)
    private static let numberWidth: CGFloat = 56

    /// 色。地は薄く、行内の変わった範囲だけ濃く。
    enum Tint {
        static let removed = NSColor.systemRed.withAlphaComponent(0.20)
        static let added = NSColor.systemGreen.withAlphaComponent(0.22)
        static let changed = NSColor(calibratedRed: 0.96, green: 0.71, blue: 0.16, alpha: 0.22)
        static let inline = NSColor(calibratedRed: 0.96, green: 0.71, blue: 0.16, alpha: 0.60)
        /// 統合表示の行内の変わった範囲。左（消えた）は赤、右（足された）は緑。
        static let inlineRemoved = NSColor.systemRed.withAlphaComponent(0.40)
        static let inlineAdded = NSColor.systemGreen.withAlphaComponent(0.42)
        /// 直前のマージで持ってきた行（青。差分の赤・緑・橙と混ざらない色）。
        static let merged = NSColor.systemBlue.withAlphaComponent(0.20)
        static let collapsed = NSColor(calibratedWhite: 0.5, alpha: 0.08)
        /// 変わった行の文字色（Beyond Compare と同じく、赤み）。行内の変わった範囲は、さらに濃く太く。
        static let changedText = NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(calibratedRed: 1.0, green: 0.62, blue: 0.58, alpha: 1)
                : NSColor(calibratedRed: 0.70, green: 0.10, blue: 0.10, alpha: 1)
        }
    }

    enum Column: String, CaseIterable {
        case numA, textA, gutter, numB, textB
    }

    init(rows: TextRows) {
        self.rows = rows
        super.init()
        for c in Column.allCases {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(c.rawValue))
            switch c {
            case .numA, .numB:
                col.title = ""
                col.width = Self.numberWidth
                col.minWidth = Self.numberWidth
                col.resizingMask = []
            case .gutter:
                col.title = ""
                col.width = MergeGutterCell.width
                col.minWidth = MergeGutterCell.width
                col.maxWidth = MergeGutterCell.width
                col.resizingMask = []
            case .textA:
                col.title = S.left
                col.minWidth = 200
                col.resizingMask = .autoresizingMask
            case .textB:
                col.title = S.right
                col.minWidth = 200
                col.resizingMask = .autoresizingMask
            }
            tableView.addTableColumn(col)
        }
        tableView.dataSource = self
        tableView.delegate = self
        applySettings()
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySettings() }
        }
        // 窓の幅が変わったら、自動のときだけ並べ方を見直す。
        scrollView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scrollView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reevaluateAutomaticLayout() }
        }
        tableView.intercellSpacing = NSSize(width: 6, height: 0)
        tableView.allowsMultipleSelection = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = false   // 縦のバーは出さない（右端の違いの地図が、位置の枠のドラッグで、バーの代わりをする。2 本は、しつこい・2026-11-16）
        scrollView.hasHorizontalScroller = true
        scrollView.borderType = .noBorder
        buildMap()
    }

    // MARK: - 違いの地図

    /// 地図の上端。表の見出しの行は、本文の領域に重なる（クリップの上の余白＝見出しの高さ）ので、そのぶん下げる。
    private lazy var mapTop = map.topAnchor.constraint(equalTo: scrollView.contentView.topAnchor)

    private func buildMap() {
        for v in [scrollView, map] {
            v.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(v)
        }
        NSLayoutConstraint.activate([
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.topAnchor.constraint(equalTo: container.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            scrollView.trailingAnchor.constraint(equalTo: map.leadingAnchor),
            map.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            // 本文の行が並ぶ範囲（見出しの行の下〜横バーの上）に、そろえる。窓の全高だと、行と帯の位置がずれる。
            mapTop,
            map.bottomAnchor.constraint(equalTo: scrollView.contentView.bottomAnchor),
            map.widthAnchor.constraint(equalToConstant: DiffMapView.width),
        ])
        map.onJump = { [weak self] row in
            guard let self, self.visualRowCount > 0 else { return }
            self.tableView.scrollRowToCenter(min(row, self.visualRowCount - 1))
        }
        map.onAlign = { [weak self] rows, y in self?.tableView.scrollRows(rows, toContentY: y) }
        map.onLayout = { [weak self] in self?.updateMapViewport() }
        map.onScrollTop = { [weak self] row in
            guard let self, self.visualRowCount > 0 else { return }
            self.tableView.scrollRowToTop(min(row, self.visualRowCount - 1))
        }
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateMapViewport() }
        }
        updateMapSpans()
    }

    /// 塊の位置と総行数を取り直す（見せ方が変わって、表の行の並びが変わったとき）。
    private func updateMapSpans() {
        let total = visualRowCount
        map.totalRows = total
        map.spans = DiffMapView.spans(from: rows.hunks) { row in
            guard isUnified else { return row }
            return unifiedFirstLine.indices.contains(row) ? unifiedFirstLine[row] : total
        }
        map.currentSpan = currentSpot
        updateMapViewport()
    }

    private func updateMapViewport() {
        let r = tableView.rows(in: scrollView.contentView.bounds)
        map.visible = r.length > 0 ? r.location..<(r.location + r.length) : nil
        let inset = scrollView.contentView.contentInsets.top
        if mapTop.constant != inset { mapTop.constant = inset }
        let clip = scrollView.contentView.bounds.height - inset
        let doc = visualRowCount > 0 ? tableView.rect(ofRow: visualRowCount - 1).maxY : 0
        map.contentFraction = clip > 0 && doc > 0 ? min(1, doc / clip) : 1
    }

    /// 自動のとき、幅で並べ方が変わるなら組み直す。違いの選択（今の違い）は残す。
    private func reevaluateAutomaticLayout() {
        guard Settings.textLayout == .automatic else { return }
        let next = TextLayout.automatic.isUnified(width: scrollView.bounds.width, current: isUnified)
        guard next != isUnified else { return }
        let spot = currentSpot
        applySettings()
        if let spot { _ = selectSpot(spot) }
    }

    private func applySettings() {
        font = Settings.font(weight: .regular)
        let wasUnified = isUnified
        isUnified = Settings.textLayout.isUnified(width: scrollView.bounds.width, current: isUnified)
        if isUnified {
            (unifiedLines, unifiedFirstLine) = rows.unified
        } else {
            unifiedLines = []; unifiedFirstLine = []
        }
        // **列を隠す・出す前に、行の数を取り直す。** 先に列を動かすと、表が前の見せ方の行（1 列は左右より
        // 行が多い）のまま行を作り直そうとして、今の見せ方の行数を超えた添字を引く（落ちる）。
        tableView.reloadData()
        // 統合表示は 行番号（左）| 行番号（右）| 文字。文字の列は右の列を使い、左の文字の列は隠す。
        tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(Column.textA.rawValue))?.isHidden = isUnified
        updateGutterVisibility()
        // 統合表示は列の見出し（左／右）が要らない ── 左右はヘッダの「− 左」「+ 右」が言う。
        tableView.headerView = isUnified ? nil : NSTableHeaderView()
        tableView.rowHeight = (Settings.fontSize * 1.4).rounded()
        // 背景色。指定があれば縞をやめて一色に（縞は色を持たない前提の飾り）。
        if let bg = Settings.background {
            tableView.backgroundColor = bg
            tableView.usesAlternatingRowBackgroundColors = false
        } else {
            tableView.backgroundColor = .controlBackgroundColor
            tableView.usesAlternatingRowBackgroundColors = false
        }
        tableView.reloadData()
        updateMapSpans()
        if isUnified != wasUnified { onLayoutChanged?() }
    }

    // MARK: - DiffPane

    var summary: String {
        let d = rows.diff
        let base = d.isIdentical ? S.identical : S.textSummary(changed: d.changed, added: d.added, removed: d.removed)
        return extraSummary.map { base + "  ·  " + $0 } ?? base
    }

    var spotTitles: [String] { Self.spotTitles(rows: rows, structuredLabels: structuredLabels) }

    /// 右の一覧に並べる違いの見出し。編集画面（`TextEditPane`）と共通。
    static func spotTitles(rows: TextRows, structuredLabels: [String?]?) -> [String] {
        rows.hunks.enumerated().map { i, h in
            if let labels = structuredLabels, labels.indices.contains(i), let label = labels[i] { return label }
            let r = rows.rows[h.row]
            // 見出しの行番号は、その側にある行のもの（消えた塊なら左、足された塊なら右）。
            let line = (r.left ?? r.right ?? 0) + 1
            let side = r.left != nil ? S.left : S.right
            let what: String
            switch h.kind {
            case .changed: what = S.hunkChanged(h.rows)
            case .removed: what = S.hunkRemoved(h.rows)
            case .added:   what = S.hunkAdded(h.rows)
            case .equal:   what = ""
            }
            return "\(side):\(line)  \(what)"
        }
    }

    func reveal(spot index: Int) {
        guard rows.hunks.indices.contains(index) else { return }
        currentSpot = index
        reveal(row: rows.hunks[index].row)
    }

    func revealNextSpot() -> Int? {
        let next: Int?
        if let cur = currentSpot {
            next = cur + 1 < rows.hunks.count ? cur + 1 : nil
        } else {
            next = rows.hunks.firstIndex { $0.row >= currentRow }
        }
        guard let next else { return nil }
        reveal(spot: next)
        return next
    }

    func revealPreviousSpot() -> Int? {
        let prev: Int?
        if let cur = currentSpot {
            prev = cur > 0 ? cur - 1 : nil
        } else {
            prev = rows.hunks.lastIndex { $0.row < currentRow }
        }
        guard let prev else { return nil }
        reveal(spot: prev)
        return prev
    }

    // MARK: - マージのあとに「いまの場所」へ戻る

    /// 画面の一番上にある行の、片側（`onLeft`）の行番号。その側に行が無い行（畳んだ行・
    /// 反対側だけの行）なら、下へ、それでも無ければ上へ探す。
    /// マージで書き換わるのは片方のファイルだけなので、呼び出し側は書き換わらない側で聞く
    /// （書き換わる側の行番号は、適用のたびにずれる）。
    func topLine(onLeft: Bool) -> Int? {
        guard rows.rowCount > 0 else { return nil }
        let visual = tableView.topVisibleRow
        let start = isUnified && unifiedLines.indices.contains(visual) ? unifiedLines[visual].row : min(visual, rows.rowCount - 1)
        func line(_ i: Int) -> Int? { onLeft ? rows.rows[i].left : rows.rows[i].right }
        for i in start..<rows.rowCount { if let l = line(i) { return l } }
        for i in stride(from: start - 1, through: 0, by: -1) { if let l = line(i) { return l } }
        return nil
    }

    /// `topLine` で控えた行（`onLeft` 側の `line` 行目）が一番上に来るよう戻す。
    /// **違いは選ばない**（自動で次の違いへ進めない）。次へ進むのは ⌥↓ を押したときだけ。
    func restore(line: Int, onLeft: Bool) {
        guard rows.rowCount > 0 else { return }
        let index = rows.rows.firstIndex { r in
            guard let l = onLeft ? r.left : r.right else { return false }
            return l >= line
        } ?? rows.rowCount - 1
        let visual = isUnified ? unifiedFirstLine[index] : index
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: max(0, tableView.rect(ofRow: visual).minY)))
        scrollView.reflectScrolledClipView(clip)
        currentSpot = nil
    }

    /// `index` 番目の違いを選ぶ。**画面は動かさない**（範囲の外なら端の違い）。
    /// 適用のあと「次の違い」を選んでおくのに使う ── 続けて「右へ適用」が押せる。
    func selectSpot(_ index: Int) -> Int? {
        guard !rows.hunks.isEmpty else { return nil }
        let spot = min(max(index, 0), rows.hunks.count - 1)
        currentSpot = spot
        let row = rows.hunks[spot].row
        selectingProgrammatically = true
        tableView.selectRowIndexes(IndexSet(integer: isUnified ? unifiedFirstLine[row] : row), byExtendingSelection: false)
        selectingProgrammatically = false
        return spot
    }

    private func reveal(row: Int) {
        guard rows.rowCount > 0 else { return }
        let row = min(row, rows.rowCount - 1)
        let visual = isUnified ? unifiedFirstLine[row] : row
        tableView.scrollRowToCenter(visual)
        selectingProgrammatically = true
        tableView.selectRowIndexes(IndexSet(integer: visual), byExtendingSelection: false)
        selectingProgrammatically = false
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !selectingProgrammatically else { return }
        // 表の行をクリックしたら、その行を含む違いを選ぶ（適用アイコンが押せる）。違いの外なら選ばない。
        let visual = tableView.selectedRow
        guard visual >= 0 else { currentSpot = nil; return }
        let row = isUnified && unifiedLines.indices.contains(visual) ? unifiedLines[visual].row : visual
        currentSpot = rows.hunks.firstIndex { row >= $0.row && row < $0.row + $0.rows }
        onSpotSelected?(currentSpot)
    }

    private var currentRow: Int {
        let visual = tableView.selectedRow >= 0 ? tableView.selectedRow : tableView.topVisibleRow
        return isUnified && unifiedLines.indices.contains(visual) ? unifiedLines[visual].row : visual
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int { isUnified ? unifiedLines.count : rows.rowCount }

    /// 今の見せ方での表の行数。表が古い行番号で問い合わせてきても、範囲の外は黙って弾くための物差し。
    private var visualRowCount: Int { isUnified ? unifiedLines.count : rows.rowCount }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        guard row >= 0, row < visualRowCount else { return nil }
        let v = tableView.makeRowView("textRow") { TextRowView() }
        v.table = tableView
        v.fullTint = nil
        v.stripe = row % 2 == 1          // 交互の縞（フォルダ比較と同じ青の濃淡）
        v.ghostLeft = false; v.ghostRight = false
        v.edgeKind = .equal; v.edgeTop = false; v.edgeBottom = false
        if isUnified {
            let u = unifiedLines[row]
            let r = rows.rows[u.row]
            v.leftTint = nil
            v.rightTint = nil
            if r.collapsedCount != nil {
                v.fullTint = Self.Tint.collapsed
            } else {
                switch u.side {
                case .both:  v.fullTint = isMerged(r) ? Self.Tint.merged : nil
                // 左は赤、右は緑（置き換えの 2 行も）。ヘッダの「− 左」「+ 右」の色と合わせる。
                case .left:  v.fullTint = Self.Tint.removed
                case .right: v.fullTint = Self.Tint.added
                }
            }
            return v
        }
        let r = rows.rows[row]
        if r.collapsedCount != nil {
            v.leftTint = Self.Tint.collapsed
            v.rightTint = Self.Tint.collapsed
        } else {
            v.leftTint = Self.tint(for: r.kind, side: .left)
            v.rightTint = Self.tint(for: r.kind, side: .right)
            v.ghostLeft = r.kind == .added       // 右にだけある行の、左は、空白
            v.ghostRight = r.kind == .removed
            // マージで持ってきた行は、書き換えた側だけ青く塗る。
            let merged = mergedSides(r)
            if merged.left { v.leftTint = Self.Tint.merged }
            if merged.right { v.rightTint = Self.Tint.merged }
            let e = edge(row: row)
            v.edgeKind = e.kind; v.edgeTop = e.top; v.edgeBottom = e.bottom
        }
        return v
    }

    /// 違いの塊の上端・下端か（左右表示のみ。折りたたみ行・マージ済みの行には引かない）。
    private func edge(row: Int) -> (kind: TextRows.Kind, top: Bool, bottom: Bool) {
        let r = rows.rows[row]
        guard r.collapsedCount == nil, r.kind != .equal, !isMerged(r) else { return (.equal, false, false) }
        func same(_ i: Int) -> Bool {
            rows.rows.indices.contains(i) && rows.rows[i].kind == r.kind && rows.rows[i].collapsedCount == nil && !isMerged(rows.rows[i])
        }
        return (r.kind, !same(row - 1), !same(row + 1))
    }

    /// 直前のマージで持ってきた行か（適用したあとは、もう両側で同じ行）。
    private func isMerged(_ r: TextRows.Row) -> Bool {
        let s = mergedSides(r)
        return s.left || s.right
    }

    /// 適用で持ってきた行は、どちら側のファイルの行か（書き換えた側）。
    private func mergedSides(_ r: TextRows.Row) -> (left: Bool, right: Bool) {
        guard !rows.marks.isEmpty, r.kind == .equal, r.collapsedCount == nil else { return (false, false) }
        var left = false, right = false
        for m in rows.marks {
            if m.onLeft, let l = r.left, m.lines.contains(l) { left = true }
            if !m.onLeft, let x = r.right, m.lines.contains(x) { right = true }
        }
        return (left, right)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let column = Column(rawValue: tableColumn.identifier.rawValue),
              row >= 0, row < visualRowCount else { return nil }
        let cell = tableView.makeLabelCell(tableColumn.identifier, font: font)
        cell.font = font
        if isUnified { return unifiedCell(cell, column: column, row: row) }
        let r = rows.rows[row]
        if let hidden = r.collapsedCount {
            // 畳んだ行の中身は要らない（どれも同じ）。文言は左の列だけに出す。
            cell.attributedStringValue = column == .textA ? collapsedLabel(hidden) : NSAttributedString(string: "")
            return cell
        }
        switch column {
        case .gutter: return gutterCell(row: row)
        case .numA: cell.attributedStringValue = number(r.left)
        case .numB: cell.attributedStringValue = number(r.right)
        case .textA:
            let (l, _) = rows.inlineRanges(r)
            cell.attributedStringValue = line(rows.leftText(r), ranges: l, changed: r.kind == .changed)
        case .textB:
            let (_, rr) = rows.inlineRanges(r)
            cell.attributedStringValue = line(rows.rightText(r), ranges: rr, changed: r.kind == .changed)
        }
        return cell
    }

    /// 統合表示（1 列）の 1 マス。
    private func unifiedCell(_ cell: NSTextField, column: Column, row: Int) -> NSView {
        let u = unifiedLines[row]
        let r = rows.rows[u.row]
        if let hidden = r.collapsedCount {
            cell.attributedStringValue = column == .textB ? collapsedLabel(hidden) : NSAttributedString(string: "")
            return cell
        }
        // 変わった行は 2 行に開いてある。行番号は文字を取る側のものだけ。
        let hasLeft = u.side != .right, hasRight = u.side != .left
        let (l, rr) = rows.inlineRanges(r)
        switch column {
        case .numA: cell.attributedStringValue = number(hasLeft ? r.left : nil)
        case .numB: cell.attributedStringValue = number(hasRight ? r.right : nil)
        case .textA, .gutter: cell.attributedStringValue = NSAttributedString(string: "")
        case .textB:
            cell.attributedStringValue = u.side == .left
                ? line(rows.leftText(r), ranges: l, mark: Tint.inlineRemoved)
                : line(rows.rightText(r), ranges: rr, mark: Tint.inlineAdded)
        }
        return cell
    }

    // MARK: - 差分の横の [→][←]

    /// 左右表示では、常に出す（左右の境の線と、差分の色の帯）。**矢印だけ**が、生の中身のときだけ
    /// （統合表示・整形し直した表示・履歴のプレビューは、書き戻せない。矢印は `gutterCell` が出し分ける）。
    private func updateGutterVisibility() {
        tableView.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(Column.gutter.rawValue))?.isHidden = isUnified
    }

    private func gutterCell(row: Int) -> NSView {
        let id = NSUserInterfaceItemIdentifier("gutterCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? MergeGutterCell) ?? {
            let c = MergeGutterCell(); c.identifier = id; return c
        }()
        let hunk = isMergeable && !isUnified && rows.rows[row].collapsedCount == nil ? hunkAtRow[row] : nil
        let r = rows.rows[row]
        let band: TextRows.Kind? = (r.collapsedCount == nil && r.kind != .equal) ? r.kind : nil
        let e = edge(row: row)
        cell.edge = (e.kind, e.top, e.bottom)
        cell.configure(visible: hunk != nil, kind: hunk.map { rows.hunks[$0].kind }, band: band,
                       checked: hunk.flatMap { checks[$0] })
        cell.onRight = { [weak self] in if let hunk { self?.toggleCheck(hunk: hunk, target: .right) } }
        cell.onLeft = { [weak self] in if let hunk { self?.toggleCheck(hunk: hunk, target: .left) } }
        return cell
    }

    // MARK: - 1 行の組み立て

    enum Side { case left, right }

    static func tint(for kind: TextRows.Kind, side: Side) -> NSColor? {
        switch kind {
        case .equal:   return nil
        case .changed: return Tint.changed
        case .removed: return side == .left ? Tint.removed : nil
        case .added:   return side == .right ? Tint.added : nil
        }
    }

    private func number(_ n: Int?) -> NSAttributedString {
        NSAttributedString(string: n.map { String($0 + 1) } ?? "",
                           attributes: [.font: font, .foregroundColor: Settings.dimText])
    }

    private func collapsedLabel(_ n: Int) -> NSAttributedString {
        NSAttributedString(string: S.collapsedLines(n),
                           attributes: [.font: font, .foregroundColor: Settings.dimText])
    }

    /// タブは 4 桁に開く（NSTextField はタブ幅を持たないので、開かないと詰まって見える）。
    /// `Settings.showInvisibles` が立っていれば、開いたタブの頭を `→`、スペースを `·` にする
    /// ── どちらも幅は変えない（1 文字 → 1 文字）ので、下の行内ハイライトの位置計算に影響しない。
    private func line(_ text: String?, ranges: [Range<Int>], mark: NSColor = Tint.inline,
                      changed: Bool = false) -> NSAttributedString {
        guard let text else { return NSAttributedString(string: "") }
        let out = NSMutableAttributedString(string: Self.displayText(text),
                                            attributes: [.font: font,
                                                         .foregroundColor: changed ? Tint.changedText : Settings.text])
        guard !ranges.isEmpty, !text.contains("\t") else { return out }
        // 範囲は Character 単位（CharDiff の約束）。NSString の UTF-16 の位置へ写す。
        let chars = Array(text)
        for r in ranges {
            let lo = min(r.lowerBound, chars.count), hi = min(r.upperBound, chars.count)
            guard hi > lo else { continue }
            let start = String(chars[0..<lo]).utf16.count
            let len = String(chars[lo..<hi]).utf16.count
            let range = NSRange(location: start, length: len)
            out.addAttribute(.backgroundColor, value: mark, range: range)
            if changed {   // 変わった範囲は太く（等幅なので、桁はずれない）
                out.addAttribute(.font, value: Settings.font(weight: .bold), range: range)
            }
        }
        return out
    }

    /// タブを 4 桁に開く。不可視文字表示が立っていれば、開いたタブの頭を `→`、
    /// スペースを `·` に置き換える（見た目だけ ── ハイライトの位置計算より前に呼ぶ）。
    /// テストから呼べるよう `private` にはしていない。
    static func displayText(_ text: String) -> String {
        guard Settings.showInvisibles else { return text.replacingOccurrences(of: "\t", with: "    ") }
        return text.replacingOccurrences(of: "\t", with: "→   ")
                   .replacingOccurrences(of: " ", with: "·")
    }
}

/// 行の地を左右で塗り分ける。消えた行は左だけ赤、足された行は右だけ緑。
final class TextRowView: OutlineRowView {
    var leftTint: NSColor?
    var rightTint: NSColor?
    /// 統合表示（1 列）のとき、行ぜんぶを塗る色。
    var fullTint: NSColor?
    weak var table: NSTableView?
    /// 違いの塊の上端・下端の線（種類の色）。
    var edgeKind: TextRows.Kind = .equal
    var edgeTop = false
    var edgeBottom = false
    /// 奇数行＝縞（地の上に、薄い青を敷く。色の付いた行は、その上に重なる）。
    var stripe = false
    /// その側に、行が無い（反対側にだけある行の、空白）。縞を敷かない ── 縞が透けると、空白が、まだらになる。
    var ghostLeft = false
    var ghostRight = false

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        defer { HunkEdges.draw(in: bounds, kind: edgeKind, top: edgeTop, bottom: edgeBottom) }
        if stripe {
            ListPane.Tint.stripe.withAlphaComponent(0.7).setFill()
            if ghostLeft || ghostRight, fullTint == nil, let table {
                let end = table.rect(ofColumn: 1).maxX + table.intercellSpacing.width / 2
                if !ghostLeft { NSRect(x: 0, y: 0, width: end, height: bounds.height).fill() }
                if !ghostRight { NSRect(x: end, y: 0, width: bounds.width - end, height: bounds.height).fill() }
            } else {
                bounds.fill()
            }
        }
        if let fullTint {
            fullTint.setFill()
            bounds.fill()
            return
        }
        guard let table else { return }
        // 列の境目は表に聞く（列幅は利用者が変えられる）。
        let leftEnd = table.rect(ofColumn: 1).maxX + table.intercellSpacing.width / 2
        if let leftTint {
            leftTint.setFill()
            NSRect(x: 0, y: 0, width: leftEnd, height: bounds.height).fill()
        }
        if let rightTint {
            rightTint.setFill()
            NSRect(x: leftEnd, y: 0, width: bounds.width - leftEnd, height: bounds.height).fill()
        }
    }
}

/// 左右の文字の間の細い列。違いの先頭行に ◁ ▷（チェックボックス）を出す。
/// 未チェックは輪郭だけ。押すと、その向きが塗りつぶし（アクセント色）になり、もう一方は消える（もう一度押すと外れる）。
@MainActor
final class MergeGutterCell: NSView {
    static let width: CGFloat = 40
    var onRight: (() -> Void)?
    var onLeft: (() -> Void)?
    private let right = NSButton()
    private let left = NSButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for (b, tip, action) in [(right, S.menuApplyToRight, #selector(tapRight)),
                                 (left, S.menuApplyToLeft, #selector(tapLeft))] {
            b.imagePosition = .imageOnly
            b.isBordered = false
            b.toolTip = tip
            b.target = self
            b.action = action
            b.translatesAutoresizingMaskIntoConstraints = false
            addSubview(b)
            b.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
            b.widthAnchor.constraint(equalToConstant: 18).isActive = true
        }
        left.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 1).isActive = true
        right.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -1).isActive = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// 差分の行では、背骨を種類の色で塗る（左右の差分が、帯でつながって見える）。
    private var band: NSColor?
    var edge: (kind: TextRows.Kind, top: Bool, bottom: Bool) = (.equal, false, false) { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    func configure(visible: Bool, kind: TextRows.Kind?, band: TextRows.Kind?, checked: TextRows.MergeTarget? = nil) {
        switch band {
        case .removed: self.band = NSColor.systemRed.withAlphaComponent(0.32)
        case .added: self.band = NSColor.systemGreen.withAlphaComponent(0.34)
        case .changed: self.band = NSColor(calibratedRed: 0.96, green: 0.71, blue: 0.16, alpha: 0.38)
        default: self.band = nil
        }
        needsDisplay = true
        right.isHidden = !visible
        left.isHidden = !visible
        // 未チェック＝薄い灰色の輪郭（▷ ◁）。チェック済み＝アクセント色の塗りつぶし（選んだ向きだけ。もう一方は消す）。
        func style(_ b: NSButton, symbol: String, on: Bool) {
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: on ? 15 : 12, weight: on ? .heavy : .regular))
            b.contentTintColor = on ? .controlAccentColor : NSColor.secondaryLabelColor.withAlphaComponent(0.6)
        }
        style(right, symbol: checked == .right ? "arrowtriangle.right.fill" : "arrowtriangle.right", on: checked == .right)
        style(left, symbol: checked == .left ? "arrowtriangle.left.fill" : "arrowtriangle.left", on: checked == .left)
        if visible {
            right.isHidden = checked == .left
            left.isHidden = checked == .right
        }
    }

    /// 左右の間の「背骨」。地色で区切り、両脇に細い線を引いて、ペインの境をはっきりさせる。
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.withAlphaComponent(0.85).setFill()
        bounds.fill()
        if let band { band.setFill(); bounds.fill() }
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
        HunkEdges.draw(in: bounds, kind: edge.kind, top: edge.top, bottom: edge.bottom)
    }

    @objc private func tapRight() { onRight?() }
    @objc private func tapLeft() { onLeft?() }
}
