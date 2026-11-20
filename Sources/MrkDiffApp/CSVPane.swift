import AppKit
import MrDiffCore

/// CSV/TSV の左右比較。左右それぞれが、セルの表（`NSTableView`）で、行をそろえて並べる。
/// 片側にしか無い行は、反対側が灰色の空行。違うセルは濃く、同じ行の他のセルは薄く塗る。
/// 見た目の並び（行番号｜左｜背骨｜行番号｜右｜地図）は、`TextEditPane` と同じ（窓の見出しが、そこに合わせてある）。
@MainActor
final class CSVPane: NSObject, DiffPane, NSTableViewDataSource, NSTableViewDelegate {

    private let container = NSView()
    private let leftScroll = NSScrollView()
    private let rightScroll = NSScrollView()
    private let leftTable = GridTableView()
    private let rightTable = GridTableView()
    private let leftNumbers = GridNumberView()
    private let rightNumbers = GridNumberView()
    private let spine = GridSpineView()
    let map = DiffMapView()
    var view: NSView { container }
    var scrollView: NSScrollView { rightScroll }

    private(set) var table: TableRows
    private let leftRaw: [[String]]
    private let rightRaw: [[String]]
    /// 突き合わせるキー列（nil なら行の順）。
    private(set) var keyColumn: Int?
    /// 先頭行（見出し）の名前で、右の列を左に合わせるか。
    private(set) var alignHeaders = false
    /// 比べ方を変えて、比較をやり直したとき（窓が、要約と違いの一覧を取り直す）。
    var onChanged: (() -> Void)?
    private let bar = NSView()
    private let keyPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let alignCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    /// ステータスバーの「文字コード · 改行」。
    let infoText: String
    /// 左右の中身の大きさ（編集モードに入れるかの判断に使う）。
    let byteCount: Int
    private var syncing = false
    private var currentSpot: Int? { didSet { map.currentSpan = currentSpot } }
    private var widths: [CGFloat] = []

