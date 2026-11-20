import AppKit
import MrDiffCore

/// ロケーションペイン。**ファイル全体のどこに違いがあるか**を、細い縦の帯で見渡す
/// （WinMerge の左端の地図と同じ考え方。1,000 万行でも、塊の数しか描かない）。
///
/// - 赤＝左にだけある（消えた）、緑＝右にだけある（足された）、橙＝変わった。
/// - 枠＝いま画面に見えている範囲。いま選んでいる違いは、アクセント色で囲む。
/// - 帯をクリック（ドラッグ）すると、その位置へ移る。
///
/// 位置の計算は、画面に依らない純関数（`Geometry`）にしてあり、テストで固定している。
@MainActor
final class DiffMapView: NSView {

    /// 地図に描く塊。`start` ..< `end` は、表の行（いま見えている並びの行）の添字。
    struct Span: Equatable {
        enum Kind: Equatable { case added, removed, changed }
        let start: Int
        let end: Int
        let kind: Kind
    }

    /// 地図の領域の幅（押せる範囲）。帯と位置の印は、真ん中の `drawnWidth` だけに描く（両脇の余白も、押せる）。
    static let width: CGFloat = 14
    /// 帯と位置の印の見た目の幅（細く。横長は、きれいでない）。
    static let drawnWidth: CGFloat = 8

    var spans: [Span] = [] { didSet { if oldValue != spans { needsDisplay = true } } }
    /// 表の行の総数（地図の縦の長さに当たる）。
    var totalRows = 0 { didSet { if oldValue != totalRows { needsDisplay = true } } }
    /// いま画面に見えている範囲（表の行）。
    var visible: Range<Int>? { didSet { if oldValue != visible { needsDisplay = true } } }
    /// いま選んでいる違い（`spans` の添字）。
    var currentSpan: Int? { didSet { if oldValue != currentSpan { needsDisplay = true } } }
    /// 帯のクリック・ドラッグで、その位置の表の行へ移したいとき。
    var onJump: ((Int) -> Void)?
    /// 帯（違い）を押したとき（その違いの表の行の範囲、本文の違いの**中心**を置きたい、地図の上端からの高さ）。
    /// 押した帯の中心の高さに、本文のその違いの中心が来るように動かす ── 押した色と、本文の色が、同じ高さで並ぶ。
    var onAlign: ((Range<Int>, CGFloat) -> Void)?
    /// つまみ（いまの位置の印）をつかんでドラッグしたとき、一番上に来てほしい表の行。
    /// 無ければ、`onJump`（その行を真ん中へ）に倒す。
    var onScrollTop: ((Int) -> Void)?
    /// つまみをつかんでいる間の、つまみの上端から押した所までの高さ。nil なら、つかんでいない。
    private var thumbGrab: CGFloat?
    /// いま押している帯と、押した高さ・帯の中心の高さ（ドラッグしている間、動いたぶんだけ、中心をずらし続ける）。
    private var anchor: (span: Span, pressY: CGFloat, centerY: CGFloat)?
    /// 文書が、見える高さの何割を占めるか（1＝見える高さより長い。短いときは、その割合）。
    /// 短い文書は、地図の上のほうだけを使う ── 本文の行の位置と、帯の位置が、そろう（全高に引き伸ばすと、ずれて見える）。
    var contentFraction: CGFloat = 1 { didSet { if oldValue != contentFraction { needsDisplay = true } } }
    private var mapHeight: CGFloat { bounds.height * min(max(contentFraction, 0.02), 1) }

    override var isFlipped: Bool { true }

