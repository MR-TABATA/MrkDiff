import AppKit

/// 履歴の 1 行。出どころ（git・記録・版）が違っても、同じ形で並べる。
struct HistoryItem {
    /// 同じ版を見分ける印（git ならハッシュ）。A / B の選択を覚えるのに使う。
    let id: String
    let badge: String          // 出どころの印（"git" など）
    let badgeColor: NSColor
    let title: String
    let detail: String         // 作者 · 日付 · 短いハッシュ
    let date: Date
    /// 版の中身。**重いので、押されたときだけ呼ぶ**（画面を出すときには呼ばない）。
    let load: @Sendable () -> Data?
}

/// A / B の選択の規則。同じ行をもう一度押すと外れ、別の行を押すと、その側だけ替わる（反対側は残る）。
enum HistoryPicks {
    static func toggled(current: String?, pressed id: String) -> String? { current == id ? nil : id }
}

/// 右サイドバー：選んだファイルの変更履歴。各行の A / B で、その版を左／右に置いて、もう片側の
/// 現在のファイルと比べる（保存済みのファイルは書き換えない。読み取り専用のプレビュー）。
@MainActor
final class HistoryPanel: NSView, NSTableViewDataSource, NSTableViewDelegate {

    static let minWidth: CGFloat = 250

    private let header = NSTextField(labelWithString: S.t("履歴", "History"))
    private let side = NSSegmentedControl(labels: [S.left, S.right], trackingMode: .selectOne, target: nil, action: nil)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let previewBar = NSStackView()
    private let previewLabel = NSTextField(labelWithString: "")
    private let tableView = NSTableView()
    private let scroll = NSScrollView()

    private(set) var items: [HistoryItem] = []
    /// A（左）と B（右）に選んでいる版。行の A / B に色をつける。
    private(set) var pickedA: String?
    private(set) var pickedB: String?

    func setPicked(a: String?, b: String?) {
        guard (a, b) != (pickedA, pickedB) else { return }
        pickedA = a; pickedB = b
        tableView.reloadData()
    }
    /// 履歴を出す対象のファイル（左 = true）。
    var forLeft: Bool { side.selectedSegment == 0 }
    var onSideChange: (() -> Void)?
    /// 行の A（= 左に置く）／B（= 右に置く）。
    var onPick: ((HistoryItem, Bool) -> Void)?
    var onExitPreview: (() -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        header.font = .systemFont(ofSize: 12, weight: .semibold)
        side.selectedSegment = 1
        side.segmentStyle = .rounded
        side.controlSize = .small
        side.target = self
        side.action = #selector(sideChanged)
        side.setToolTip(S.t("履歴を見るファイル", "File whose history is shown"), forSegment: 0)
        let top = NSStackView(views: [header, side])
        top.orientation = .horizontal
        top.distribution = .fill
        top.spacing = 8
        top.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)

        message.font = .systemFont(ofSize: 12)
        message.textColor = .secondaryLabelColor
        message.isHidden = true