    init(left: [[String]], right: [[String]], infoText: String, byteCount: Int) {
        self.leftRaw = left
        self.rightRaw = right
        self.table = TableRows(left: left, right: right)
        self.infoText = infoText
        self.byteCount = byteCount
        super.init()
        for (tv, scroll, numbers, left) in [(leftTable, leftScroll, leftNumbers, true), (rightTable, rightScroll, rightNumbers, false)] {
            tv.dataSource = self
            tv.delegate = self
            tv.isLeft = left
            tv.headerView = nil
            tv.selectionHighlightStyle = .none
            tv.intercellSpacing = .zero
            tv.gridStyleMask = []
            tv.usesAlternatingRowBackgroundColors = false
            tv.columnAutoresizingStyle = .noColumnAutoresizing
            scroll.documentView = tv
            scroll.hasHorizontalScroller = true
            scroll.hasVerticalScroller = false   // 縦のバーは出さない（右端の違いの地図が、位置の枠のドラッグで、バーの代わりをする。2 本は、しつこい・2026-11-16）
            scroll.borderType = .noBorder
            scroll.contentView.postsBoundsChangedNotifications = true
            numbers.table = tv
        }
        layout()
        buildBar()
        reloadAll()
        #if DEBUG
        // 画面の確認用（MRKDIFF_CSV_KEY=列の番号、MRKDIFF_CSV_ALIGN=1）。
        let env = ProcessInfo.processInfo.environment
        if env["MRKDIFF_CSV_KEY"] != nil || env["MRKDIFF_CSV_ALIGN"] == "1" {
            setCompare(key: env["MRKDIFF_CSV_KEY"].flatMap(Int.init), alignHeaders: env["MRKDIFF_CSV_ALIGN"] == "1")
        }
        #endif
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadAll() }
        }
    }

    private func layout() {
        bar.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(bar)
        for v in [leftNumbers, leftScroll, spine, rightNumbers, rightScroll, map] {
            v.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(v)
        }
        let numberW = LineNumberView.width
        NSLayoutConstraint.activate([
            leftNumbers.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bar.topAnchor.constraint(equalTo: container.topAnchor),
            bar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bar.heightAnchor.constraint(equalToConstant: 28),
            leftNumbers.topAnchor.constraint(equalTo: bar.bottomAnchor),
            leftNumbers.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            leftNumbers.widthAnchor.constraint(equalToConstant: numberW),
            leftScroll.leadingAnchor.constraint(equalTo: leftNumbers.trailingAnchor),
            leftScroll.topAnchor.constraint(equalTo: bar.bottomAnchor),
            leftScroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            spine.leadingAnchor.constraint(equalTo: leftScroll.trailingAnchor),
            spine.topAnchor.constraint(equalTo: bar.bottomAnchor),
            spine.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            spine.widthAnchor.constraint(equalToConstant: MergeGutterCell.width),
            rightNumbers.leadingAnchor.constraint(equalTo: spine.trailingAnchor),
            rightNumbers.topAnchor.constraint(equalTo: bar.bottomAnchor),
            rightNumbers.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            rightNumbers.widthAnchor.constraint(equalToConstant: numberW),
            rightScroll.leadingAnchor.constraint(equalTo: rightNumbers.trailingAnchor),
            rightScroll.topAnchor.constraint(equalTo: bar.bottomAnchor),
            rightScroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            rightScroll.widthAnchor.constraint(equalTo: leftScroll.widthAnchor),
            map.leadingAnchor.constraint(equalTo: rightScroll.trailingAnchor),
            map.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            map.topAnchor.constraint(equalTo: rightScroll.contentView.topAnchor),
            map.bottomAnchor.constraint(equalTo: rightScroll.contentView.bottomAnchor),
            map.widthAnchor.constraint(equalToConstant: DiffMapView.width),
        ])
        spine.table = rightTable
        map.onJump = { [weak self] row in self?.scrollTo(row: row, centered: true) }
        map.onAlign = { [weak self] rows, y in self?.rightTable.scrollRows(rows, toContentY: y) }
        map.onLayout = { [weak self] in self?.updateMapViewport() }
        map.onScrollTop = { [weak self] row in
            guard let self, self.table.rowCount > 0 else { return }
            self.rightTable.scrollRowToTop(min(max(row, 0), self.table.rowCount - 1))
        }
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

    // MARK: - 比べ方のバー

    private func buildBar() {
        let keyLabel = NSTextField(labelWithString: S.t("キー列", "Key column"))
        keyLabel.font = .systemFont(ofSize: 11)
        keyLabel.textColor = .secondaryLabelColor
        keyPopup.controlSize = .small
        keyPopup.font = .systemFont(ofSize: 11)
        keyPopup.target = self
        keyPopup.action = #selector(keyChanged(_:))
        keyPopup.toolTip = S.t("同じ値の行どうしを突き合わせる（並べ替えられていても、同じ行として比べる）",
                               "Match rows by this column's value (even if rows were reordered)")
        alignCheck.title = S.t("見出しで列を合わせる", "Match columns by header")
        alignCheck.controlSize = .small
        alignCheck.font = .systemFont(ofSize: 11)
        alignCheck.target = self
        alignCheck.action = #selector(alignChanged(_:))
        alignCheck.toolTip = S.t("先頭行の名前が同じ列どうしを、同じ列として比べる（列の順番や増減があっても）",
                                 "Compare columns with the same first-row name (even if column order differs)")
        let stack = NSStackView(views: [keyLabel, keyPopup, alignCheck])
        stack.orientation = .horizontal
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        bar.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bar.leadingAnchor, constant: LineNumberView.width + 6),
            stack.centerYAnchor.constraint(equalTo: bar.centerYAnchor),
        ])
        refreshKeyMenu()
    }

    /// キー列の候補は、左の先頭行（見出し）の名前。空なら列の記号（A, B, …）。
    private func refreshKeyMenu() {
        keyPopup.removeAllItems()
        keyPopup.addItem(withTitle: S.t("なし（行の順）", "None (row order)"))
        let header = leftRaw.first ?? []
        for c in 0..<max(table.columnCount, 1) {
            let name = c < header.count && !header[c].isEmpty ? header[c] : Self.columnLetter(c)
            keyPopup.addItem(withTitle: name)
        }
        keyPopup.selectItem(at: (keyColumn ?? -1) + 1)
    }

    static func columnLetter(_ c: Int) -> String {
        var n = c, s = ""
        repeat { s = String(UnicodeScalar(UInt8(65 + n % 26))) + s; n = n / 26 - 1 } while n >= 0
        return s
    }

    @objc private func keyChanged(_ sender: NSPopUpButton) {
        setCompare(key: sender.indexOfSelectedItem == 0 ? nil : sender.indexOfSelectedItem - 1, alignHeaders: alignHeaders)
    }

    @objc private func alignChanged(_ sender: NSButton) {
        setCompare(key: keyColumn, alignHeaders: sender.state == .on)
    }

    /// 比べ方を変えて、比較をやり直す。
    func setCompare(key: Int?, alignHeaders: Bool) {
        keyColumn = key
        self.alignHeaders = alignHeaders
        let right = alignHeaders ? CSV.alignColumns(left: leftRaw, right: rightRaw) : rightRaw
        table = TableRows(left: leftRaw, right: right, key: key)
        currentSpot = nil
        alignCheck.state = alignHeaders ? .on : .off
        refreshKeyMenu()
        reloadAll()
        onChanged?()
    }

    // MARK: - 組み立て

    private var rowHeight: CGFloat { (Settings.fontSize * 1.4).rounded() }

    /// 列の幅は、左右で同じにして、列がそろって見えるようにする（中身の長さに合わせ、上限あり）。
    static func columnWidths(for table: TableRows, font: NSFont) -> [CGFloat] {
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let sample = min(table.rowCount, 2000)
        return (0..<max(table.columnCount, 1)).map { c in
            var w: CGFloat = 0
            for i in 0..<sample {
                let r = table.rows[i]
                for cells in [r.left, r.right] {
                    if let cells, c < cells.count { w = max(w, (cells[c] as NSString).size(withAttributes: attrs).width) }
                }
            }
            return min(max(w + 18, 48), 300)
        }
    }

    private func reloadAll() {
        let bg = Settings.background ?? .textBackgroundColor
        let font = Settings.font(weight: .regular)
        widths = Self.columnWidths(for: table, font: font)
        for tv in [leftTable, rightTable] {
            tv.backgroundColor = bg
            tv.rowHeight = rowHeight
            for c in tv.tableColumns { tv.removeTableColumn(c) }
            for (i, w) in widths.enumerated() {
                let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c\(i)"))
                col.width = w
                col.minWidth = 20
                col.resizingMask = .userResizingMask
                tv.addTableColumn(col)
            }
            tv.reloadData()
        }
        leftNumbers.labels = table.rows.map { $0.leftIndex.map { String($0 + 1) } ?? "" }
        rightNumbers.labels = table.rows.map { $0.rightIndex.map { String($0 + 1) } ?? "" }
        spine.kinds = table.rows.map(\.kind)
        map.totalRows = table.rowCount
        map.spans = table.hunks.map {
            DiffMapView.Span(start: $0.row, end: $0.row + $0.count,
                             kind: $0.kind == .added ? .added : $0.kind == .removed ? .removed : .changed)
        }
        updateMapViewport()
        for v in [leftNumbers, rightNumbers, spine] { v.needsDisplay = true }
    }

    private func updateMapViewport() {
        let range = rightTable.rows(in: rightTable.visibleRect)
        map.visible = range.length > 0 ? range.location..<(range.location + range.length) : nil
        let clip = rightScroll.contentView.bounds.height
        let doc = table.rowCount > 0 ? rightTable.rect(ofRow: table.rowCount - 1).maxY : 0
        map.contentFraction = clip > 0 && doc > 0 ? min(1, doc / clip) : 1
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int { table.rowCount }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row >= 0, row < table.rowCount, let tableColumn,
              let c = Int(tableColumn.identifier.rawValue.dropFirst()) else { return nil }
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? GridCellView) ?? {
            let v = GridCellView(); v.identifier = id; return v
        }()
        let r = table.rows[row]
        let isLeft = tableView === leftTable
        let cells = isLeft ? r.left : r.right
        let text = cells.flatMap { c < $0.count ? $0[c] : nil } ?? ""
        let (top, bottom) = edge(row: row)
        cell.configure(text: text, tint: tint(r, cell: c, present: cells != nil, isLeft: isLeft),
                       emphasized: r.kind == .changed && r.changedCells.contains(c),
                       row: (r.kind, r.kind == .changed), edges: (top, bottom))
        // 交互の縞（フォルダ比較と同じ）。その側に行が無い（空白）なら敷かない。
        cell.stripe = row % 2 == 1 && cells != nil ? ListPane.Tint.stripe.withAlphaComponent(0.7) : nil
        return cell
    }

    private func edge(row: Int) -> (Bool, Bool) {
        let k = table.rows[row].kind
        guard k != .equal else { return (false, false) }
        return (row == 0 || table.rows[row - 1].kind != k, row == table.rowCount - 1 || table.rows[row + 1].kind != k)
    }

    private func tint(_ r: TableRows.Row, cell c: Int, present: Bool, isLeft: Bool) -> NSColor? {
        guard r.kind != .equal else { return nil }
        if !present { return NSColor.secondaryLabelColor.withAlphaComponent(0.10) }   // 片側にしか無い行の、反対側
        switch r.kind {
        case .removed: return TextTable.Tint.removed
        case .added: return TextTable.Tint.added
        case .changed: return r.changedCells.contains(c) ? TextTable.Tint.inline : TextTable.Tint.changed
        case .equal: return nil
        }
    }

    // MARK: - DiffPane

    var summary: String {
        table.isIdentical ? S.identical : S.textSummary(changed: table.changed, added: table.added, removed: table.removed)
    }

    var spotTitles: [String] {
        table.hunks.map { h in
            let r = table.rows[h.row]
            let line = (r.leftIndex ?? r.rightIndex ?? 0) + 1
            let side = r.leftIndex != nil ? S.left : S.right
            let what: String
            switch h.kind {
            case .changed: what = S.hunkChanged(h.count)
            case .removed: what = S.hunkRemoved(h.count)
            case .added: what = S.hunkAdded(h.count)
            case .equal: what = ""
            }
            return "\(side):\(line)  \(what)"
        }
    }

    func reveal(spot index: Int) {
        guard table.hunks.indices.contains(index) else { return }
        currentSpot = index
        scrollTo(row: table.hunks[index].row, centered: true)
    }

    private var topRow: Int { max(0, rightTable.rows(in: rightTable.visibleRect).location) }

    func revealNextSpot() -> Int? {
        let next = currentSpot.map { $0 + 1 < table.hunks.count ? $0 + 1 : nil } ?? table.hunks.firstIndex { $0.row >= topRow }
        guard let next else { return nil }
        reveal(spot: next); return next
    }

    func revealPreviousSpot() -> Int? {
        let prev = currentSpot.map { $0 > 0 ? $0 - 1 : nil } ?? table.hunks.lastIndex { $0.row < topRow }
        guard let prev else { return nil }
        reveal(spot: prev); return prev
    }

    private func scrollTo(row: Int, centered: Bool) {
        guard table.rowCount > 0 else { return }
        rightTable.scrollRowToCenter(min(max(row, 0), table.rowCount - 1))
    }

    // 試験用の読み口。
    var columnWidthsForTesting: [CGFloat] { widths }
    var leftTableForTesting: NSTableView { leftTable }
    var rightTableForTesting: NSTableView { rightTable }
}

