import AppKit

/// 左のタブ一覧。開いている比較を縦に並べる（MrEditor の左サイドバーと同じ形）。
/// 中身は知らない ── 見出しの文字列と、いま選ばれている添字だけを扱う。
@MainActor
final class TabSidebar: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let tableView = NSTableView()
    let scrollView = NSScrollView()
    var titles: [String] = []
    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    private var active: Int?
    private var suppress = false

    override init() {
        super.init()
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tab"))
        col.title = ""
        tableView.addTableColumn(col)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 26
        tableView.headerView = nil
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.selectionHighlightStyle = .none // 塗りは TabRowView が自分でやる
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
    }

    func applyColors() {
        let t = Theme.current()
        let bg = t.isSystem ? NSColor.windowBackgroundColor : t.chromeBackground
        scrollView.backgroundColor = bg
        tableView.backgroundColor = bg
        tableView.reloadData()
    }

    /// タブの見出しと、いま選ばれているものを差し替える。
    func reload(titles: [String], active: Int?) {
        self.titles = titles
        self.active = active
        tableView.reloadData()
        select(active)
    }

    private func select(_ i: Int?) {
        suppress = true
        if let i, titles.indices.contains(i) {
            tableView.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
            tableView.scrollRowToVisible(i)
        } else {
            tableView.deselectAll(nil)
        }
        suppress = false
    }

    func numberOfRows(in tableView: NSTableView) -> Int { titles.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let v = tableView.makeRowView("tabRow") { TabRowView() }
        v.isActiveTab = row == active
        return v
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("tabCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? TabCellView) ?? TabCellView()
        cell.identifier = id
        cell.label.stringValue = titles[row]
        cell.label.textColor = Theme.current().chromeText
        cell.onClose = { [weak self] in self?.onClose?(row) }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !suppress, tableView.selectedRow >= 0 else { return }
        onSelect?(tableView.selectedRow)
    }
}

/// タブ 1 行のセル：短い名前と、右端の ×（閉じる）。
final class TabCellView: NSView {
    let label = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    var onClose: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: 12)
        label.lineBreakMode = .byTruncatingMiddle
        label.setContentHuggingPriority(.defaultLow, for: .horizontal)

        closeButton.isBordered = false
        closeButton.bezelStyle = .inline
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: S.closeTab)
        closeButton.image?.isTemplate = true
        closeButton.imageScaling = .scaleProportionallyDown
        closeButton.toolTip = S.closeTab
        closeButton.target = self
        closeButton.action = #selector(closeTapped)
        closeButton.widthAnchor.constraint(equalToConstant: 16).isActive = true
        closeButton.heightAnchor.constraint(equalToConstant: 16).isActive = true
        closeButton.setContentHuggingPriority(.required, for: .horizontal)

        let stack = NSStackView(views: [label, closeButton])
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    @objc private func closeTapped() { onClose?() }
}

/// いま選ばれているタブだけ地を塗る（アクセント色を薄く。角丸で「ボタンっぽさ」を出す）。
final class TabRowView: NSTableRowView {
    var isActiveTab = false
    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        guard isActiveTab else { return }
        NSColor.controlAccentColor.withAlphaComponent(0.16).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 4, yRadius: 4).fill()
    }
    override func drawSelection(in dirtyRect: NSRect) {}
}
