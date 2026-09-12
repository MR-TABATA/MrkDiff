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
    private let modes = NSSegmentedControl(labels: [S.modeSideBySide, S.modeOnion, S.modeSwipe],
                                           trackingMode: .selectOne, target: nil, action: nil)
    private let sliderLabelA = NSTextField(labelWithString: S.left)
    private let sliderLabelB = NSTextField(labelWithString: S.right)
    private let blend = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let showMask = NSButton(checkboxWithTitle: S.highlightDifferences, target: nil, action: nil)
    private let zoomLabel = NSTextField(labelWithString: "")
    private var fitOnce: NSObjectProtocol?
    var view: NSView { root }

    private let a: DecodedImage
    private let b: DecodedImage
    private var comparison: ImageComparison = .identical
    private var regions: [PixelRegion] = []
    /// 全体の色の差（B − A の平均）。しきい値に依らないので 1 回だけ。
    private lazy var tone: ToneDifference? = toneDifference(a: a.pixels, sizeA: a.size, b: b.pixels, sizeB: b.size,
                                                            bytesPerPixel: a.bytesPerPixel)
    /// いまいる塊（一覧の添字）。
    private var currentSpot: Int?
    /// しきい値。0 = 完全一致。JPEG の撮り直しや保存し直しは全画素が少しずつずれるので、
    /// 動かせないと「44% が違う」で終わる（CLI の --tolerance と同じ規則）。
    private let tolerance = NSSlider(value: 0, minValue: 0, maxValue: 64, target: nil, action: nil)
    private let toleranceLabel = NSTextField(labelWithString: "")
    /// 要約と一覧が変わったことを窓へ知らせる（しきい値を動かしたとき）。
    var onChange: (() -> Void)?
    /// 起動引数 `--tolerance=N` の値。あれば設定より優先。
    static var toleranceOverride: Int?

    init(a: DecodedImage, b: DecodedImage) {
        self.a = a
        self.b = b
        super.init()

        canvas.imageA = Self.cgImage(a)
        canvas.imageB = Self.cgImage(b)
        canvas.imageSize = NSSize(width: max(a.size.width, b.size.width), height: max(a.size.height, b.size.height))
        canvas.blend = 0.5
        canvas.showMask = Settings.imageHighlight
        canvas.mode = Settings.imageMode

        buildLayout()
        canvas.background = Settings.background
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.canvas.background = Settings.background }
        }
        let t = min(Self.toleranceOverride ?? Settings.imageTolerance, Int(tolerance.maxValue))
        tolerance.doubleValue = Double(t)
        recompare(tolerance: t)
    }

    /// 判定をやり直す（しきい値が変わったとき）。数・印・塊はすべて公開コアが出す。
    private func recompare(tolerance t: Int) {
        comparison = comparePixels(a: a.pixels, sizeA: a.size, b: b.pixels, sizeB: b.size,
                                   bytesPerPixel: a.bytesPerPixel, tolerance: t)
        let mask = differingPixels(a: a.pixels, sizeA: a.size, b: b.pixels, sizeB: b.size,
                                   bytesPerPixel: a.bytesPerPixel, tolerance: t)
        regions = mask.map { differenceRegions(mask: $0, width: a.size.width, height: a.size.height) } ?? []
        canvas.mask = mask.flatMap { Self.maskImage($0, size: a.size) }
        canvas.regions = regions.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        currentSpot = nil
        toleranceLabel.stringValue = t == 0 ? S.toleranceExact : "±\(t)"
    }

    // MARK: - DiffPane

    var summary: String {
        let t = Int(tolerance.doubleValue)
        let base: String
        switch comparison {
        case .identical:
            base = S.identical
        case .sizeMismatch(let a, let b):
            base = S.imageSizes(a, b)
        case .differ(let d):
            base = S.imageSummary(changed: d.changed, total: d.total, percent: d.displayPercent,
                                  regions: regions.count, maxGap: d.maxGap)
        }
        var parts = [base]
        // 緩めて比べたなら、そう言う（CLI と同じ約束）。
        if t > 0 { parts.append(S.comparedWith(t)) }
        // 全体が同じ向きにずれているなら、そう言う。「44% が違う」写真が、実は全画素が +20
        // 明るいだけだった ── 数だけでは圧縮のノイズとも細工とも区別がつかない。
        if case .differ = comparison, let tone, abs(tone.overall) >= 2 {
            parts.append(S.toneShift(tone))
        }
        return parts.joined(separator: "  ·  ")
    }

    var spotTitles: [String] {
        regions.map { S.regionTitle($0) }
    }

    func reveal(spot index: Int) {
        guard regions.indices.contains(index) else { return }
        currentSpot = index
        centre(on: regions[index].center)
    }

    func revealNextSpot() -> Int? {
        let next = currentSpot.map { $0 + 1 } ?? 0
        guard next < regions.count else { return nil }
        reveal(spot: next)
        return next
    }

    func revealPreviousSpot() -> Int? {
        guard let cur = currentSpot, cur > 0 else { return nil }
        reveal(spot: cur - 1)
        return cur - 1
    }

    private func centre(on p: Point) {
        // 100% に寄せてから、その画素を真ん中に。
        centering = true
        if scrollView.magnification < 1 { setZoom(1) }
        // contentView の bounds は倍率込みの文書座標なので、そのまま使える。
        let visible = scrollView.contentView.bounds.size
        // 並べる見方では B 側（右）の同じ点を真ん中に ── 印は B の上に出るので。
        let px = canvas.mode == .sideBySide ? CGFloat(p.x) + canvas.imageSize.width + ImageCanvas.gap : CGFloat(p.x)
        // キャンバスは上下反転（isFlipped）で描いているので、y は上からの距離のまま。
        let x = px - visible.width / 2
        let y = CGFloat(p.y) - visible.height / 2
        scrollView.contentView.scroll(to: NSPoint(x: max(0, x), y: max(0, y)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        centering = false
    }

    // MARK: - 操作

    @objc private func blendChanged(_ sender: NSSlider) {
        canvas.blend = CGFloat(sender.doubleValue)
    }

    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        let mode: ImageCanvas.Mode
        switch sender.selectedSegment {
        case 0:  mode = .sideBySide
        case 1:  mode = .onion
        default: mode = .swipe
        }
        let m = scrollView.magnification
        canvas.mode = mode
        // 透かすと拭くだけがスライダーを使う。並べるには無い。
        let usesSlider = mode == .onion || mode == .swipe
        for v in [sliderLabelA, blend, sliderLabelB] { v.isHidden = !usesSlider }
        setZoom(m)
    }

    @objc private func toleranceChanged(_ sender: NSSlider) {
        recompare(tolerance: Int(sender.doubleValue.rounded()))
        onChange?()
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

    /// 手でスクロール・拡大したら「最初の違いにいる」状態を解く（次で戻れるように）。
    private func watchManualScroll() {
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView, queue: .main) { [weak self] _ in
            guard let self, !self.centering else { return }
            self.currentSpot = nil
        }
    }
    private var centering = false

    // MARK: - 組み立て

    private func buildLayout() {
        blend.target = self
        blend.action = #selector(blendChanged(_:))
        blend.isContinuous = true
        blend.widthAnchor.constraint(equalToConstant: 180).isActive = true
        showMask.target = self
        showMask.action = #selector(maskToggled(_:))
        showMask.state = Settings.imageHighlight ? .on : .off

        modes.target = self
        modes.action = #selector(modeChanged(_:))
        switch Settings.imageMode { case .sideBySide: modes.selectedSegment = 0; case .onion: modes.selectedSegment = 1; case .swipe: modes.selectedSegment = 2 }
        modes.controlSize = .small
        let labelA = sliderLabelA
        let labelB = sliderLabelB
        for l in [labelA, labelB] { l.font = .systemFont(ofSize: 11, weight: .semibold); l.textColor = .secondaryLabelColor }
        for v in [labelA, blend, labelB] { v.isHidden = Settings.imageMode == .sideBySide }   // 並べるにはスライダーは無い
        let fit = NSButton(title: S.zoomFit, target: self, action: #selector(zoomFit(_:)))
        let actual = NSButton(title: "100%", target: self, action: #selector(zoomActual(_:)))
        for b in [fit, actual] { b.bezelStyle = .accessoryBarAction; b.controlSize = .small }
        zoomLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        zoomLabel.textColor = .secondaryLabelColor

        tolerance.target = self
        tolerance.action = #selector(toleranceChanged(_:))
        tolerance.isContinuous = false   // 離したときだけ判定し直す（1,600 万画素で毎回は重い）
        tolerance.widthAnchor.constraint(equalToConstant: 120).isActive = true
        let tolTitle = NSTextField(labelWithString: S.toleranceTitle)
        tolTitle.font = .systemFont(ofSize: 11); tolTitle.textColor = .secondaryLabelColor
        toleranceLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        toleranceLabel.textColor = .secondaryLabelColor

        let bar = NSStackView(views: [modes, NSBox.spacer(16), labelA, blend, labelB, NSBox.spacer(16), showMask,
                                      NSBox.spacer(16), tolTitle, tolerance, toleranceLabel,
                                      NSBox.spacer(24), fit, actual, zoomLabel])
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
        watchManualScroll()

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

/// 描く場所。見方（並べる／透かす／拭く）で描き分ける。倍率が上がったら画素をぼかさない。
///
/// 「違いだけ」（A を薄くして印だけ）は一度入れて外した。印のチェックと情報が同じで、
/// 見方が増えたように見えて答えは増えていなかった。Kaleidoscope の Difference が意味を
/// 持つのは差の**大きさ**を明るさで出すからで、それは判定側に画素ごとの差を出させる
/// ヒートマップの話（CONCEPT の有償の欄）。欲しくなったらそちらで。
final class ImageCanvas: NSView {
    enum Mode { case sideBySide, onion, swipe }

    /// 並べるときの A と B の隙間。
    static let gap: CGFloat = 12

    var imageA: CGImage?
    var imageB: CGImage?
    var mask: CGImage?
    /// 違いの塊の外接矩形（画像座標）。印の上に枠として描く ── 細い線の違いは印だけだと見落とす。
    var regions: [CGRect] = [] { didSet { needsDisplay = true } }
    /// 1 枚ぶんの大きさ（2 枚の大きいほう）。
    var imageSize = NSSize.zero { didSet { relayout() } }
    var mode: Mode = .sideBySide { didSet { relayout() } }
    /// 透かすときは B の濃さ、拭くときは境目の位置（0 = 全部 A、1 = 全部 B）。
    var blend: CGFloat = 0.5 { didSet { needsDisplay = true } }
    var showMask = true { didSet { needsDisplay = true } }
    var background: NSColor? { didSet { needsDisplay = true } }

    /// 描く領域の大きさ。並べるときだけ 2 枚ぶん。
    var canvasSize: NSSize {
        mode == .sideBySide
            ? NSSize(width: imageSize.width * 2 + Self.gap, height: imageSize.height)
            : imageSize
    }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { canvasSize }

    private func relayout() {
        frame = NSRect(origin: .zero, size: canvasSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // 透明の下地は市松。透明な画像でも「何も無い」と「白」が見分けられる。
        // 設定で色が指定されていれば、その一色。
        if let bg = background {
            bg.setFill(); dirtyRect.fill()
        } else {
            drawCheckerboard(ctx, dirtyRect)
        }
        ctx.interpolationQuality = .none
        // 上下を CG の向きに合わせる（isFlipped なので）。
        ctx.saveGState()
        ctx.translateBy(x: 0, y: canvasSize.height)
        ctx.scaleBy(x: 1, y: -1)

        switch mode {
        case .sideBySide:
            draw(imageA, at: 0, alpha: 1, in: ctx)
            let bx = imageSize.width + Self.gap
            draw(imageB, at: bx, alpha: 1, in: ctx)
            if showMask { draw(mask, at: bx, alpha: 1, in: ctx); drawRegions(at: bx, in: ctx) }

        case .onion:
            // A は不透明のまま、B だけ透かす。両方を薄くすると下地の市松が透けて、
            // 「半透明の絵」ではなく「薄い絵」に見えてしまう。
            draw(imageA, at: 0, alpha: 1, in: ctx)
            draw(imageB, at: 0, alpha: blend, in: ctx)
            if showMask { draw(mask, at: 0, alpha: 1, in: ctx); drawRegions(at: 0, in: ctx) }

        case .swipe:
            // 境目の左が B、右が A（スライダーを右へ動かすほど B が広がる）。
            draw(imageA, at: 0, alpha: 1, in: ctx)
            let split = imageSize.width * blend
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: 0, width: split, height: canvasSize.height))
            draw(imageB, at: 0, alpha: 1, in: ctx)
            ctx.restoreGState()
            if showMask { draw(mask, at: 0, alpha: 1, in: ctx); drawRegions(at: 0, in: ctx) }
            // 境目の線
            ctx.setStrokeColor(NSColor.controlAccentColor.cgColor)
            ctx.setLineWidth(1.5)
            ctx.move(to: CGPoint(x: split, y: 0))
            ctx.addLine(to: CGPoint(x: split, y: canvasSize.height))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// 塊の枠。倍率で線が太らないよう、1 画面ピクセルぶんの太さに戻す。
    private func drawRegions(at x: CGFloat, in ctx: CGContext) {
        guard !regions.isEmpty else { return }
        ctx.setAlpha(1)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.96, green: 0.71, blue: 0.16, alpha: 0.95).cgColor)
        let scale = (window?.backingScaleFactor ?? 1) * (enclosingScrollView?.magnification ?? 1)
        ctx.setLineWidth(1.5 / scale)
        for r in regions {
            // 反転済みの座標系: 上辺は canvasSize.height - y。少し外側に膨らませる。
            let pad = 2 / scale
            let rect = CGRect(x: x + r.minX - pad, y: canvasSize.height - r.maxY - pad,
                              width: r.width + pad * 2, height: r.height + pad * 2)
            ctx.stroke(rect)
        }
    }

    /// 左上そろえで描く。CG は左下原点なので、上辺を canvasSize.height に合わせる。
    private func draw(_ image: CGImage?, at x: CGFloat, alpha: CGFloat, in ctx: CGContext) {
        guard let image else { return }
        ctx.setAlpha(alpha)
        ctx.draw(image, in: CGRect(x: x, y: canvasSize.height - CGFloat(image.height),
                                   width: CGFloat(image.width), height: CGFloat(image.height)))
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