// MARK: - 部品

final class GridTableView: NSTableView {
    var isLeft = true
    override var isFlipped: Bool { true }
}

/// 1 つのセル。地の色・文字・上下の線を、自分で描く（行の部品を作らないので軽い）。
final class GridCellView: NSView {
    private var text = ""
    private var tint: NSColor?
    private var emphasized = false
    private var changedRow = false
    private var kind: TextRows.Kind = .equal
    private var top = false, bottom = false
    /// 3-way の画面が使う：線の色を直接指定する／右寄せ（行番号）／薄い字。
    private var edgeColor: NSColor?
    private var rightAligned = false
    private var dim = false
    /// いま選んでいる塊：線を太く、アクセント色にする。
    private var emphasized3 = false
    /// 文字の左の余白・文字色（フォルダ比較の表が使う。既定は、従来どおり）。
    private var textLeading: CGFloat = 6
    private var textColorOverride: NSColor?
    /// 選んだ行の線を、細くする（文字に重ならない。行の高さが小さい一覧用）。
    private var thinEmphasis = false
    /// 日時・サイズなど、補足の文字（等幅でなく、小さめのシステムフォント）。
    private var small = false
    /// 一覧（フォルダ比較）の見た目：システムの文字・アイコン・開閉の印・中央の記号・縦線なし・選択の地。
    private var systemText = false
    private var icon: NSImage?
    private var disclosure: Bool?
    private var symbol: NSImage?
    private var showsSeparator = true
    private var selectionFill: NSColor?
    /// 行の縞（1 行おきの、ごく淡い地）。状態の色は、その上に重ねる。
    var stripe: NSColor?

