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
    /// ずらし。右（B）を左（A）の座標でどこに置くか。(0, 0) が左上そろえ。
    private var offset = Point(x: 0, y: 0)
    private let offsetLabel = NSTextField(labelWithString: "")
    private let resetOffset = NSButton(title: S.offsetReset, target: nil, action: nil)
    private let autoAlignButton = NSButton(title: S.autoAlign, target: nil, action: nil)
    /// 位置合わせを探している間の仕事（二重に走らせない）。
    private var autoAlignTask: Task<Void, Never>?

    init(a: DecodedImage, b: DecodedImage) {
        self.a = a
        self.b = b
        super.init()

        canvas.imageA = Self.cgImage(a)
        canvas.imageB = Self.cgImage(b)
        canvas.sizeA = NSSize(width: a.size.width, height: a.size.height)
        canvas.sizeB = NSSize(width: b.size.width, height: b.size.height)
        canvas.blend = 0.5
        // 重ねる身振り：並べる状態で右を左の上へ落とすと透かしに、落とした位置がずらしになる。
        // 透かしの中で右をつかんで動かすとずらしが変わる。矢印キーで 1 px。
        canvas.onOffsetChanged = { [weak self] p, live in
            guard let self else { return }
            self.offset = p
            if !live { self.recompare(tolerance: Int(self.tolerance.doubleValue.rounded())); self.onChange?() }
            self.updateOffsetLabel()
        }
        canvas.onStacked = { [weak self] in
            guard let self else { return }
            self.modes.selectedSegment = 1
            self.modeChanged(self.modes)
        }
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
        if CaptureMode.autoAlignOnLaunch { _ = alignAutomatically() }
    }

    /// 判定をやり直す（しきい値が変わったとき）。数・印・塊はすべて公開コアが出す。
    private func recompare(tolerance t: Int) {
        // ずらしが無く寸法も同じなら従来どおり。ずらしがある（か寸法が違う）なら、重なる範囲だけ。
        let shifted = offset != Point(x: 0, y: 0) || a.size != b.size
        let mask: [UInt8]?
        if shifted {
            comparison = comparePixels(a: a.pixels, sizeA: a.size, b: b.pixels, sizeB: b.size,
                                       bytesPerPixel: a.bytesPerPixel, offset: offset, tolerance: t)
            mask = differingPixels(a: a.pixels, sizeA: a.size, b: b.pixels, sizeB: b.size,
                                   bytesPerPixel: a.bytesPerPixel, offset: offset, tolerance: t)
        } else {
            comparison = comparePixels(a: a.pixels, sizeA: a.size, b: b.pixels, sizeB: b.size,
                                       bytesPerPixel: a.bytesPerPixel, tolerance: t)
            mask = differingPixels(a: a.pixels, sizeA: a.size, b: b.pixels, sizeB: b.size,
                                   bytesPerPixel: a.bytesPerPixel, tolerance: t)
        }
        regions = mask.map { differenceRegions(mask: $0, width: a.size.width, height: a.size.height) } ?? []
        canvas.mask = mask.flatMap { Self.maskImage($0, size: a.size) }
        canvas.regions = regions.map { CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height) }
        currentSpot = nil
        toleranceLabel.stringValue = t == 0 ? S.toleranceExact : "±\(t)"
    }

    private func updateOffsetLabel() {
        let shifted = offset != Point(x: 0, y: 0)
        offsetLabel.stringValue = shifted ? S.offsetLabel(offset.x, offset.y) : ""
        resetOffset.isHidden = !shifted
    }

    @objc private func resetOffsetClicked(_ sender: Any?) {
        canvas.setOffset(Point(x: 0, y: 0))
    }

    /// 位置合わせの探索は、全画素を走査する（Retina の画面写真なら、数秒かかりうる）。裏で動かし、その間、ボタンを押せなくする。
    @objc private func autoAlignClicked(_ sender: Any?) {
        guard autoAlignTask == nil else { return }
        autoAlignButton.isEnabled = false
        let (pixelsA, sizeA, pixelsB, sizeB, bpp) = (a.pixels, a.size, b.pixels, b.size, a.bytesPerPixel)
        autoAlignTask = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) {
                estimateImageOffset(a: pixelsA, sizeA: sizeA, b: pixelsB, sizeB: sizeB, bytesPerPixel: bpp)
            }.value
            guard let self else { return }
            self.autoAlignTask = nil
            self.autoAlignButton.isEnabled = true
            guard self.apply(alignedOffset: found) else {
                let alert = NSAlert()
                alert.messageText = S.autoAlign
                alert.informativeText = S.autoAlignFailed
                alert.alertStyle = .informational
                alert.runModal()
                return
            }
        }
    }

    /// 起動引数での位置合わせ（撮影用）。画面を出す前に済ませたいので、その場で（同期で）探す。
    @discardableResult
    private func alignAutomatically() -> Bool {
        apply(alignedOffset: estimateImageOffset(
            a: a.pixels, sizeA: a.size, b: b.pixels, sizeB: b.size, bytesPerPixel: a.bytesPerPixel
        ))
    }

    /// 見つかったずらしを反映する。見つからなかったら（nil）、何も変えず false。
    private func apply(alignedOffset: Point?) -> Bool {
        guard let alignedOffset else { return false }
        if canvas.mode == .sideBySide {
            modes.selectedSegment = 1
            modeChanged(modes)
        }
        canvas.setOffset(alignedOffset)
        return true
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
        // ずらして比べたなら、そう言う。重なった範囲の画素数も（それしか比べていない）。
        if offset != Point(x: 0, y: 0) || a.size != b.size {
            if case .differ(let d) = comparison { parts.append(S.comparedShifted(offset.x, offset.y, overlap: d.total)) }
            else { parts.append(S.comparedShifted(offset.x, offset.y, overlap: nil)) }
        }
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

    /// 外から「この画素を真ん中に」（PDF のペインが mm から換算した点を渡す）。
    func reveal(point p: Point) {
        currentSpot = nil
        centre(on: p)
    }

    private func centre(on p: Point) {
        // 100% に寄せてから、その画素を真ん中に。
        centering = true
        if scrollView.magnification < 1 { setZoom(1) }
        // contentView の bounds は倍率込みの文書座標なので、そのまま使える。
        let visible = scrollView.contentView.bounds.size
        // 並べる見方では B 側（右）の同じ点を真ん中に ── 印は B の上に出るので。
        // 重ねる見方では A の座標をキャンバスの座標へ（ずらしが負なら原点が動いている）。
        let px = canvas.mode == .sideBySide ? CGFloat(p.x) + canvas.sizeA.width + ImageCanvas.gap : CGFloat(p.x) + canvas.originShift.x
        // キャンバスは上下反転（isFlipped）で描いているので、y は上からの距離のまま。
        let x = px - visible.width / 2
        let y = CGFloat(p.y) + (canvas.mode == .sideBySide ? 0 : canvas.originShift.y) - visible.height / 2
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
        // 並べるに戻したら、ずらしも戻す。並べる見方にずらしは無く、残しておくと次に重ねたとき
        // 前の位置に飛ぶ。
        if mode == .sideBySide, offset != Point(x: 0, y: 0) {
            canvas.setOffset(Point(x: 0, y: 0))
        }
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

        offsetLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        offsetLabel.textColor = .secondaryLabelColor
        resetOffset.target = self
        resetOffset.action = #selector(resetOffsetClicked(_:))
        resetOffset.bezelStyle = .accessoryBarAction
        resetOffset.controlSize = .small
        resetOffset.isHidden = true
        autoAlignButton.target = self
        autoAlignButton.action = #selector(autoAlignClicked(_:))
        autoAlignButton.bezelStyle = .accessoryBarAction
        autoAlignButton.controlSize = .small

        let bar = NSStackView(views: [modes, NSBox.spacer(16), labelA, blend, labelB, NSBox.spacer(16), showMask,
                                      NSBox.spacer(16), tolTitle, tolerance, toleranceLabel,
                                      NSBox.spacer(16), autoAlignButton, offsetLabel, resetOffset,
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
    /// 違いの塊の外接矩形（A の画像座標）。印の上に枠として描く ── 細い線の違いは印だけだと見落とす。
    var regions: [CGRect] = [] { didSet { needsDisplay = true } }
    var sizeA = NSSize.zero { didSet { relayout() } }
    var sizeB = NSSize.zero { didSet { relayout() } }
    /// 1 枚ぶんの大きさ（2 枚の大きいほう）。並べるときの 1 枠。
    var imageSize: NSSize { NSSize(width: max(sizeA.width, sizeB.width), height: max(sizeA.height, sizeB.height)) }
    var mode: Mode = .sideBySide { didSet { relayout() } }
    /// ずらし：B を A の座標でどこに置くか（重ねる見方だけ）。
    private(set) var offset = Point(x: 0, y: 0)
    /// ずらしが変わった。`live` はドラッグの途中（描くだけ）、false は確定（比べ直す）。
    var onOffsetChanged: ((Point, _ live: Bool) -> Void)?
    /// 並べる状態で右を左の上へ落とした（重ねる見方に切り替えてよい）。
    var onStacked: (() -> Void)?
    /// ずらしが負のとき、キャンバスの原点が A の左上からどれだけ動くか（A を描く位置）。
    var originShift: CGPoint {
        mode == .sideBySide ? .zero : CGPoint(x: CGFloat(max(0, -offset.x)), y: CGFloat(max(0, -offset.y)))
    }
    /// ドラッグの状態。並べる見方では、つかんだ側（左か右か）と、つかんだ点（その絵の中の座標）、
    /// いまの位置（半透明の写しを描く）。重ねる見方では、始点とそのときのずらし。
    private enum Drag {
        case stacking(grabbedLeft: Bool, grab: NSPoint, now: NSPoint)
        case shifting(start: NSPoint, offsetAtStart: Point)
    }
    private var drag: Drag?

    func setOffset(_ p: Point) {
        offset = clamped(p)
        relayout()
        onOffsetChanged?(offset, false)
    }

    /// 重なりが無くなるほどは動かさない。少なくとも 1 px は重なる範囲に留める ──
    /// 置き去りになると「違いはありません」（比べた画素が無い）と出て、壊れて見える。
    private func clamped(_ p: Point) -> Point {
        let minX = -Int(sizeB.width) + 1, maxX = Int(sizeA.width) - 1
        let minY = -Int(sizeB.height) + 1, maxY = Int(sizeA.height) - 1
        return Point(x: min(max(p.x, minX), maxX), y: min(max(p.y, minY), maxY))
    }
    /// 透かすときは B の濃さ、拭くときは境目の位置（0 = 全部 A、1 = 全部 B）。
    var blend: CGFloat = 0.5 { didSet { needsDisplay = true } }
    var showMask = true { didSet { needsDisplay = true } }
    var background: NSColor? { didSet { needsDisplay = true } }

    /// 描く領域の大きさ。並べるときだけ 2 枚ぶん。重ねるときは、ずらした B まで含む大きさ。
    var canvasSize: NSSize {
        if mode == .sideBySide {
            return NSSize(width: imageSize.width * 2 + Self.gap, height: imageSize.height)
        }
        let o = originShift
        return NSSize(width: max(sizeA.width, sizeB.width + CGFloat(offset.x)) + o.x,
                      height: max(sizeA.height, sizeB.height + CGFloat(offset.y)) + o.y)
    }
    /// 重ねる見方での B の左上（キャンバス座標、上からの距離）。
    private var bOrigin: CGPoint {
        CGPoint(x: CGFloat(offset.x) + originShift.x, y: CGFloat(offset.y) + originShift.y)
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

        let o = originShift
        switch mode {
        case .sideBySide:
            draw(imageA, at: .zero, alpha: 1, in: ctx)
            let bx = CGPoint(x: imageSize.width + Self.gap, y: 0)
            draw(imageB, at: bx, alpha: 1, in: ctx)
            if showMask { draw(mask, at: bx, alpha: 1, in: ctx); drawRegions(at: bx, in: ctx) }
            // つかんで運んでいる最中は、その絵の半透明の写しがマウスに付いてくる。
            if case .stacking(let left, let grab, let now) = drag {
                draw(left ? imageA : imageB, at: CGPoint(x: now.x - grab.x, y: now.y - grab.y), alpha: 0.5, in: ctx)
            }

        case .onion:
            // A は不透明のまま、B だけ透かす。両方を薄くすると下地の市松が透けて、
            // 「半透明の絵」ではなく「薄い絵」に見えてしまう。
            draw(imageA, at: o, alpha: 1, in: ctx)
            draw(imageB, at: bOrigin, alpha: blend, in: ctx)
            if showMask { draw(mask, at: o, alpha: 1, in: ctx); drawRegions(at: o, in: ctx) }

        case .swipe:
            // 境目の左が B、右が A（スライダーを右へ動かすほど B が広がる）。
            draw(imageA, at: o, alpha: 1, in: ctx)
            let split = canvasSize.width * blend
            ctx.saveGState()
            ctx.clip(to: CGRect(x: 0, y: 0, width: split, height: canvasSize.height))
            draw(imageB, at: bOrigin, alpha: 1, in: ctx)
            ctx.restoreGState()
            if showMask { draw(mask, at: o, alpha: 1, in: ctx); drawRegions(at: o, in: ctx) }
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
    private func drawRegions(at p: CGPoint, in ctx: CGContext) {
        guard !regions.isEmpty else { return }
        ctx.setAlpha(1)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.96, green: 0.71, blue: 0.16, alpha: 0.95).cgColor)
        let scale = (window?.backingScaleFactor ?? 1) * (enclosingScrollView?.magnification ?? 1)
        ctx.setLineWidth(1.5 / scale)
        for r in regions {
            // 反転済みの座標系: 上辺は canvasSize.height - y。少し外側に膨らませる。
            let pad = 2 / scale
            let rect = CGRect(x: p.x + r.minX - pad, y: canvasSize.height - p.y - r.maxY - pad,
                              width: r.width + pad * 2, height: r.height + pad * 2)
            ctx.stroke(rect)
        }
    }

    /// 左上を `p`（上からの距離）に置いて描く。CG は左下原点なので、上辺を canvasSize.height から測る。
    private func draw(_ image: CGImage?, at p: CGPoint, alpha: CGFloat, in ctx: CGContext) {
        guard let image else { return }
        ctx.setAlpha(alpha)
        ctx.draw(image, in: CGRect(x: p.x, y: canvasSize.height - p.y - CGFloat(image.height),
                                   width: CGFloat(image.width), height: CGFloat(image.height)))
    }

    // MARK: - 重ねる身振り

    override var acceptsFirstResponder: Bool { true }

    /// 並べる見方での左右の枠。
    private var frameA: NSRect { NSRect(x: 0, y: 0, width: sizeA.width, height: sizeA.height) }
    private var frameB: NSRect { NSRect(x: imageSize.width + Self.gap, y: 0, width: sizeB.width, height: sizeB.height) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        if mode == .sideBySide {
            // どちらの絵をつかんでもよい。もう片方の上へ運べば重なる。
            if frameA.contains(p) { drag = .stacking(grabbedLeft: true, grab: p, now: p) }
            else if frameB.contains(p) { drag = .stacking(grabbedLeft: false, grab: NSPoint(x: p.x - frameB.minX, y: p.y), now: p) }
            else { drag = nil }
        } else if mode == .onion {
            // 透かす見方では B（上に透けている方）をつかんで動かす。
            // 拭く見方では動かさない ── 境目を動かすつもりのドラッグで B が飛んでいく
            // （倍率 29% で 500 px 引くと 1,700 px ずれる。実際にそうなった）。
            drag = NSRect(origin: bOrigin, size: sizeB).contains(p) ? .shifting(start: p, offsetAtStart: offset) : nil
        } else {
            drag = nil
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let d = drag else { return }
        let p = convert(event.locationInWindow, from: nil)
        switch d {
        case .stacking(let left, let grab, _):
            // 相手の枠に入るまでは、写しがマウスに付いてくるだけ。
            let target = left ? frameB : frameA
            guard target.contains(p) else { drag = .stacking(grabbedLeft: left, grab: grab, now: p); needsDisplay = true; return }
            // 入ったら重ねる見方へ。ずらしは「B を A の座標でどこに置くか」なので、
            //   右を左へ: 落とした点 − つかんだ点（B の中）
            //   左を右へ: つかんだ点（A の中）− 落とした点（B の中）
            let newOffset: Point
            if left {
                let inB = NSPoint(x: p.x - frameB.minX, y: p.y)
                newOffset = Point(x: Int((grab.x - inB.x).rounded()), y: Int((grab.y - inB.y).rounded()))
            } else {
                newOffset = Point(x: Int((p.x - grab.x).rounded()), y: Int((p.y - grab.y).rounded()))
            }
            offset = clamped(newOffset)
            onStacked?()
            // 重ねた後もそのまま動かせる。始点はいまの点、ただし枠が変わるので座標を取り直す。
            drag = .shifting(start: convert(event.locationInWindow, from: nil), offsetAtStart: offset)
            relayout()
            onOffsetChanged?(offset, true)
        case .shifting(let start, let at):
            let dx = Int((p.x - start.x).rounded()), dy = Int((p.y - start.y).rounded())
            offset = clamped(Point(x: at.x + dx, y: at.y + dy))
            relayout()
            onOffsetChanged?(offset, true)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let d = drag else { return }
        drag = nil
        switch d {
        case .stacking:
            needsDisplay = true   // 相手の枠まで来なかった：写しを消すだけ
        case .shifting:
            onOffsetChanged?(offset, false)
        }
    }

    /// 矢印キーで 1 px、Shift で 10 px。重ねる見方のときだけ。
    override func keyDown(with event: NSEvent) {
        guard mode != .sideBySide, let key = event.charactersIgnoringModifiers?.unicodeScalars.first?.value else {
            super.keyDown(with: event); return
        }
        let step = event.modifierFlags.contains(.shift) ? 10 : 1
        var x = offset.x, y = offset.y
        switch key {
        case 0xF700: y -= step   // ↑
        case 0xF701: y += step   // ↓
        case 0xF702: x -= step   // ←
        case 0xF703: x += step   // →
        default: super.keyDown(with: event); return
        }
        setOffset(Point(x: x, y: y))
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
