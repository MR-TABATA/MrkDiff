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
    /// この変更の「前」を、出どころが自分で持っているとき（MrkDiff の記録は「適用の前」）。
    /// 無ければ、同じ出どころの、1 つ古い行が「前」になる。
    var before: (title: String, load: @Sendable () -> Data?)? = nil
}

extension HistoryItem: @unchecked Sendable {}   // NSColor は変えない値。load は @Sendable。

/// 右サイドバー：選んだファイルの変更履歴。**行を押すと、その変更の「後」（その版）と「前」（1 つ古い版）を
/// 比べる**（A ＝ 後、B ＝ 前）。保存済みのファイルは書き換えない、読み取り専用のプレビュー。
@MainActor
final class HistoryPanel: NSView, NSTableViewDataSource, NSTableViewDelegate {

    static let minWidth: CGFloat = 250

    private let header = NSTextField(labelWithString: S.t("履歴", "History"))
    private let side = NSSegmentedControl(labels: ["", ""], trackingMode: .selectOne, target: nil, action: nil)
    private let message = NSTextField(wrappingLabelWithString: "")
    private let previewBar = NSStackView()
    private let previewLabel = NSTextField(labelWithString: "")
    private let tableView = NSTableView()
    private let scroll = NSScrollView()

    private(set) var items: [HistoryItem] = []
    /// いま比べている変更（その行を強調する）。
    private(set) var selectedID: String?

    func setSelected(_ id: String?) {
        guard id != selectedID else { return }
        selectedID = id
        tableView.reloadData()
    }

    /// 履歴を出す対象のファイル（左 = true）。
    var forLeft: Bool { side.selectedSegment == 0 }
    var onSideChange: (() -> Void)?
    /// 行が押された。2 つ目は、1 つ古い版（無ければ nil ＝ 最初の版）。
    var onSelect: ((HistoryItem, HistoryItem?) -> Void)?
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
        let exit = NSButton(title: S.t("現在に戻る", "Back to current"), target: self, action: #selector(exitPreview))
        exit.toolTip = S.t("過去の版どうしの比較をやめて、開いている現在のファイルの比較に戻ります",
                           "Leave the history comparison and return to the files you opened")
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
        tableView.target = self
        tableView.action = #selector(rowClicked)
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

    /// 履歴を出すファイルの切り替え。**ボタンの文字は、実際のファイル名**（「左／右」では、何を選ぶのか分からない）。
    /// 同じファイルを開いているときは、切り替えを出さず、名前だけ出す。
    /// 見るだけ（行を押しても、比較に切り替えない）。3-way マージ中は、結果の編集を邪魔しないよう、これにする。
    var readOnly = false {
        didSet {
            guard oldValue != readOnly else { return }
            refreshHeader()
            tableView.toolTip = readOnly ? S.t("マージ中は、履歴を見るだけです", "History is view-only while merging") : nil
        }
    }
    private var headerName: String?

    private func refreshHeader() {
        let base = headerName.map { S.t("履歴 — ", "History — ") + $0 } ?? S.t("履歴", "History")
        header.stringValue = base + (readOnly ? S.t("（見るだけ）", " (view only)") : "")
    }

    func setFiles(left: String?, right: String?, sameFile: Bool) {
        let l = left ?? "—", r = right ?? "—"
        side.setLabel(Self.shortened(l), forSegment: 0)
        side.setLabel(Self.shortened(r), forSegment: 1)
        side.setToolTip(S.t("左のファイル：", "Left file: ") + l, forSegment: 0)
        side.setToolTip(S.t("右のファイル：", "Right file: ") + r, forSegment: 1)
        side.isHidden = sameFile
        headerName = sameFile ? r : nil
        refreshHeader()
        header.lineBreakMode = .byTruncatingMiddle
    }

    nonisolated static func shortened(_ name: String, limit: Int = 16) -> String {
        name.count <= limit ? name : String(name.prefix(limit - 1)) + "…"
    }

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

    @objc private func rowClicked() {
        let row = tableView.clickedRow
        guard items.indices.contains(row) else { return }
        if readOnly { NSSound.beep(); return }
        onSelect?(items[row], olderItem(at: row))
    }

    // 試験用：行を押したことにする（押したときと同じ道を通る）。
    func clickForTesting(_ row: Int) {
        guard items.indices.contains(row) else { return }
        if readOnly { return }
        onSelect?(items[row], olderItem(at: row))
    }

    /// `row` の変更の「前」。出どころが持っていればそれ、無ければ**同じ出どころ**の 1 つ古い行
    /// （git の隣に MrkDiff の記録があっても、前を取り違えない）。最初の版は nil。
    func olderItem(at row: Int) -> HistoryItem? {
        guard items.indices.contains(row) else { return nil }
        let item = items[row]
        if let b = item.before {
            return HistoryItem(id: item.id + "~before", badge: item.badge, badgeColor: item.badgeColor,
                               title: b.title, detail: "", date: item.date, load: b.load)
        }
        return items[(row + 1)...].first { $0.badge == item.badge && $0.before == nil }
    }

    func olderItem(of item: HistoryItem) -> HistoryItem? {
        items.firstIndex { $0.id == item.id }.flatMap { olderItem(at: $0) }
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
        cell.configure(item, selected: item.id == selectedID)
        return cell
    }

    // 試験用の読み口。
    func selectForTesting(_ row: Int) { onSelect?(items[row], olderItem(at: row)) }
}

/// 履歴 1 行の見た目。
@MainActor
final class HistoryRowView: NSView {
    private let badge = NSTextField(labelWithString: "")
    private let title = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        badge.font = .systemFont(ofSize: 10, weight: .bold)
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 3
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        title.font = .systemFont(ofSize: 12, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        detail.lineBreakMode = .byTruncatingTail
        detail.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let line1 = NSStackView(views: [badge, title])
        line1.spacing = 6
        line1.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let texts = NSStackView(views: [line1, detail])
        texts.orientation = .vertical
        texts.alignment = .leading
        texts.spacing = 3
        texts.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        texts.translatesAutoresizingMaskIntoConstraints = false
        addSubview(texts)
        NSLayoutConstraint.activate([
            texts.leadingAnchor.constraint(equalTo: leadingAnchor),
            texts.trailingAnchor.constraint(equalTo: trailingAnchor),
            texts.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    func configure(_ item: HistoryItem, selected: Bool) {
        badge.stringValue = " \(item.badge) "
        badge.textColor = item.badgeColor
        badge.layer?.backgroundColor = item.badgeColor.withAlphaComponent(0.15).cgColor
        title.stringValue = item.title
        detail.stringValue = item.detail
        toolTip = item.title + "\n" + S.t("押すと、この変更の前と後を比べます", "Click to compare this change with the one before")
        layer?.backgroundColor = selected ? NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor : nil
    }
}