    override var isFlipped: Bool { true }

    func configureMerge(text: String, tint: NSColor?, edgeColor: NSColor?, top: Bool, bottom: Bool,
                        rightAligned: Bool = false, dim: Bool = false, current: Bool = false,
                        leading: CGFloat = 6, bold: Bool = false, textColor: NSColor? = nil, thinEmphasis: Bool = false, small: Bool = false,
                        systemText: Bool = false, icon: NSImage? = nil, disclosure: Bool? = nil, symbol: NSImage? = nil,
                        separator: Bool = true, selectionFill: NSColor? = nil, stripe: NSColor? = nil) {
        self.stripe = stripe
        self.emphasized3 = current
        self.thinEmphasis = thinEmphasis
        self.small = small
        self.systemText = systemText; self.icon = icon; self.disclosure = disclosure; self.symbol = symbol
        self.showsSeparator = separator; self.selectionFill = selectionFill
        self.textLeading = leading
        self.textColorOverride = textColor
        self.text = text; self.tint = tint; self.emphasized = bold; self.changedRow = false
        self.kind = .equal; self.top = top; self.bottom = bottom
        self.edgeColor = edgeColor; self.rightAligned = rightAligned; self.dim = dim
        needsDisplay = true
    }

    /// 表の 1 マス（CSV）。縞の色 `stripe` は、`configure` のあとに、必要なら設定する（引数を増やさない）。
    func configure(text: String, tint: NSColor?, emphasized: Bool, row: (kind: TextRows.Kind, changed: Bool),
                   edges: (top: Bool, bottom: Bool)) {
        self.text = text; self.tint = tint; self.emphasized = emphasized; self.changedRow = row.changed
        self.kind = row.kind; self.top = edges.top; self.bottom = edges.bottom
        self.edgeColor = nil; self.rightAligned = false; self.dim = false; self.emphasized3 = false
        self.textLeading = 6; self.textColorOverride = nil; self.thinEmphasis = false; self.small = false
        self.systemText = false; self.icon = nil; self.disclosure = nil; self.symbol = nil
        self.showsSeparator = true; self.selectionFill = nil; self.stripe = nil
        needsDisplay = true
    }

