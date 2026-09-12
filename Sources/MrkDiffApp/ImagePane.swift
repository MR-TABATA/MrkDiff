import AppKit
import MrDiffCore

/// 画像の重ね合わせ。**A の上に B を透かして重ね、違う画素に金の印を置く。**
///
/// CLI が「12,481 画素が違う、最初は (412, 88)」と言った、その先の「じゃあ実際どこよ」を
/// 見せる場所。判定は公開コア（`comparePixels` / `differingPixels`）で、ここは絵にするだけ
/// ── 見せる側が自分で比べ直さない（数と絵が食い違わない）。
@MainActor
final class ImagePane: NSObject, DiffPane {

    private let root = NSStackView()
    private let scrollView = NSScrollView()
    private let canvas = ImageCanvas()
    private let blend = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let showMask = NSButton(checkboxWithTitle: S.highlightDifferences, target: nil, action: nil)
    private let zoomLabel = NSTextField(labelWithString: "")
    private var fitOnce: NSObjectProtocol?
    var view: NSView { root }

    private let comparison: ImageComparison
    private let sizeA: Size
    private let sizeB: Size
    private let firstPoint: Point?

    /// `mask` は 1 画素 1 バイト（寸法が違えば nil）。
    init(a: DecodedImage, b: DecodedImage) {
        sizeA = a.size
        sizeB = b.size
        comparison = comparePixels(a: a.pixels, sizeA: a.size, b: b.pixels, sizeB: b.size, bytesPerPixel: a.bytesPerPixel)
        if case .differ(let d) = comparison { firstPoint = d.first } else { firstPoint = nil }
        let mask = differingPixels(a: a.pixels, sizeA: a.size, b: b.pixels, sizeB: b.size, bytesPerPixel: a.bytesPerPixel)
        super.init()

        canvas.imageA = Self.cgImage(a)
        canvas.imageB = Self.cgImage(b)
        canvas.mask = mask.flatMap { Self.maskImage($0, size: a.size) }
        canvas.canvasSize = NSSize(width: max(a.size.width, b.size.width), height: max(a.size.height, b.size.height))
        canvas.blend = 0.5
        canvas.showMask = true

        buildLayout()
    }

    // MARK: - DiffPane

    var summary: String {
        switch comparison {
        case .identical:
            return S.identical
        case .sizeMismatch(let a, let b):
            return S.imageSizes(a, b)
        case .differ(let d):
            return S.imageSummary(changed: d.changed, total: d.total, percent: d.displayPercent, first: d.first, maxGap: d.maxGap)
        }
    }

    var spotTitles: [String] {
        firstPoint.map { [S.firstDifference($0)] } ?? []
    }

    func reveal(spot index: Int) {
        guard index == 0, let p = firstPoint else { return }
        centre(on: p)
    }

    /// 画像の「違い」は 1 つ（最初の位置）しか持たない。塊の一覧は判定側の仕事で、まだ無い。
    func revealNextSpot() -> Int? {
        guard let p = firstPoint else { return nil }
        centre(on: p)
        return 0
    }
    func revealPreviousSpot() -> Int? { revealNextSpot() }