    /// 配置が決まったあとに呼ぶ（持ち主が、見えている範囲を取り直す）。
    /// 作った直後は、本文の領域に大きさが無く、見えている範囲を読めない。スクロールするまで、いまの位置の印が
    /// 出なかった（違いが密なとき、位置を目でつかめなかった）。
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        // 配置の最中に、制約や再描画を触らない。次の回しで、取り直す。
        if onLayout != nil { DispatchQueue.main.async { [weak self] in self?.onLayout?() } }
    }

    /// 押せる印（指の形のカーソル）。
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override var intrinsicContentSize: NSSize { NSSize(width: Self.width, height: NSView.noIntrinsicMetric) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        toolTip = S.t("違いの地図（クリックで、その位置へ）", "Diff map (click to jump)")
        setAccessibilityLabel(S.t("違いの地図", "Diff map"))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    // MARK: - 位置の計算（画面に依らない）

    enum Geometry {
        /// 塊が薄くなりすぎて見えなくならないための最小の高さ。
        static let minimumSpanHeight: CGFloat = 2
        /// 見えている範囲の枠の最小の高さ。
        static let minimumViewportHeight: CGFloat = 6

        /// 表の行 `row` の上端が、高さ `height` の地図の、どの縦の位置か。
        static func y(forRow row: Int, totalRows: Int, height: CGFloat) -> CGFloat {
            guard totalRows > 0 else { return 0 }
            return CGFloat(min(max(row, 0), totalRows)) / CGFloat(totalRows) * height
        }

        /// 地図の縦の位置 `y` が指す、表の行（範囲の外は端の行）。
        static func row(forY y: CGFloat, totalRows: Int, height: CGFloat) -> Int {
            guard totalRows > 0, height > 0 else { return 0 }
            let r = Int((y / height * CGFloat(totalRows)).rounded(.down))
            return min(max(r, 0), totalRows - 1)
        }

        /// 塊 `span` を描く縦の範囲（上端・高さ）。薄くなりすぎないよう最小の高さを保つ。
        static func band(for span: Span, totalRows: Int, height: CGFloat) -> (y: CGFloat, height: CGFloat) {
            let top = y(forRow: span.start, totalRows: totalRows, height: height)
            let bottom = y(forRow: span.end, totalRows: totalRows, height: height)
            let h = max(minimumSpanHeight, bottom - top)
            // 最小の高さで下へはみ出すなら、上へずらして、地図の中に収める。
            return (y: min(top, max(0, height - h)), height: h)
        }

        /// つまみ（いまの位置の印）の最小の高さ。つかめる大きさ（`minimumViewportHeight` は、描くだけの最小）。
        static let minimumThumbHeight: CGFloat = 18

        /// つまみの縦の範囲（上端・高さ）。位置は、スクロールバーと同じ決め方：先頭にいれば上端に付き、
        /// 末尾にいれば下端に付く。長さは、見えている範囲の `share` 倍（最低でも `minimumThumbHeight`）。
        static func thumb(visible: Range<Int>, totalRows: Int, height: CGFloat, share: CGFloat) -> (y: CGFloat, height: CGFloat) {
            let full = viewport(visible, totalRows: totalRows, height: height)
            let h = min(height, max(minimumThumbHeight, full.height * share))
            let scrollable = max(1, totalRows - visible.count)
            let fraction = min(max(CGFloat(visible.lowerBound) / CGFloat(scrollable), 0), 1)
            return (y: fraction * (height - h), height: h)
        }

        /// 高さ `y` を押したとき、つまみとして動かすか（上下に `slop` の余裕）。違いの帯と重なっていても、つまみが先
        /// （違いが密でも、つまみが、つかめる）。
        static func hitsThumb(y: CGFloat, thumb: (y: CGFloat, height: CGFloat), slop: CGFloat) -> Bool {
            y >= thumb.y - slop && y <= thumb.y + thumb.height + slop
        }

        /// `thumb` の逆。つまみの上端を高さ `y` に置いたとき、一番上に来る表の行（範囲の外は端）。
        static func topRow(forThumbY y: CGFloat, thumbHeight: CGFloat, totalRows: Int, visibleCount: Int, height: CGFloat) -> Int {
            guard totalRows > 0, height > thumbHeight else { return 0 }
            let scrollable = max(1, totalRows - visibleCount)
            let fraction = min(max(y / (height - thumbHeight), 0), 1)
            return min(max(Int((fraction * CGFloat(scrollable)).rounded()), 0), max(0, totalRows - 1))
        }

        /// 見えている範囲の枠（上端・高さ）。
        static func viewport(_ range: Range<Int>, totalRows: Int, height: CGFloat) -> (y: CGFloat, height: CGFloat) {
            let top = y(forRow: range.lowerBound, totalRows: totalRows, height: height)
            let bottom = y(forRow: range.upperBound, totalRows: totalRows, height: height)
            let h = max(minimumViewportHeight, bottom - top)
            return (y: min(top, max(0, height - h)), height: h)
        }
    }

    /// 違いの塊（`TextRows.Hunk`）から、地図の塊を作る。`visualStart` は、`rows` の添字が、
    /// 表のどの行から始まるか（左右表示なら同じ値、1 列表示なら、開いた行の位置）。
    /// `rows.count` を渡したときは、表の行の総数を返すこと。
    static func spans(from hunks: [TextRows.Hunk], visualStart: (Int) -> Int) -> [Span] {
        hunks.compactMap { h in
            let kind: Span.Kind
            switch h.kind {
            case .added: kind = .added
            case .removed: kind = .removed
            case .changed: kind = .changed
            case .equal: return nil
            }
            let start = visualStart(h.row)
            return Span(start: start, end: max(start + 1, visualStart(h.row + h.rows)), kind: kind)
        }
    }

    // MARK: - 描画

    private static func color(_ kind: Span.Kind) -> NSColor {
        switch kind {
        case .added: return NSColor.systemGreen
        case .removed: return NSColor.systemRed
        case .changed: return NSColor(calibratedRed: 0.96, green: 0.71, blue: 0.16, alpha: 1)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        bounds.fill()
        let h = mapHeight
        guard totalRows > 0, h > 0 else { return }
        // 帯と位置の印は、同じ幅（真ん中の `drawnWidth`）。両脇の余白は、描かないが、押せる。
        let drawn = min(Self.drawnWidth, bounds.width)
        let inner = NSRect(x: (bounds.width - drawn) / 2, y: 0, width: drawn, height: h)
        // いま選んでいる違いは、枠で囲まず、色の濃さで示す（ほかは、少し薄く）。
        for (i, span) in spans.enumerated() {
            let band = Geometry.band(for: span, totalRows: totalRows, height: h)
            Self.color(span.kind).withAlphaComponent(i == currentSpan ? 1.0 : 0.6).setFill()
            NSRect(x: inner.minX, y: band.y, width: inner.width, height: band.height).fill()
        }
        if let thumb = thumbRect() {
            // つまみ（いまの位置の印）：薄い色の塗りつぶし＋細い枠（下の帯の色が透ける。違いが密でも、紛れない）。
            let rect = NSRect(x: inner.minX, y: thumb.y, width: inner.width, height: thumb.height)
            NSColor.labelColor.withAlphaComponent(thumbGrab == nil ? 0.20 : 0.32).setFill()
            rect.fill()
            NSColor.labelColor.withAlphaComponent(0.55).setStroke()
            let outline = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
            outline.lineWidth = 1
            outline.stroke()
        }
    }

    /// つまみの縦の範囲（見えている範囲が分からないときは nil）。
    private func thumbRect() -> (y: CGFloat, height: CGFloat)? {
        guard totalRows > 0, mapHeight > 0, let visible, !visible.isEmpty else { return nil }
        return Geometry.thumb(visible: visible, totalRows: totalRows, height: mapHeight, share: Self.viewportShare)
    }

    /// 見えている位置の印の長さ（見えている範囲に対する割合）。
    static let viewportShare: CGFloat = 0.25

    // MARK: - クリック・ドラッグで移る

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if press(y: p.y) { needsDisplay = true }
    }

    /// 高さ `y` を押したときの動き。つまみの上なら、つまみとして握る（違いの帯の上でも、つまみが先。違いが密でも、
    /// つかめる）。そうでなければ、帯に合わせる／その位置へ移る。本物の `mouseDown` と、試験が、同じ道を通る。
    /// - Returns: つまみを握ったら true。
    @discardableResult private func press(y: CGFloat) -> Bool {
        if let thumb = thumbRect(), Geometry.hitsThumb(y: y, thumb: thumb, slop: Self.thumbSlop) {
            thumbGrab = y - thumb.y
            anchor = nil
            return true
        }
        anchor = onAlign == nil ? nil : span(atY: y).map { ($0, y, bandCenter($0)) }
        move(toY: y)
        return false
    }

    override func mouseDragged(with event: NSEvent) {
        let y = convert(event.locationInWindow, from: nil).y
        if let grab = thumbGrab { dragThumb(toY: y, grab: grab) } else { move(toY: y) }
    }

    override func mouseUp(with event: NSEvent) {
        anchor = nil
        if thumbGrab != nil { thumbGrab = nil; needsDisplay = true }
    }

    /// つまみを、つかんだ所を保ったまま、`y` へ動かす。
    private func dragThumb(toY y: CGFloat, grab: CGFloat) {
        guard let thumb = thumbRect(), let visible else { return }
        let row = Geometry.topRow(forThumbY: y - grab, thumbHeight: thumb.height, totalRows: totalRows,
                                  visibleCount: visible.count, height: mapHeight)
        if let onScrollTop { onScrollTop(row) } else { onJump?(row) }
    }

    /// つまみとして押せる範囲の、上下の余裕。
    static let thumbSlop: CGFloat = 4

    private func move(toY y: CGFloat) {
        if let anchor {
            onAlign?(anchor.span.start..<anchor.span.end, min(max(anchor.centerY + (y - anchor.pressY), 0), bounds.height))
        } else {
            onJump?(Geometry.row(forY: y, totalRows: totalRows, height: mapHeight))
        }
    }

    /// 高さ `y` にある帯（違い）。細い帯でも押せるよう、上下に少し余裕を持たせる。
    func span(atY y: CGFloat) -> Span? {
        guard totalRows > 0 else { return nil }
        let h = mapHeight
        return spans.first { s in
            let band = Geometry.band(for: s, totalRows: totalRows, height: h)
            return y >= band.y - Self.hitSlop && y <= band.y + band.height + Self.hitSlop
        }
    }

    private static let hitSlop: CGFloat = 8

    /// 帯の中心の高さ。
    private func bandCenter(_ s: Span) -> CGFloat {
        let band = Geometry.band(for: s, totalRows: totalRows, height: mapHeight)
        return band.y + band.height / 2
    }

    // 試験用の読み口。
    var spanCountForTesting: Int { spans.count }
    var thumbForTesting: (y: CGFloat, height: CGFloat)? { thumbRect() }
    /// 高さ `y` を押した結果（本物の `mouseDown` と同じ判定）。つまみを握れば true、帯・ジャンプへ回れば false。
    @discardableResult func pressForTesting(y: CGFloat) -> Bool { press(y: y) }
    var isHoldingThumbForTesting: Bool { thumbGrab != nil }
    func releaseForTesting() { thumbGrab = nil; anchor = nil }
    /// つまみの上端 `thumbTop` を、`grabY`（つまみの上端から `grab` 下）でつかんで、`toY` へドラッグした結果。
    func dragThumbForTesting(grabY: CGFloat, toY: CGFloat) {
        guard let thumb = thumbRect() else { return }
        thumbGrab = grabY - thumb.y
        dragThumb(toY: toY, grab: thumbGrab!)
        thumbGrab = nil
    }
    func jumpForTesting(y: CGFloat) {
        anchor = onAlign == nil ? nil : span(atY: y).map { ($0, y, bandCenter($0)) }
        move(toY: y)
        anchor = nil
    }
}