    /// 色つきの SF Symbols（一覧の記号・アイコンの絵）。
    static func symbolImage(_ name: String, pointSize: CGFloat, weight: NSFont.Weight = .regular, color: NSColor) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight).applying(.init(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config)
    }

    override func draw(_ dirtyRect: NSRect) {
        drawBackground()
        drawContent()
        if showsSeparator {
            NSColor.separatorColor.withAlphaComponent(0.35).setFill()
            NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
        }
        drawEdges()
    }

    /// 地：縞 → 状態の色 → 選択の塗り、の順に重ねる。
    private func drawBackground() {
        for fill in [stripe, tint, selectionFill] { if let fill { fill.setFill(); bounds.fill() } }
    }

    private var textFont: NSFont {
        if small { return NSFont.systemFont(ofSize: max(10, Settings.fontSize - 2), weight: emphasized ? .bold : .regular) }
        if systemText { return NSFont.systemFont(ofSize: Settings.fontSize, weight: emphasized ? .semibold : .regular) }
        return Settings.font(weight: emphasized ? .bold : .regular)
    }

    /// [開閉の印][アイコン][名前]、と、真ん中の記号。
    private func drawContent() {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = rightAligned ? .right : .left
        let color = textColorOverride ?? (dim ? Settings.dimText : (changedRow ? TextTable.Tint.changedText : Settings.text))
        let s = NSAttributedString(string: text.replacingOccurrences(of: "\n", with: "⏎").replacingOccurrences(of: "\t", with: "→"),
                                   attributes: [.font: textFont, .foregroundColor: color, .paragraphStyle: style])
        let h = s.size().height
        var x = textLeading
        if let disclosure {
            let img = Self.symbolImage(disclosure ? "chevron.down" : "chevron.right", pointSize: 9, weight: .bold, color: .secondaryLabelColor)
            img?.draw(in: NSRect(x: x, y: (bounds.height - 10) / 2, width: 10, height: 10))
        }
        if disclosure != nil || icon != nil { x += 14 }
        if let icon {
            icon.draw(in: NSRect(x: x, y: (bounds.height - 15) / 2, width: 17, height: 15))
            x += 23
        }
        s.draw(in: NSRect(x: x, y: (bounds.height - h) / 2, width: max(0, bounds.width - x - 4), height: h))
        if let symbol {
            let side: CGFloat = 12
            symbol.draw(in: NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2, width: side, height: side))
        }
    }

    /// 上下の色の線は、いま見ている塊（`emphasized3`）にだけ引く。ほかの塊には、引かない（色の帯だけ。線は、うるさい）。
    private func drawEdges() {
        guard let edgeColor else {
            HunkEdges.draw(in: bounds, kind: kind, top: top, bottom: bottom)
            return
        }
        guard emphasized3 || HunkEdges.isEnabled else { return }
        let t = emphasized3 && !thinEmphasis ? HunkEdges.thickness + 2 : HunkEdges.thickness
        (emphasized3 ? NSColor.controlAccentColor : edgeColor).setFill()
        if top { NSRect(x: 0, y: 0, width: bounds.width, height: t).fill() }
        if bottom { NSRect(x: 0, y: bounds.height - t, width: bounds.width, height: t).fill() }
    }
}

