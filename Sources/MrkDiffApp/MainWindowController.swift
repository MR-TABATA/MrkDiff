import AppKit
import MrDiffCore
import UniformTypeIdentifiers

/// 1 組（A と B）を見る窓。上に名前と要約、左に 16 進の表、右に違いの一覧。
@MainActor
final class MainWindowController: NSWindowController {

    private let labelA = NSTextField(labelWithString: "A")
    private let labelB = NSTextField(labelWithString: "B")
    private let summary = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: S.dropHint)
    private let hex = HexTable()
    private let spots = SpotList()
    private var rows: HexRows?
    /// 1 つだけドロップされたとき、もう 1 つを待つ。
    private var pendingA: URL?

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1300, height: 680),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = "MrkDiff Hex"
        window.minSize = NSSize(width: 1060, height: 400)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.center()
        buildLayout()
        hex.onSelectOffset = { [weak self] _ in self?.spots.clearSelection() }
        spots.onSelect = { [weak self] spot in self?.hex.reveal(offset: spot.offset) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    // MARK: - 読み込み

    func load(a: URL, b: URL) {
        pendingA = nil
        labelA.stringValue = "A  " + a.lastPathComponent
        labelB.stringValue = "B  " + b.lastPathComponent
        summary.stringValue = S.working
        hint.isHidden = true
        window?.title = "\(a.lastPathComponent) ↔ \(b.lastPathComponent) — MrkDiff Hex"

        // 読むのと比べるのは裏で。1 GB でも窓が固まらない。
        Task.detached(priority: .userInitiated) { [weak self] in
            let loaded: Result<HexRows, Error> = Result {
                let da = try Data(contentsOf: a, options: .mappedIfSafe)
                let db = try Data(contentsOf: b, options: .mappedIfSafe)
                return HexRows(a: da, b: db, result: BinaryDiff.compare(da, db))
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                switch loaded {
                case .success(let rows):
                    self.show(rows)
                case .failure(let error):
                    self.summary.stringValue = S.cannotOpen(a.path, error.localizedDescription)
                }
            }
        }
    }

    private func show(_ rows: HexRows) {
        self.rows = rows
        hex.rows = rows
        spots.spots = rows.spots
        let r = rows.result
        var parts: [String] = []
        if r.isIdentical {
            parts.append(S.identical)
        } else {
            if !r.regions.isEmpty {
                parts.append(S.summary(regions: r.regions.count, bytes: r.differingBytes, common: min(r.sizeA, r.sizeB)))
            }
            if r.sizeA != r.sizeB { parts.append(S.sizes(r.sizeA, r.sizeB)) }
        }
        summary.stringValue = parts.joined(separator: "  ·  ")
        labelA.stringValue += "  (\(S.fmt(r.sizeA)) B)"
        labelB.stringValue += "  (\(S.fmt(r.sizeB)) B)"
        if let first = rows.spots.first { hex.reveal(offset: first.offset) }
    }

    /// ドロップ。2 つなら比べる。1 つならもう 1 つを待つ。
    func drop(urls: [URL]) {
        let files = urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false }
        if files.count >= 2 {
            load(a: files[0], b: files[1])
        } else if let one = files.first {
            if let a = pendingA {
                load(a: a, b: one)
            } else {
                pendingA = one
                labelA.stringValue = "A  " + one.lastPathComponent
                hint.stringValue = S.t("もう 1 つをドロップ（B）", "Drop the other file (B)")
            }
        }
    }

    // MARK: - 次へ／前へ（View メニュー・⌘↓ ⌘↑）

    @objc func nextSpot(_ sender: Any?) {
        guard let rows, let s = rows.spot(after: hex.currentOffset) else { NSSound.beep(); return }
        hex.reveal(offset: s.offset)
        spots.select(s)
    }

    @objc func previousSpot(_ sender: Any?) {
        guard let rows, let s = rows.spot(before: hex.currentOffset) else { NSSound.beep(); return }
        hex.reveal(offset: s.offset)
        spots.select(s)
    }

    // MARK: - 組み立て

    private func buildLayout() {
        guard let window else { return }
        let content = DropView()
        content.onDrop = { [weak self] urls in self?.drop(urls: urls) }
        window.contentView = content

        for l in [labelA, labelB] {
            l.font = .systemFont(ofSize: 13, weight: .semibold)
            l.lineBreakMode = .byTruncatingMiddle
        }
        summary.font = .systemFont(ofSize: 12)
        summary.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = .tertiaryLabelColor
        hint.alignment = .center

        let names = NSStackView(views: [labelA, labelB])
        names.orientation = .horizontal
        names.distribution = .fillEqually
        names.spacing = 16

        let header = NSStackView(views: [names, summary])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 4
        header.edgeInsets = NSEdgeInsets(top: 12, left: 16, bottom: 8, right: 16)

        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(hex.scrollView)
        split.addArrangedSubview(spots.scrollView)
        split.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        split.setHoldingPriority(.defaultHigh, forSubviewAt: 1)
        spots.scrollView.widthAnchor.constraint(greaterThanOrEqualToConstant: 230).isActive = true
        spots.scrollView.widthAnchor.constraint(lessThanOrEqualToConstant: 320).isActive = true

        let root = NSStackView(views: [header, split])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 0
        root.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(root)
        content.addSubview(hint)
        hint.translatesAutoresizingMaskIntoConstraints = false

        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            root.topAnchor.constraint(equalTo: content.topAnchor),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            header.widthAnchor.constraint(equalTo: root.widthAnchor),
            split.widthAnchor.constraint(equalTo: root.widthAnchor),
            hint.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            hint.centerYAnchor.constraint(equalTo: content.centerYAnchor),
        ])
    }
}

/// 右の一覧。箇所を選ぶと表がそこへ飛ぶ。
@MainActor
final class SpotList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let tableView = NSTableView()
    let scrollView = NSScrollView()
    var spots: [HexRows.Spot] = [] { didSet { tableView.reloadData() } }
    var onSelect: ((HexRows.Spot) -> Void)?
    private var suppress = false

    override init() {
        super.init()
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("spot"))
        col.title = S.spotsHeader
        tableView.addTableColumn(col)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 20
        tableView.headerView = NSTableHeaderView()
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
    }

    func select(_ spot: HexRows.Spot) {
        guard let i = spots.firstIndex(of: spot) else { return }
        suppress = true
        tableView.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
        tableView.scrollRowToVisible(i)
        suppress = false
    }

    func clearSelection() {
        suppress = true
        tableView.deselectAll(nil)
        suppress = false
    }

    func numberOfRows(in tableView: NSTableView) -> Int { spots.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("spotCell")
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? NSTextField) ?? {
            let f = NSTextField(labelWithString: "")
            f.identifier = id
            f.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            f.lineBreakMode = .byTruncatingTail
            return f
        }()
        let s = spots[row]
        let kind: String
        switch s.kind {
        case .changed: kind = ""
        case .onlyA:   kind = "  " + S.onlyA
        case .onlyB:   kind = "  " + S.onlyB
        }
        cell.stringValue = String(format: "%08X  %@ B%@", s.offset, S.fmt(s.length), kind)
        cell.textColor = s.kind == .changed ? .labelColor : .secondaryLabelColor
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !suppress, tableView.selectedRow >= 0 else { return }
        onSelect?(spots[tableView.selectedRow])
    }
}

/// ファイルのドロップを受ける地。
final class DropView: NSView {
    var onDrop: (([URL]) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                          options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        onDrop?(urls)
        return true
    }
}
