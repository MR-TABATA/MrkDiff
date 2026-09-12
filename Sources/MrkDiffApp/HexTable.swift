import AppKit

/// 16 進の表。**表は 1 つで、A と B を同じ行に並べる**（HexRows の設計そのまま）。
///
/// 見えている行しか組まない（NSTableView が要るときだけ `HexRows.row` を呼ぶ）。
/// 1 行は 5 列: オフセット | A の 16 進 | A の文字 | B の 16 進 | B の文字。
@MainActor
final class HexTable: NSObject, NSTableViewDataSource, NSTableViewDelegate, DiffPane {

    let tableView = NSTableView()
    let scrollView = NSScrollView()
    var view: NSView { scrollView }

    let rows: HexRows
    private let spots: [HexRows.Spot]
    /// いまいる違い（一覧の添字）。行の先頭のオフセットから引き直すと、行の途中にある違い
    /// （0x0BDF の行の先頭は 0x0BD0）を「次」でもう一度見つけて動かなかった。
    private var currentSpot: Int?
    /// 自分で選択を動かしているあいだ true（利用者のクリックと区別する）。
    private var selectingProgrammatically = false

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
            case .hexA:   return S.left
            case .asciiA: return ""
            case .hexB:   return S.right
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

    init(rows: HexRows) {
        self.rows = rows
        self.spots = rows.spots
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
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.headerView = NSTableHeaderView()

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.borderType = .noBorder
    }

    // MARK: - DiffPane

    var summary: String {
        let r = rows.result
        if r.isIdentical { return S.identical }
        var parts: [String] = []
        if !r.regions.isEmpty {
            parts.append(S.summary(regions: r.regions.count, bytes: r.differingBytes, common: min(r.sizeA, r.sizeB)))
        }
        if r.sizeA != r.sizeB { parts.append(S.sizes(r.sizeA, r.sizeB)) }
        return parts.joined(separator: "  ·  ")
    }

    var spotTitles: [String] {
        spots.map { s in
            let kind: String
            switch s.kind {
            case .changed: kind = ""
            case .onlyA:   kind = "  " + S.onlyA
            case .onlyB:   kind = "  " + S.onlyB
            }
            return String(format: "%08X  %@ B%@", s.offset, S.fmt(s.length), kind)
        }
    }

    func reveal(spot index: Int) {
        guard spots.indices.contains(index) else { return }
        currentSpot = index
        reveal(offset: spots[index].offset)
    }

    /// いまの違いの次。違いにいないとき（クリックで行を選んだ・まだ飛んでいない）は、
    /// その行より後ろの最初の違い。
    func revealNextSpot() -> Int? {
        let next: Int?
        if let cur = currentSpot {
            next = cur + 1 < spots.count ? cur + 1 : nil
        } else {
            next = spots.firstIndex { $0.offset >= currentOffset }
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
            prev = spots.lastIndex { $0.offset < currentOffset }
        }
        guard let prev else { return nil }
        reveal(spot: prev)
        return prev
    }

    /// そのオフセットの行を真ん中に出して選ぶ。
    func reveal(offset: Int) {
        guard rows.rowCount > 0 else { return }
        let row = min(HexRows.rowIndex(forOffset: offset), rows.rowCount - 1)
        tableView.scrollRowToCenter(row)
        selectingProgrammatically = true
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        selectingProgrammatically = false
    }

    /// 利用者が行をクリックしたら「違いにいる」状態を解く。
    func tableViewSelectionDidChange(_ notification: Notification) {
        if !selectingProgrammatically { currentSpot = nil }
    }

    /// 起点のオフセット。選択があればその行の先頭、無ければ見えている一番上の行。
    private var currentOffset: Int {
        let row = tableView.selectedRow >= 0 ? tableView.selectedRow : tableView.topVisibleRow
        return row * HexRows.bytesPerRow
    }

    // MARK: - NSTableViewDataSource

    func numberOfRows(in tableView: NSTableView) -> Int { rows.rowCount }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        tableView.makeRowView("hexRow") { OutlineRowView() }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let column = Column(rawValue: tableColumn.identifier.rawValue) else { return nil }
        let cell = tableView.makeLabelCell(tableColumn.identifier, font: Self.font)
        let r = rows.row(row)
        switch column {
        case .offset:
            cell.attributedStringValue = NSAttributedString(
                string: String(format: "%08X", r.offset),
                attributes: [.font: Self.font, .foregroundColor: NSColor.secondaryLabelColor])
        case .hexA:   cell.attributedStringValue = Self.hexLine(r.a)
        case .hexB:   cell.attributedStringValue = Self.hexLine(r.b)
        case .asciiA: cell.attributedStringValue = Self.asciiLine(r.a)
        case .asciiB: cell.attributedStringValue = Self.asciiLine(r.b)
        }
        return cell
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
        if c.value == nil { attrs[.foregroundColor] = missingColor }
        if c.differs {
            attrs[.font] = boldFont
            attrs[.backgroundColor] = differsBackground
        }
        return NSAttributedString(string: text, attributes: attrs)
    }
}
