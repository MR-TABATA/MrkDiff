import AppKit
import PDFKit
import MrDiffCore

/// PDF。**ページごとに描いて重ね、違うページと紙の上の場所（mm）を並べる。**
///
/// 判定は公開コア（`comparePDFs` ＝ 72 dpi で描いて画素比較、塊は mm）。ここは 1 ページを
/// 見せるときだけ高い dpi で描き直して `ImagePane` に渡す ── 描き手は同じなので、判定と
/// 見た目が食い違わない。文字（`PDFText`）があれば「文字」に切り替えて段落の行 diff を出す。
/// 見た目が違って文字が同じ（フォントの差し替え）と、文言が変わったのは、校正では別の事件。
@MainActor
final class PDFPane: NSObject, DiffPane {

    private let root = NSStackView()
    private let bar = NSStackView()
    private let host = NSView()
    private let pagePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let prevPage = NSButton(title: "‹", target: nil, action: nil)
    private let nextPage = NSButton(title: "›", target: nil, action: nil)
    private let modes = NSSegmentedControl(labels: [S.pdfModeVisual, S.pdfModeText], trackingMode: .selectOne, target: nil, action: nil)
    private let note = NSTextField(labelWithString: "")
    var view: NSView { root }

    private let docA: PDFDocument
    private let docB: PDFDocument
    private let comparison: PDFComparison
    private let textDiff: TextDiff?
    /// 見せるときの解像度。判定は 72 dpi、見せるのは Retina で粗くならない程度に。
    private let displayDPI = 144

    /// 右の一覧の 1 行。ページと、そのページの中の塊（無ければ紙の大きさ違い・片側だけ）。
    private struct Spot { let page: Int; let region: PDFRegion? }
    private var spotList: [Spot] = []
    private var currentSpot: Int?
    private var currentPage = 0
    private var imagePanes: [Int: ImagePane] = [:]
    private var textTable: TextTable?
    private var shownView: NSView?
    /// 要約・一覧が変わったことを窓へ（ページの ImagePane のしきい値が動いたとき）。
    var onChange: (() -> Void)?

    init(a: Data, b: Data, comparison: PDFComparison, textDiff: TextDiff?) throws {
        guard let da = PDFDocument(data: a), let db = PDFDocument(data: b) else { throw PDFLoadError.notAPDF }
        docA = da; docB = db
        self.comparison = comparison
        self.textDiff = textDiff
        super.init()
        buildSpots()
        buildLayout()
        showPage(spotList.first?.page ?? 0)
    }

    private func buildSpots() {
        for (i, p) in comparison.pages.enumerated() {
            switch p {
            case .identical: break
            case .sizeMismatch: spotList.append(Spot(page: i, region: nil))
            case .differ(let d):
                if d.regions.isEmpty { spotList.append(Spot(page: i, region: nil)) }
                for r in d.regions { spotList.append(Spot(page: i, region: r)) }
            }
        }
        // 余ったページ（片側だけ）。開けるのは共通のページまでなので、一覧に出すだけ。
        let common = comparison.pages.count
        for i in common..<max(comparison.pagesA, comparison.pagesB) { spotList.append(Spot(page: i, region: nil)) }
    }

    // MARK: - DiffPane

    var summary: String {
        var parts: [String] = []
        if comparison.pagesA != comparison.pagesB { parts.append(S.pdfPageCount(comparison.pagesA, comparison.pagesB)) }
        let diffPages = comparison.differingPages
        if comparison.isIdentical { parts.append(S.identical) }
        else if diffPages.isEmpty { parts.append(S.pdfCommonSame(comparison.pages.count)) }
        else { parts.append(S.pdfSummary(differing: diffPages.count, of: comparison.pages.count)) }
        if let td = textDiff {
            parts.append(td.isIdentical ? S.pdfTextSame : S.pdfTextDiffers(td.changed + td.added + td.removed))
        } else {
            parts.append(S.pdfNoText)
        }
        return parts.joined(separator: "  ·  ")
    }

    var spotTitles: [String] {
        spotList.map { s in
            let page = "p.\(s.page + 1)"
            if s.page >= comparison.pages.count {
                return "\(page)  \(comparison.pagesA > comparison.pagesB ? S.onlyA : S.onlyB)"
            }
            if let r = s.region { return "\(page)  \(S.pdfRegion(r))" }
            if case .sizeMismatch(let a, let b) = comparison.pages[s.page] { return "\(page)  \(S.pdfPageSize(a, b))" }
            return page
        }
    }

