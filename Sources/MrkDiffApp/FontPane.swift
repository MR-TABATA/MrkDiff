import AppKit
import MrDiffCore

/// フォント。**違った字形を 1 行 1 文字で並べる：左の字形・右の字形・重ね。**
///
/// 判定は公開コア（`compareFonts` ＝ 両方が持つ文字を同じ枠に描いて画素比較）。ここは
/// 同じ描き手（`FontGlyphs`）で少し大きく描き直して見せるだけ。重ねは左を赤・右を青で
/// 透かし、重なった所は黒に見える ── ずれた所だけ色が残る。
/// 片方にしか無い文字は、字形の列が片側だけ埋まる。
@MainActor
final class FontPane: NSObject, NSTableViewDataSource, NSTableViewDelegate, DiffPane {

    let tableView = NSTableView()
    let scrollView = NSScrollView()
    var view: NSView { scrollView }

    private let comparison: FontComparison
    private let glyphsA: FontGlyphs?
    private let glyphsB: FontGlyphs?
    private let cell = 64

    private enum Row { case changed(UInt32), onlyA(UInt32), onlyB(UInt32) }
    private let rows: [Row]
    private var currentSpot: Int?
    private var selectingProgrammatically = false
    /// 描いた字形の写し（行ごと。表は行を作り直すので、描き直さないために持つ）。
    private var imageCache: [String: NSImage] = [:]

    enum Column: String, CaseIterable { case char, a, b, overlay }