    private func centre(on p: Point) {
        // 100% に寄せてから、その画素を真ん中に。
        if scrollView.magnification < 1 { setZoom(1) }
        let m = scrollView.magnification
        let visible = scrollView.contentView.bounds.size
        let x = CGFloat(p.x) - visible.width / 2 / m
        let y = canvas.canvasSize.height - CGFloat(p.y) - visible.height / 2 / m
        scrollView.contentView.scroll(to: NSPoint(x: max(0, x), y: max(0, y)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    // MARK: - 操作

    @objc private func blendChanged(_ sender: NSSlider) {
        canvas.blend = CGFloat(sender.doubleValue)
    }

    @objc private func maskToggled(_ sender: NSButton) {
        canvas.showMask = sender.state == .on
    }

    @objc private func zoomFit(_ sender: Any?) {
        let visible = scrollView.contentView.bounds.size
        let size = canvas.canvasSize
        guard size.width > 0, size.height > 0 else { return }
        setZoom(min(visible.width / size.width, visible.height / size.height, 1))
    }

    @objc private func zoomActual(_ sender: Any?) { setZoom(1) }

    private func setZoom(_ m: CGFloat) {
        scrollView.magnification = m
        zoomLabel.stringValue = String(format: "%.0f%%", m * 100)
    }

    // MARK: - 組み立て

    private func buildLayout() {
        blend.target = self
        blend.action = #selector(blendChanged(_:))
        blend.isContinuous = true
        blend.widthAnchor.constraint(equalToConstant: 180).isActive = true
        showMask.target = self
        showMask.action = #selector(maskToggled(_:))
        showMask.state = .on

        let labelA = NSTextField(labelWithString: "A")
        let labelB = NSTextField(labelWithString: "B")
        for l in [labelA, labelB] { l.font = .systemFont(ofSize: 11, weight: .semibold); l.textColor = .secondaryLabelColor }
        let fit = NSButton(title: S.zoomFit, target: self, action: #selector(zoomFit(_:)))
        let actual = NSButton(title: "100%", target: self, action: #selector(zoomActual(_:)))
        for b in [fit, actual] { b.bezelStyle = .accessoryBarAction; b.controlSize = .small }
        zoomLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        zoomLabel.textColor = .secondaryLabelColor

        let bar = NSStackView(views: [labelA, blend, labelB, NSBox.spacer(16), showMask, NSBox.spacer(24), fit, actual, zoomLabel])
        bar.orientation = .horizontal
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)

        scrollView.documentView = canvas
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.allowsMagnification = true
        scrollView.minMagnification = 0.05
        scrollView.maxMagnification = 32
        scrollView.borderType = .noBorder
        scrollView.backgroundColor = .windowBackgroundColor
        scrollView.drawsBackground = true
        canvas.frame = NSRect(origin: .zero, size: canvas.canvasSize)

        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 0
        root.addArrangedSubview(bar)
        root.addArrangedSubview(scrollView)
        bar.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        scrollView.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true

        // 最初は全体が見える倍率で。**窓に載って大きさが決まってから** 1 度だけ
        // （async では早すぎて、決まる前の大きさで計算していた）。
        scrollView.contentView.postsFrameChangedNotifications = true
        fitOnce = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: scrollView.contentView, queue: .main
        ) { [weak self] _ in
            guard let self, let token = self.fitOnce else { return }
            NotificationCenter.default.removeObserver(token)
            self.fitOnce = nil
            self.zoomFit(nil)
        }
    }

    // MARK: - 画素 → 絵

    /// コアは 8bit RGBA / sRGB に正規化して返す（ImageLoading）。それをそのまま CGImage に。
    private static func cgImage(_ img: DecodedImage) -> CGImage? {
        guard img.bytesPerPixel == 4 else { return nil }
        let data = Data(img.pixels)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: img.size.width, height: img.size.height,
                       bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: img.size.width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// 違う画素だけ金（アイコンと同じ色）、あとは透明。
    private static func maskImage(_ mask: [UInt8], size: Size) -> CGImage? {
        var px = [UInt8](repeating: 0, count: mask.count * 4)
        // premultiplied: 金 (245,181,42) × α 0.6
        let a: UInt8 = 153
        let r = UInt8(245 * 0.6), g = UInt8(181 * 0.6), b = UInt8(42 * 0.6)
        for (i, m) in mask.enumerated() where m != 0 {
            px[i * 4] = r; px[i * 4 + 1] = g; px[i * 4 + 2] = b; px[i * 4 + 3] = a
        }
        guard let provider = CGDataProvider(data: Data(px) as CFData) else { return nil }
        return CGImage(width: size.width, height: size.height,
                       bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size.width * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

/// 描く場所。A、その上に B（透かし）、その上に印。倍率が上がったら画素をぼかさない。
final class ImageCanvas: NSView {
    var imageA: CGImage?
    var imageB: CGImage?
    var mask: CGImage?
    var canvasSize = NSSize.zero { didSet { frame = NSRect(origin: .zero, size: canvasSize) } }
    var blend: CGFloat = 0.5 { didSet { needsDisplay = true } }
    var showMask = true { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { canvasSize }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // 透明の下地は市松。透明な画像でも「何も無い」と「白」が見分けられる。
        drawCheckerboard(ctx, dirtyRect)
        ctx.interpolationQuality = .none
        // 上下を CG の向きに合わせる（isFlipped なので）。
        ctx.saveGState()
        ctx.translateBy(x: 0, y: canvasSize.height)
        ctx.scaleBy(x: 1, y: -1)
        // A は不透明のまま、B だけ透かす。両方を薄くすると下地の市松が透けて、
        // 「半透明の絵」ではなく「薄い絵」に見えてしまう。
        if let a = imageA {
            ctx.setAlpha(1)
            ctx.draw(a, in: rectFlipped(width: a.width, height: a.height))
        }
        if let b = imageB {
            ctx.setAlpha(blend)
            ctx.draw(b, in: rectFlipped(width: b.width, height: b.height))
        }
        if showMask, let m = mask {
            ctx.setAlpha(1)
            ctx.draw(m, in: rectFlipped(width: m.width, height: m.height))
        }
        ctx.restoreGState()
    }

    /// 左上そろえ。CG は左下原点なので、上辺を canvasSize.height に合わせる。
    private func rectFlipped(width: Int, height: Int) -> CGRect {
        CGRect(x: 0, y: canvasSize.height - CGFloat(height), width: CGFloat(width), height: CGFloat(height))
    }

    private func drawCheckerboard(_ ctx: CGContext, _ rect: NSRect) {
        let cell: CGFloat = 8
        NSColor(white: 0.92, alpha: 1).setFill()
        rect.fill()
        NSColor(white: 0.82, alpha: 1).setFill()
        let x0 = Int(rect.minX / cell), x1 = Int(rect.maxX / cell) + 1
        let y0 = Int(rect.minY / cell), y1 = Int(rect.maxY / cell) + 1
        for y in y0..<y1 {
            for x in x0..<x1 where (x + y) % 2 == 0 {
                NSRect(x: CGFloat(x) * cell, y: CGFloat(y) * cell, width: cell, height: cell).fill()
            }
        }
    }
}

extension NSBox {
    /// 横並びの隙間。
    static func spacer(_ width: CGFloat) -> NSView {
        let v = NSView()
        v.widthAnchor.constraint(equalToConstant: width).isActive = true
        return v
    }
}
