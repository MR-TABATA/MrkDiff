import AppKit

/// 窓の真ん中に入るもの（Hex の表・テキストの表・いずれ画像）。
/// 窓は種類を知らずに、要約・違いの一覧・次へ／前へだけをこれ経由で扱う。
@MainActor
protocol DiffPane: AnyObject {
    var view: NSView { get }
    /// 上に出す要約。
    var summary: String { get }
    /// 右の一覧に並べる「違い」の見出し。
    var spotTitles: [String] { get }
    /// `index` 番目の違いへ飛ぶ。
    func reveal(spot index: Int)
    /// いまの位置から次・前の違いへ飛び、その添字を返す。無ければ nil（回り込まない）。
    func revealNextSpot() -> Int?
    func revealPreviousSpot() -> Int?
}

/// 表の選択行。塗りつぶさず、アクセント色の細い枠で「いまここ」だけを言う。
/// 塗ると、違いの色と文字の色が選択の青に負けて、肝心の違いが見えなくなる。
class OutlineRowView: NSTableRowView {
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

extension NSTableView {
    /// 行を端ではなく真ん中に出す。前後の文脈が見えないと「どこが」の答えにならない。
    func scrollRowToCenter(_ row: Int) {
        guard let scrollView = enclosingScrollView else { scrollRowToVisible(row); return }
        let rowRect = rect(ofRow: row)
        let visibleHeight = scrollView.contentView.bounds.height
        var y = max(0, rowRect.midY - visibleHeight / 2)
        // 行の境目に合わせる。中途半端な位置だと、先頭の行が、半分切れて見える。
        let top = self.row(at: NSPoint(x: 0, y: y))
        if y > 0, top >= 0 { y = rect(ofRow: top).minY }
        scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.origin.x, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    /// 行 `row` が一番上に来るように動かす（動かせる範囲に収める）。地図のつまみのドラッグで使う。
    func scrollRowToTop(_ row: Int) {
        guard let scrollView = enclosingScrollView, numberOfRows > 0 else { return }
        let clip = scrollView.contentView
        let y = rect(ofRow: min(max(row, 0), numberOfRows - 1)).minY - clip.contentInsets.top
        let target = NSRect(x: clip.bounds.origin.x, y: y, width: clip.bounds.width, height: clip.bounds.height)
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    /// 行の範囲 `rows` の**中心**が、本文の領域の上端から `y` の高さに来るように動かす（動かせる範囲に収める）。
    /// 地図の帯を押したとき、押した帯の中心の高さに、本文のその違いの中心を持ってくるために使う。
    func scrollRows(_ rows: Range<Int>, toContentY y: CGFloat) {
        guard let scrollView = enclosingScrollView, numberOfRows > 0 else { return }
        let first = min(max(rows.lowerBound, 0), numberOfRows - 1)
        let last = min(max(rows.upperBound - 1, first), numberOfRows - 1)
        let center = (rect(ofRow: first).minY + rect(ofRow: last).maxY) / 2
        let clip = scrollView.contentView
        let target = NSRect(x: clip.bounds.origin.x, y: center - y - clip.contentInsets.top, width: clip.bounds.width, height: clip.bounds.height)
        clip.scroll(to: clip.constrainBoundsRect(target).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    /// 見えている一番上の行（選択が無いときの起点）。
    var topVisibleRow: Int {
        guard let scrollView = enclosingScrollView else { return 0 }
        return max(0, rows(in: scrollView.contentView.bounds).location)
    }

    func makeRowView<T: NSTableRowView>(_ id: String, _ make: () -> T) -> T {
        let ident = NSUserInterfaceItemIdentifier(id)
        if let v = makeView(withIdentifier: ident, owner: nil) as? T { return v }
        let v = make()
        v.identifier = ident
        return v
    }

    /// 1 行の文字だけのセル。折り返しを切る ── 切らないと、幅が少し足りない行が `-` や
    /// `+` で 2 行目へ折れて 1 行目しか見えない（Hex の ASCII 列で実際に起きた）。
    func makeLabelCell(_ id: NSUserInterfaceItemIdentifier, font: NSFont) -> NSTextField {
        if let f = makeView(withIdentifier: id, owner: nil) as? NSTextField { return f }
        let f = NSTextField(labelWithString: "")
        f.identifier = id
        f.font = font
        f.usesSingleLineMode = true
        f.cell?.wraps = false
        f.cell?.isScrollable = true
        f.lineBreakMode = .byClipping
        return f
    }
}