/// 行番号（左右それぞれ。表の行に合わせて描く）。
final class GridNumberView: NSView {
    weak var table: NSTableView?
    var labels: [String] = [] { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        (Settings.background ?? .textBackgroundColor).setFill()
        bounds.fill()
        guard let table else { return }
        let font = Settings.font(weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: Settings.dimText]
        let range = table.rows(in: table.visibleRect)
        for row in range.location..<(range.location + range.length) where labels.indices.contains(row) {
            let r = convert(table.rect(ofRow: row), from: table)
            if labels[row].isEmpty { continue }   // 番号の無い行（空白）には、縞を敷かない（まだらになる）
            if row % 2 == 1 { ListPane.Tint.stripe.withAlphaComponent(0.7).setFill(); NSRect(x: 0, y: r.minY, width: bounds.width, height: r.height).fill() }
            let s = NSAttributedString(string: labels[row], attributes: attrs)
            let size = s.size()
            s.draw(at: NSPoint(x: bounds.width - 8 - size.width, y: r.midY - size.height / 2))
        }
    }
}

/// 左右の間の列。違いの行を、種類の色で塗って、左右をつなぐ（矢印は、表の比較では出さない）。
final class GridSpineView: NSView {
    weak var table: NSTableView?
    var kinds: [TextRows.Kind] = [] { didSet { needsDisplay = true } }
    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.withAlphaComponent(0.85).setFill()
        bounds.fill()
        if let table {
            let edges = HunkEdges.edges(kinds: kinds)
            let range = table.rows(in: table.visibleRect)
            for row in range.location..<(range.location + range.length) where kinds.indices.contains(row) {
                let color: NSColor
                switch kinds[row] {
                case .removed: color = NSColor.systemRed.withAlphaComponent(0.32)
                case .added: color = NSColor.systemGreen.withAlphaComponent(0.34)
                case .changed: color = NSColor(calibratedRed: 0.96, green: 0.71, blue: 0.16, alpha: 0.38)
                case .equal: continue
                }
                let r = convert(table.rect(ofRow: row), from: table)
                color.setFill()
                NSRect(x: 0, y: r.minY, width: bounds.width, height: r.height).fill()
                HunkEdges.draw(in: NSRect(x: 0, y: r.minY, width: bounds.width, height: r.height),
                               kind: kinds[row], top: edges[row].top, bottom: edges[row].bottom)
            }
        }
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
        NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
    }
}
