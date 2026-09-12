import AppKit

/// 16 進の表。**表は 1 つで、A と B を同じ行に並べる**（HexRows の設計そのまま）。
///
/// 見えている行しか組まない（NSTableView が要るときだけ `HexRows.row` を呼ぶ）。
/// 1 行は 5 列: オフセット | A の 16 進 | A の文字 | B の 16 進 | B の文字。
@MainActor
final class HexTable: NSObject, NSTableViewDataSource, NSTableViewDelegate {

    let tableView = NSTableView()
    let scrollView = NSScrollView()

    var rows: HexRows? {
        didSet { tableView.reloadData() }
    }

    /// 選択が動いたとき（オフセット）。次へ／前への起点に使う。
    var onSelectOffset: ((Int?) -> Void)?

    private static let font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
    private static let boldFont = NSFont.monospacedSystemFont(ofSize: 11, weight: .bold)
    /// 違うバイトの地。赤ではなく金 ── アイコンと同じ色で「ここ」を指す。
    private static let differsBackground = NSColor(calibratedRed: 0.96, green: 0.71, blue: 0.16, alpha: 0.35)
    private static let missingColor = NSColor.tertiaryLabelColor

    enum Column: String, CaseIterable {
        case offset, hexA, asciiA, hexB, asciiB
        var title: String {
            switch self {
            case .offset: return "offset"
            case .hexA:   return "A"
            case .asciiA: return ""
            case .hexB:   return "B"
            case .asciiB: return ""
            }
        }
        var width: CGFloat {
            switch self {
            case .offset: return 84
            case .hexA, .hexB: return 336
            case .asciiA, .asciiB: return 122
            }
        }
    }

    override init() {
        super.init()
        for c in Column.allCases {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(c.rawValue))
            col.title = c.title
            col.width = c.width
            col.minWidth = c.width
            col.resizingMask = []
            tableView.addTableColumn(col)
        }
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 18
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.intercellSpacing = NSSize(width: 6, height: 0)
        tableView.allowsMultipleSelection = false
        // 選択の青は違いの金を隠す。塗らずに細い枠だけにする（HexRowView）。
        tableView.selectionHighlightStyle = .regular
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.headerView = NSTableHeaderView()

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.borderType = .noBorder
    }

    // MARK: - 移動

    /// そのオフセットの行を画面に出して選ぶ。
    func reveal(offset: Int) {
        guard let rows, rows.rowCount > 0 else { return }
        let row = min(HexRows.rowIndex(forOffset: offset), rows.rowCount - 1)
        // 端ではなく真ん中に出す。前後の文脈が見えないと「どこが」の答えにならない。
        let rowRect = tableView.rect(ofRow: row)
        let visibleHeight = scrollView.contentView.bounds.height
        let y = max(0, rowRect.midY - visibleHeight / 2)
        scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }

    /// いまの起点。選択があればその行の先頭、無ければ見えている一番上の行。
    var currentOffset: Int {
        if tableView.selectedRow >= 0 { return tableView.selectedRow * HexRows.bytesPerRow }
        let visible = tableView.rows(in: scrollView.contentView.bounds)
        return max(0, visible.location) * HexRows.bytesPerRow
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int { rows?.rowCount ?? 0 }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("hexRow")
        if let v = tableView.makeView(withIdentifier: id, owner: nil) as? HexRowView { return v }
        let v = HexRowView()
        v.identifier = id
        return v
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let rows, let tableColumn, let column = Column(rawValue: tableColumn.identifier.rawValue) else { return nil }
        let id = tableColumn.identifier
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField) ?? {
            let f = NSTextField(labelWithString: "")
            f.identifier = id
            f.font = Self.font
            // 折り返しを切る。切らないと、幅が少し足りない行が `-` や `+` で 2 行目へ折れて
            // 1 行目しか見えない（文字列側に折り返し点がある ASCII 列で実際に起きた）。
            f.usesSingleLineMode = true
            f.cell?.wraps = false
            f.cell?.isScrollable = true
            f.lineBreakMode = .byClipping
            return f
        }()
        let r = rows.row(row)
        switch column {
        case .offset:
            cell.stringValue = String(format: "%08X", r.offset)
            cell.textColor = .secondaryLabelColor
            cell.attributedStringValue = NSAttributedString(string: cell.stringValue,
                                                            attributes: [.font: Self.font, .foregroundColor: NSColor.secondaryLabelColor])
        case .hexA:   cell.attributedStringValue = Self.hexLine(r.a)
        case .hexB:   cell.attributedStringValue = Self.hexLine(r.b)
        case .asciiA: cell.attributedStringValue = Self.asciiLine(r.a)
        case .asciiB: cell.attributedStringValue = Self.asciiLine(r.b)
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = tableView.selectedRow
        onSelectOffset?(row >= 0 ? row * HexRows.bytesPerRow : nil)
    }

    // MARK: - 1 行の組み立て

    /// `00 11 22 …`。8 バイト目のあとに 1 つ余分に空ける（16 進ダンプの慣習）。
    private static func hexLine(_ cells: [HexRows.Cell]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for (i, c) in cells.enumerated() {
            if i > 0 { out.append(NSAttributedString(string: i == 8 ? "  " : " ", attributes: [.font: font])) }
            out.append(byte(c, text: c.value.map { String(format: "%02X", $0) } ?? "··"))
        }
        return out
    }

    /// 印字できる ASCII はそのまま、それ以外は `.`。
    private static func asciiLine(_ cells: [HexRows.Cell]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for c in cells {
            let ch: String
            if let v = c.value {
                ch = (0x20...0x7E).contains(v) ? String(UnicodeScalar(v)) : "."
            } else {
                ch = " "
            }
            out.append(byte(c, text: ch))
        }
        return out
    }

    private static func byte(_ c: HexRows.Cell, text: String) -> NSAttributedString {
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        if c.value == nil {
            attrs[.foregroundColor] = missingColor
        }
        if c.differs {
            attrs[.font] = boldFont
            attrs[.backgroundColor] = differsBackground
        }
        return NSAttributedString(string: text, attributes: attrs)
    }
}

/// 選択した行。塗りつぶさず、アクセント色の細い枠で「いまここ」だけを言う。
/// 塗ると、違いの金の地と文字の色が選択の青に負けて、肝心の違いが見えなくなる。
final class HexRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let rect = bounds.insetBy(dx: 1, dy: 0.5)
        NSColor.controlAccentColor.withAlphaComponent(0.9).setStroke()
        let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
        path.lineWidth = 1.5
        path.stroke()
    }
    /// 枠だけなので、文字色を白に反転させない。
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
}
