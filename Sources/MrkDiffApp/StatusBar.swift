import AppKit

/// 最下部のステータスバー。左に要約、右に「違い 2 / 3 ▲▼」。一覧は、「2 / 3」を押すと開く。
@MainActor
final class StatusBar: NSView {
    static let height: CGFloat = 26

    private let info = NSTextField(labelWithString: "")
    private let dirty = NSTextField(labelWithString: "")
    private let counter = NSButton()
    private let up = NSButton()
    private let down = NSButton()
    /// 「2 / 3」を押したとき（一覧の出し入れ）。
    var onShowList: ((NSButton) -> Void)?

    init(summary: NSTextField, accessNote: NSTextField) {
        super.init(frame: .zero)
        wantsLayer = true
        summary.font = .systemFont(ofSize: 12)
        summary.lineBreakMode = .byTruncatingTail
        summary.setContentHuggingPriority(.defaultLow, for: .horizontal)
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        info.font = .systemFont(ofSize: 11)
        info.textColor = .tertiaryLabelColor
        info.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        accessNote.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)

        counter.bezelStyle = .inline
        counter.isBordered = false
        counter.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        counter.target = self
        counter.action = #selector(showList)
        counter.setAccessibilityLabel(S.t("違いの一覧", "List of differences"))
        for (b, symbol, tip, action) in [(up, "chevron.up", S.menuPrevSpot, #selector(MainWindowController.previousSpot(_:))),
                                         (down, "chevron.down", S.menuNextSpot, #selector(MainWindowController.nextSpot(_:)))] {
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
                .withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
            b.imagePosition = .imageOnly
            b.isBordered = false
            b.toolTip = tip
            b.target = nil          // 窓へ（レスポンダチェーン）。ツールバーの ▲▼ と同じ口。
            b.action = action
        }
        dirty.font = .systemFont(ofSize: 11, weight: .semibold)
        dirty.textColor = .systemOrange
        dirty.stringValue = "● " + S.t("未保存", "Unsaved")
        dirty.isHidden = true
        dirty.setContentCompressionResistancePriority(.required, for: .horizontal)
        let row = NSStackView(views: [summary, info, dirty, accessNote, counter, up, down])
        row.orientation = .horizontal
        row.spacing = 12
        row.edgeInsets = NSEdgeInsets(top: 0, left: 16, bottom: 0, right: 12)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.topAnchor.constraint(equalTo: topAnchor),
            row.bottomAnchor.constraint(equalTo: bottomAnchor),
            heightAnchor.constraint(equalToConstant: Self.height),
        ])
        setSpots(index: nil, count: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override var isFlipped: Bool { true }

    func setInfo(_ text: String) {
        info.stringValue = text
        info.isHidden = text.isEmpty
    }

    func setDirty(_ on: Bool) { dirty.isHidden = !on }

    /// 「違い 2 / 3」。選んでいなければ「違い 3 件」。無ければ押せない。
    func setSpots(index: Int?, count: Int) {
        counter.title = count == 0 ? S.t("違いなし", "No differences")
            : (index.map { S.t("違い \($0 + 1) / \(count)", "Change \($0 + 1) of \(count)") } ?? S.t("違い \(count) 件", "\(count) changes"))
        counter.isEnabled = count > 0
        up.isEnabled = count > 0
        down.isEnabled = count > 0
    }

    func applyColors(_ t: ColorTheme) {
        layer?.backgroundColor = (t.isSystem ? NSColor.clear : t.chromeBackground).cgColor
        info.textColor = t.isSystem ? .tertiaryLabelColor : t.chromeSecondaryText
        counter.contentTintColor = t.isSystem ? .labelColor : t.chromeText
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()   // 上の細い線
    }

    @objc private func showList() { onShowList?(counter) }

    // 試験用の読み口。
    var counterTitleForTesting: String { counter.title }
}

/// ファイルのパス。左右の名前の見出し。階層ごとに押せる（フォルダは開き、ファイルは Finder で選ぶ）。
/// ローカルのファイルでないとき（ssh 先・クリップボード・空）は、文字列をそのまま出す。
@MainActor
final class PathBarView: NSView {
    private let badge = NSTextField(labelWithString: "")
    private let crumbs = NSStackView()
    let fallback: NSTextField          // 階層に分けられないときの 1 行（既存のラベルを使う）
    private let sizeLabel = NSTextField(labelWithString: "")

    init(fallback: NSTextField) {
        self.fallback = fallback
        super.init(frame: .zero)
        badge.font = .systemFont(ofSize: 11, weight: .bold)
        badge.alignment = .center
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 4
        badge.setContentHuggingPriority(.required, for: .horizontal)
        crumbs.orientation = .horizontal
        crumbs.spacing = 2
        sizeLabel.font = .systemFont(ofSize: 11)
        sizeLabel.textColor = .tertiaryLabelColor
        sizeLabel.setContentHuggingPriority(.required, for: .horizontal)
        let row = NSStackView(views: [badge, crumbs, fallback, sizeLabel])
        row.orientation = .horizontal
        row.spacing = 6
        row.alignment = .centerY
        row.setClippingResistancePriority(.defaultLow, for: .horizontal)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 20),
        ])
        wantsLayer = true
        layer?.masksToBounds = true
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 20) }

    /// `url` が手元のファイルなら階層で、そうでなければ `text` を出す。`size` は、薄い字で添える。
    /// 見出しの文字の色（テーマの色）。`show` の前に、窓が決める。
    var chromeText: NSColor = .labelColor

    func show(badge text: String, color: NSColor, url: URL?, text fallbackText: String, size: String?) {
        badge.stringValue = " \(text) "
        badge.textColor = color
        badge.layer?.backgroundColor = color.withAlphaComponent(0.14).cgColor
        sizeLabel.stringValue = size ?? ""
        sizeLabel.isHidden = size == nil
        crumbs.arrangedSubviews.forEach { crumbs.removeArrangedSubview($0); $0.removeFromSuperview() }
        guard let url else {
            fallback.stringValue = fallbackText
            fallback.textColor = chromeText
            fallback.isHidden = false
            crumbs.isHidden = true
            return
        }
        fallback.isHidden = true
        crumbs.isHidden = false
        let items = StatusInfo.breadcrumb(for: url)
        for (i, item) in items.enumerated() {
            let last = i == items.count - 1
            let b = CrumbButton(title: item.title, url: item.url, isFile: last)
            b.font = .systemFont(ofSize: 12, weight: last ? .semibold : .regular)
            b.contentTintColor = last ? chromeText : chromeText.withAlphaComponent(0.65)
            crumbs.addArrangedSubview(b)
            if !last {
                let sep = NSTextField(labelWithString: "›")
                sep.font = .systemFont(ofSize: 12)
                sep.textColor = .tertiaryLabelColor
                crumbs.addArrangedSubview(sep)
            }
        }
    }

    // 試験用の読み口。
    var crumbTitlesForTesting: [String] { crumbs.arrangedSubviews.compactMap { ($0 as? CrumbButton)?.title } }
}

/// 階層 1 つぶんのボタン。
final class CrumbButton: NSButton {
    private let targetURL: URL
    private let isFile: Bool

    init(title: String, url: URL, isFile: Bool) {
        self.targetURL = url
        self.isFile = isFile
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        lineBreakMode = .byTruncatingTail
        toolTip = url.path
        target = self
        action = #selector(open)
        setContentCompressionResistancePriority(isFile ? .defaultHigh : .defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    @objc private func open() {
        if isFile { NSWorkspace.shared.activateFileViewerSelecting([targetURL]) }
        else { NSWorkspace.shared.open(targetURL) }
    }
}