    func reveal(spot index: Int) {
        guard spotList.indices.contains(index) else { return }
        currentSpot = index
        let s = spotList[index]
        guard s.page < comparison.pages.count else { return }   // 片側だけのページは開けない
        modes.selectedSegment = 0
        showPage(s.page)
        if let r = s.region, let pane = imagePanes[s.page] {
            let px = Double(displayDPI) / 25.4
            pane.reveal(point: Point(x: Int((r.left + r.width / 2) * px), y: Int((r.top + r.height / 2) * px)))
        }
    }

    func revealNextSpot() -> Int? {
        let next = currentSpot.map { $0 + 1 } ?? 0
        guard next < spotList.count else { return nil }
        reveal(spot: next)
        return next
    }

    func revealPreviousSpot() -> Int? {
        guard let cur = currentSpot, cur > 0 else { return nil }
        reveal(spot: cur - 1)
        return cur - 1
    }

    // MARK: - ページ

    private func showPage(_ i: Int) {
        let common = comparison.pages.count
        guard common > 0 else { return }
        currentPage = min(max(0, i), common - 1)
        pagePopup.selectItem(at: currentPage)
        prevPage.isEnabled = currentPage > 0
        nextPage.isEnabled = currentPage < common - 1
        if modes.selectedSegment == 1 { showText(); return }
        let pane: ImagePane
        if let cached = imagePanes[currentPage] {
            pane = cached
        } else {
            guard let pa = docA.page(at: currentPage), let pb = docB.page(at: currentPage),
                  let ia = try? renderPDFPage(pa, dpi: displayDPI), let ib = try? renderPDFPage(pb, dpi: displayDPI)
            else { return }
            pane = ImagePane(a: ia, b: ib)
            pane.onChange = { [weak self] in self?.onChange?() }
            imagePanes[currentPage] = pane
        }
        swap(to: pane.view)
        note.stringValue = S.pdfRenderedAt(displayDPI)
    }

    private func showText() {
        guard let td = textDiff else { return }
        if textTable == nil { textTable = TextTable(rows: TextRows(diff: td)) }
        swap(to: textTable!.view)
        note.stringValue = S.pdfTextNote
    }

    private func swap(to v: NSView) {
        guard shownView !== v else { return }
        shownView?.removeFromSuperview()
        shownView = v
        host.addSubview(v)
        v.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            v.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            v.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            v.topAnchor.constraint(equalTo: host.topAnchor),
            v.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
    }

    @objc private func pageChosen(_ sender: NSPopUpButton) { showPage(sender.indexOfSelectedItem) }
    @objc private func goPrev(_ sender: Any?) { showPage(currentPage - 1) }
    @objc private func goNext(_ sender: Any?) { showPage(currentPage + 1) }
    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        if sender.selectedSegment == 1 { showText() } else { showPage(currentPage) }
    }

    // MARK: - 組み立て

    private func buildLayout() {
        for i in 0..<comparison.pages.count {
            var title = "p.\(i + 1)"
            switch comparison.pages[i] {
            case .identical: break
            case .sizeMismatch: title += "  ◆"
            case .differ(let d): title += "  ● \(d.regions.count)"
            }
            pagePopup.addItem(withTitle: title)
        }
        pagePopup.target = self; pagePopup.action = #selector(pageChosen(_:))
        prevPage.target = self; prevPage.action = #selector(goPrev(_:))
        nextPage.target = self; nextPage.action = #selector(goNext(_:))
        prevPage.bezelStyle = .texturedRounded; nextPage.bezelStyle = .texturedRounded
        modes.target = self; modes.action = #selector(modeChanged(_:))
        modes.selectedSegment = 0
        modes.setEnabled(textDiff != nil, forSegment: 1)
        note.textColor = .secondaryLabelColor
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        bar.orientation = .horizontal
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        bar.addArrangedSubview(prevPage)
        bar.addArrangedSubview(pagePopup)
        bar.addArrangedSubview(nextPage)
        bar.addArrangedSubview(modes)
        bar.addArrangedSubview(note)
        bar.addArrangedSubview(NSView())

        root.orientation = .vertical
        root.spacing = 0
        root.alignment = .leading
        root.addArrangedSubview(bar)
        root.addArrangedSubview(host)
        bar.translatesAutoresizingMaskIntoConstraints = false
        host.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bar.widthAnchor.constraint(equalTo: root.widthAnchor),
            host.widthAnchor.constraint(equalTo: root.widthAnchor),
        ])
    }
}