    init(a: Data, b: Data, comparison: FontComparison) {
        self.comparison = comparison
        glyphsA = FontGlyphs(data: a, cell: cell)
        glyphsB = FontGlyphs(data: b, cell: cell)
        rows = comparison.changed.map(Row.changed) + comparison.onlyA.map(Row.onlyA) + comparison.onlyB.map(Row.onlyB)
        super.init()
        for c in Column.allCases {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(c.rawValue))
            switch c {
            case .char:
                col.title = S.fontColChar
                col.width = 150; col.minWidth = 120
            case .a:
                col.title = S.left
                col.width = CGFloat(cell + 8); col.minWidth = CGFloat(cell + 8); col.resizingMask = []
            case .b:
                col.title = S.right
                col.width = CGFloat(cell + 8); col.minWidth = CGFloat(cell + 8); col.resizingMask = []
            case .overlay:
                col.title = S.fontColOverlay
                col.width = CGFloat(cell + 8); col.minWidth = CGFloat(cell + 8); col.resizingMask = []
            }
            tableView.addTableColumn(col)
        }
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = CGFloat(cell + 8)
        tableView.intercellSpacing = NSSize(width: 6, height: 2)
        tableView.allowsMultipleSelection = false
        tableView.headerView = NSTableHeaderView()
        tableView.backgroundColor = Settings.background ?? .controlBackgroundColor
        tableView.usesAlternatingRowBackgroundColors = false
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tableView.backgroundColor = Settings.background ?? .controlBackgroundColor
            }
        }
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
    }

    // MARK: - DiffPane

    var summary: String {
        var parts: [String] = []
        if comparison.isIdentical {
            parts.append(S.fontIdentical(comparison.compared))
        } else {
            parts.append(comparison.changed.isEmpty
                         ? S.fontSameGlyphs(comparison.compared)
                         : S.fontSummary(changed: comparison.changed.count, of: comparison.compared))
            if !comparison.onlyA.isEmpty { parts.append(S.fontOnly(S.onlyA, comparison.onlyA.count)) }
            if !comparison.onlyB.isEmpty { parts.append(S.fontOnly(S.onlyB, comparison.onlyB.count)) }
        }
        if comparison.nameA != comparison.nameB { parts.append("\(comparison.nameA) → \(comparison.nameB)") }
        if let va = comparison.versionA, let vb = comparison.versionB, va != vb { parts.append("\(va) → \(vb)") }
        return parts.joined(separator: "  ·  ")
    }

    var spotTitles: [String] {
        rows.map { r in
            switch r {
            case .changed(let c): return describeCodepoint(c)
            case .onlyA(let c):   return "\(S.onlyA)  \(describeCodepoint(c))"
            case .onlyB(let c):   return "\(S.onlyB)  \(describeCodepoint(c))"
            }
        }
    }

    func reveal(spot index: Int) {
        guard rows.indices.contains(index) else { return }
        currentSpot = index
        selectingProgrammatically = true
        tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        tableView.scrollRowToCenter(index)
        selectingProgrammatically = false
    }

    func revealNextSpot() -> Int? {
        let next = (currentSpot ?? tableView.topVisibleRow - 1) + 1
        guard next < rows.count else { return nil }
        reveal(spot: next)
        return next
    }

    func revealPreviousSpot() -> Int? {
        let prev = (currentSpot ?? tableView.topVisibleRow) - 1
        guard prev >= 0 else { return nil }
        reveal(spot: prev)
        return prev
    }

    // MARK: - 表

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        tableView.makeRowView("font-row") { OutlineRowView() }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn.flatMap({ Column(rawValue: $0.identifier.rawValue) }) else { return nil }
        let (code, inA, inB): (UInt32, Bool, Bool)
        switch rows[row] {
        case .changed(let c): (code, inA, inB) = (c, true, true)
        case .onlyA(let c):   (code, inA, inB) = (c, true, false)
        case .onlyB(let c):   (code, inA, inB) = (c, false, true)
        }
        if column == .char {
            let f = tableView.makeLabelCell(NSUserInterfaceItemIdentifier("font-char"),
                                            font: .monospacedSystemFont(ofSize: Settings.fontSize, weight: .regular))
            f.stringValue = describeCodepoint(code)
            f.textColor = inA && inB ? .labelColor : (inA ? .systemRed : .systemGreen)
            return f
        }
        let id = NSUserInterfaceItemIdentifier("font-img")
        let iv = (tableView.makeView(withIdentifier: id, owner: nil) as? NSImageView) ?? {
            let v = NSImageView(); v.identifier = id; v.imageScaling = .scaleNone; return v
        }()
        switch column {
        case .a:       iv.image = inA ? glyphImage("a", code) { self.glyphsA?.render(code) } : nil
        case .b:       iv.image = inB ? glyphImage("b", code) { self.glyphsB?.render(code) } : nil
        case .overlay: iv.image = inA && inB ? overlayImage(code) : nil
        case .char:    break
        }
        return iv
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !selectingProgrammatically, tableView.selectedRow >= 0 else { return }
        currentSpot = tableView.selectedRow
    }

    // MARK: - 絵

    private func glyphImage(_ side: String, _ code: UInt32, _ render: () -> [UInt8]?) -> NSImage? {
        let key = "\(side)-\(code)"
        if let cached = imageCache[key] { return cached }
        guard let px = render() else { return nil }
        let img = Self.grayImage(px, cell: cell)
        imageCache[key] = img
        return img
    }

    /// 左を赤、右を青で透かして重ねる。両方が塗った画素は暗く、片方だけの画素に色が残る。
    private func overlayImage(_ code: UInt32) -> NSImage? {
        let key = "o-\(code)"
        if let cached = imageCache[key] { return cached }
        guard let a = glyphsA?.render(code), let b = glyphsB?.render(code) else { return nil }
        var rgba = [UInt8](repeating: 255, count: cell * cell * 4)
        for i in 0..<(cell * cell) {
            let ia = 255 - Int(a[i]), ib = 255 - Int(b[i])   // 塗りの濃さ（0 = 白地）
            // 白地から、左の塗りぶんだけ緑と青を落とす（赤が残る）、右の塗りぶんだけ赤と緑を落とす（青が残る）。
            rgba[i * 4]     = UInt8(max(0, 255 - ib - ia / 4))
            rgba[i * 4 + 1] = UInt8(max(0, 255 - ia - ib))
            rgba[i * 4 + 2] = UInt8(max(0, 255 - ia - ib / 4))
        }
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
              let cg = CGImage(width: cell, height: cell, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: cell * 4,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cell, height: cell))
        imageCache[key] = img
        return img
    }

    private static func grayImage(_ px: [UInt8], cell: Int) -> NSImage? {
        guard let provider = CGDataProvider(data: Data(px) as CFData),
              let cg = CGImage(width: cell, height: cell, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: cell,
                               space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                               provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: cell, height: cell))
    }
}
