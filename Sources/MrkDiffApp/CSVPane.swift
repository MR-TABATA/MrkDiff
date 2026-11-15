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

    let table: TableRows
    /// ステータスバーの「文字コード · 改行」。
    let infoText: String
    /// 左右の中身の大きさ（編集モードに入れるかの判断に使う）。
    let byteCount: Int
    private var syncing = false
    private var currentSpot: Int? { didSet { map.currentSpan = currentSpot } }
    private var widths: [CGFloat] = []

    init(table: TableRows, infoText: String, byteCount: Int) {
        self.table = table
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
            scroll.hasVerticalScroller = !left
            scroll.borderType = .noBorder
            scroll.contentView.postsBoundsChangedNotifications = true
            numbers.table = tv
        }
        layout()
        reloadAll()
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadAll() }
        }
    }

    private func layout() {
        for v in [leftNumbers, leftScroll, spine, rightNumbers, rightScroll, map] {
            v.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(v)
        }
        let numberW = LineNumberView.width
        NSLayoutConstraint.activate([
            leftNumbers.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            leftNumbers.topAnchor.constraint(equalTo: container.topAnchor),
            leftNumbers.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            leftNumbers.widthAnchor.constraint(equalToConstant: numberW),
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
            rightNumbers.widthAnchor.constraint(equalToConstant: numberW),
            rightScroll.leadingAnchor.constraint(equalTo: rightNumbers.trailingAnchor),
            rightScroll.topAnchor.constraint(equalTo: container.topAnchor),
            rightScroll.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            rightScroll.widthAnchor.constraint(equalTo: leftScroll.widthAnchor),
            map.leadingAnchor.constraint(equalTo: rightScroll.trailingAnchor),
            map.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            map.topAnchor.constraint(equalTo: container.topAnchor),
            map.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            map.widthAnchor.constraint(equalToConstant: DiffMapView.width),
        ])
        spine.table = rightTable
        map.onJump = { [weak self] row in self?.scrollTo(row: row, centered: true) }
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
                       emphasized: r.kind == .changed && r.changedCells.contains(c), changedRow: r.kind == .changed,
                       kind: r.kind, top: top, bottom: bottom)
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

    override var isFlipped: Bool { true }

    func configure(text: String, tint: NSColor?, emphasized: Bool, changedRow: Bool,
                   kind: TextRows.Kind, top: Bool, bottom: Bool) {
        self.text = text; self.tint = tint; self.emphasized = emphasized; self.changedRow = changedRow
        self.kind = kind; self.top = top; self.bottom = bottom
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        if let tint { tint.setFill(); bounds.fill() }
        let font = Settings.font(weight: emphasized ? .bold : .regular)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let color = changedRow ? TextTable.Tint.changedText : Settings.text
        let s = NSAttributedString(string: text.replacingOccurrences(of: "\n", with: "⏎").replacingOccurrences(of: "\t", with: "→"),
                                   attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        let h = s.size().height
        s.draw(in: NSRect(x: 6, y: (bounds.height - h) / 2, width: max(0, bounds.width - 10), height: h))
        NSColor.separatorColor.withAlphaComponent(0.35).setFill()
        NSRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height).fill()
        HunkEdges.draw(in: bounds, kind: kind, top: top, bottom: bottom)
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
        for row in range.location..<(range.location + range.length) where labels.indices.contains(row) && !labels[row].isEmpty {
            let r = convert(table.rect(ofRow: row), from: table)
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