        previewLabel.font = .systemFont(ofSize: 11)
        previewLabel.lineBreakMode = .byTruncatingTail
        let exit = NSButton(title: S.t("やめる", "Exit"), target: self, action: #selector(exitPreview))
        exit.bezelStyle = .inline
        exit.controlSize = .small
        previewBar.setViews([previewLabel, exit], in: .leading)
        previewBar.orientation = .horizontal
        previewBar.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 12)
        previewBar.wantsLayer = true
        previewBar.layer?.backgroundColor = NSColor.systemBlue.withAlphaComponent(0.14).cgColor
        previewBar.isHidden = true

        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("history"))
        tableView.addTableColumn(col)
        tableView.headerView = nil
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 58
        tableView.selectionHighlightStyle = .none
        tableView.backgroundColor = .clear
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let column = NSStackView(views: [top, previewBar, message, scroll])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 0
        column.translatesAutoresizingMaskIntoConstraints = false
        addSubview(column)
        NSLayoutConstraint.activate([
            column.leadingAnchor.constraint(equalTo: leadingAnchor),
            column.trailingAnchor.constraint(equalTo: trailingAnchor),
            column.topAnchor.constraint(equalTo: topAnchor),
            column.bottomAnchor.constraint(equalTo: bottomAnchor),
            top.widthAnchor.constraint(equalTo: column.widthAnchor),
            previewBar.widthAnchor.constraint(equalTo: column.widthAnchor),
            message.widthAnchor.constraint(equalTo: column.widthAnchor, constant: -24),
            scroll.widthAnchor.constraint(equalTo: column.widthAnchor),
        ])
        scroll.setContentHuggingPriority(.defaultLow, for: .vertical)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    // MARK: - 状態

    func show(items: [HistoryItem]) {
        self.items = items
        message.isHidden = !items.isEmpty
        if items.isEmpty { message.stringValue = S.t("このファイルの履歴は、見つかりません。", "No history found for this file.") }
        scroll.isHidden = items.isEmpty
        tableView.reloadData()
    }

    func show(message text: String) {
        items = []
        message.stringValue = text
        message.isHidden = false
        scroll.isHidden = true
        tableView.reloadData()
    }

    /// プレビュー中の表示（nil で消す）。
    func setPreviewing(_ label: String?) {
        previewBar.isHidden = label == nil
        previewLabel.stringValue = label ?? ""
    }

    func applyColors(_ t: ColorTheme) {
        layer?.backgroundColor = (t.isSystem ? NSColor.clear : t.chromeBackground).cgColor
        header.textColor = t.isSystem ? .labelColor : t.chromeText
        tableView.reloadData()
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: 0, width: 1, height: bounds.height).fill()
    }

    @objc private func sideChanged() { onSideChange?() }
    @objc private func exitPreview() { onExitPreview?() }

    // MARK: - 表

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard items.indices.contains(row) else { return nil }
        let id = NSUserInterfaceItemIdentifier("historyRow")
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? HistoryRowView) ?? {
            let c = HistoryRowView(); c.identifier = id; return c
        }()
        let item = items[row]
        cell.configure(item, pickedA: item.id == pickedA, pickedB: item.id == pickedB)
        cell.onPick = { [weak self] left in self?.onPick?(item, left) }
        return cell
    }

    // 試験用の読み口。
    func pickForTesting(_ row: Int, left: Bool) { onPick?(items[row], left) }
}

/// 履歴 1 行の見た目。
@MainActor
final class HistoryRowView: NSView {
    var onPick: ((Bool) -> Void)?
    private let badge = NSTextField(labelWithString: "")
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let a = NSButton(title: "A", target: nil, action: nil)
    private let b = NSButton(title: "B", target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        badge.font = .systemFont(ofSize: 10, weight: .bold)
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 3
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)   // 印とボタンは潰さない。縮むのは件名だけ
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        for (btn, tip) in [(a, S.t("この版を左に置いて、右の現在のファイルと比べる", "Put this version on the left and compare")),
                           (b, S.t("この版を右に置いて、左の現在のファイルと比べる", "Put this version on the right and compare"))] {
            btn.bezelStyle = .inline
            btn.controlSize = .small
            btn.font = .systemFont(ofSize: 11, weight: .semibold)
            btn.toolTip = tip
            btn.target = self
            btn.setContentHuggingPriority(.required, for: .horizontal)
            btn.setContentCompressionResistancePriority(.required, for: .horizontal)
        }
        a.action = #selector(tapA); b.action = #selector(tapB)
        let line1 = NSStackView(views: [badge, title])
        line1.spacing = 6
        let texts = NSStackView(views: [line1, detail])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 3
        let buttons = NSStackView(views: [a, b])
        buttons.spacing = 4
        let row = NSStackView(views: [texts, buttons])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 10)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor),
            row.trailingAnchor.constraint(equalTo: trailingAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        texts.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        line1.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        buttons.setContentCompressionResistancePriority(.required, for: .horizontal)
        buttons.setContentHuggingPriority(.required, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    func configure(_ item: HistoryItem, pickedA: Bool, pickedB: Bool) {
        style(a, on: pickedA)
        style(b, on: pickedB)
        badge.stringValue = " \(item.badge) "
        badge.textColor = item.badgeColor
        badge.layer?.backgroundColor = item.badgeColor.withAlphaComponent(0.15).cgColor
        title.stringValue = item.title
        detail.stringValue = item.detail
        toolTip = item.title
    }

    /// 選んでいる A / B は、アクセント色で塗る。
    private func style(_ button: NSButton, on: Bool) {
        button.wantsLayer = true
        button.isBordered = !on ? true : false
        button.layer?.cornerRadius = 4
        button.layer?.backgroundColor = on ? NSColor.controlAccentColor.cgColor : nil
        button.attributedTitle = NSAttributedString(string: button.title, attributes: [
            .foregroundColor: on ? NSColor.white : NSColor.labelColor,
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold)])
    }

    @objc private func tapA() { onPick?(true) }
    @objc private func tapB() { onPick?(false) }
}
