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
    /// いま押している帯と、押した高さ・帯の中心の高さ（ドラッグしている間、動いたぶんだけ、中心をずらし続ける）。
    private var anchor: (span: Span, pressY: CGFloat, centerY: CGFloat)?
    /// 文書が、見える高さの何割を占めるか（1＝見える高さより長い。短いときは、その割合）。
    /// 短い文書は、地図の上のほうだけを使う ── 本文の行の位置と、帯の位置が、そろう（全高に引き伸ばすと、ずれて見える）。
    var contentFraction: CGFloat = 1 { didSet { if oldValue != contentFraction { needsDisplay = true } } }
    private var mapHeight: CGFloat { bounds.height * min(max(contentFraction, 0.02), 1) }

    override var isFlipped: Bool { true }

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
        if let visible, !visible.isEmpty {
            // 見えている位置の印：薄い色の塗りつぶし（透過。下の帯の色が透ける）。長さは、見えている範囲の一部
            // （正確な長さではなく、位置の目印。最低の高さは残す）。
            // 位置は、スクロールバーと同じ決め方：先頭にいれば上端に付き、末尾にいれば下端に付く
            // （見えている範囲の中心に置くと、いちばん上でも、上端まで届かない）。
            let full = Geometry.viewport(visible, totalRows: totalRows, height: h)
            let height = min(h, max(Geometry.minimumViewportHeight, full.height * Self.viewportShare))
            let scrollable = max(1, totalRows - visible.count)
            let fraction = min(max(CGFloat(visible.lowerBound) / CGFloat(scrollable), 0), 1)
            NSColor.labelColor.withAlphaComponent(0.16).setFill()
            NSRect(x: inner.minX, y: fraction * (h - height), width: inner.width, height: height).fill()
        }
    }

    /// 見えている位置の印の長さ（見えている範囲に対する割合）。
    static let viewportShare: CGFloat = 0.25

    // MARK: - クリック・ドラッグで移る

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        anchor = onAlign == nil ? nil : span(atY: p.y).map { ($0, p.y, bandCenter($0)) }
        move(toY: p.y)
    }

    override func mouseDragged(with event: NSEvent) {
        move(toY: convert(event.locationInWindow, from: nil).y)
    }

    override func mouseUp(with event: NSEvent) { anchor = nil }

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
    func jumpForTesting(y: CGFloat) {
        anchor = onAlign == nil ? nil : span(atY: y).map { ($0, y, bandCenter($0)) }
        move(toY: y)
        anchor = nil
    }
}
