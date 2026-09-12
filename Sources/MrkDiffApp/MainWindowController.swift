import AppKit
import MrDiffCore

/// 1 組（A と B）を見る窓。上に名前と要約、真ん中に表（種類で変わる）、右に違いの一覧。
///
/// 種類は**中身で決める**（CLI と同じ規則: UTF-8 で NUL が無ければテキスト）。
/// 両方テキストなら 2 画面テキスト、それ以外は Hex。片方だけテキストのときも Hex ──
/// CLI は「比べない」と断るが、GUI では見せてしまうほうが役に立つ（バイトは並べられる）。
@MainActor
final class MainWindowController: NSWindowController, NSMenuItemValidation, NSToolbarDelegate, NSToolbarItemValidation {

    private let labelA = NSTextField(labelWithString: S.left)
    private let labelB = NSTextField(labelWithString: S.right)
    private let summary = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: S.dropHint)
    private let spots = SpotList()
    private let paneHost = NSView()
    private var pane: DiffPane?
    /// いま比べている 2 つ。片方だけ差し替えるときに使う。
    private var urlA: URL?
    private var urlB: URL?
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
        buildToolbar()
        spots.onSelect = { [weak self] i in self?.pane?.reveal(spot: i) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    // MARK: - 読み込み

    func load(a: URL, b: URL) {
        pendingA = nil
        urlA = a
        urlB = b
        labelA.stringValue = S.left + "  " + a.lastPathComponent
        labelB.stringValue = S.right + "  " + b.lastPathComponent
        summary.stringValue = S.working
        hint.isHidden = true
        window?.title = "\(a.lastPathComponent) ↔ \(b.lastPathComponent) — MrkDiff Hex"

        // 読むのと比べるのは裏で。1 GB でも窓が固まらない。
        Task.detached(priority: .userInitiated) { [weak self] in
            let loaded: Result<Loaded, Error> = Result {
                let da = try Data(contentsOf: a, options: .mappedIfSafe)
                let db = try Data(contentsOf: b, options: .mappedIfSafe)
                if detectKind(da) == .text && detectKind(db) == .text {
                    return .text(TextRows(diff: compareText(TextSource(data: da), TextSource(data: db))), da.count, db.count)
                }
                // 両方が画像として読めれば重ね合わせ。片方だけならバイトを並べる（CLI と同じ振り分け）。
                if looksLikeImage(da) && looksLikeImage(db) {
                    return .image(try loadImage(at: a), try loadImage(at: b), da.count, db.count)
                }
                return .hex(HexRows(a: da, b: db, result: BinaryDiff.compare(da, db)))
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                switch loaded {
                case .success(let loaded): self.show(loaded)
                case .failure(let error):  self.summary.stringValue = S.cannotOpen(a.path, error.localizedDescription)
                }
            }
        }
    }

    private enum Loaded {
        case hex(HexRows)
        case text(TextRows, Int, Int)
        case image(DecodedImage, DecodedImage, Int, Int)
    }

    private func show(_ loaded: Loaded) {
        let pane: DiffPane
        let sizeA: Int, sizeB: Int
        switch loaded {
        case .hex(let rows):
            pane = HexTable(rows: rows)
            sizeA = rows.result.sizeA; sizeB = rows.result.sizeB
        case .text(let rows, let a, let b):
            pane = TextTable(rows: rows)
            sizeA = a; sizeB = b
        case .image(let ia, let ib, let a, let b):
            let image = ImagePane(a: ia, b: ib)
            image.onChange = { [weak self, weak image] in
                guard let self, let image else { return }
                self.summary.stringValue = image.summary
                self.spots.titles = image.spotTitles
            }
            pane = image
            sizeA = a; sizeB = b
        }
        self.pane?.view.removeFromSuperview()
        self.pane = pane
        paneHost.addSubview(pane.view)
        pane.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            pane.view.leadingAnchor.constraint(equalTo: paneHost.leadingAnchor),
            pane.view.trailingAnchor.constraint(equalTo: paneHost.trailingAnchor),
            pane.view.topAnchor.constraint(equalTo: paneHost.topAnchor),
            pane.view.bottomAnchor.constraint(equalTo: paneHost.bottomAnchor),
        ])
        summary.stringValue = pane.summary
        spots.titles = pane.spotTitles
        labelA.stringValue += "  (\(S.fmt(sizeA)) B)"
        labelB.stringValue += "  (\(S.fmt(sizeB)) B)"
        if !pane.spotTitles.isEmpty {
            pane.reveal(spot: 0)
            spots.select(0)
        }
    }

    /// いまの組を消して、空の窓に戻す（窓は閉じない）。ファイル ▸ 比較を消す（⌘⌫）。
    @objc func clearComparison(_ sender: Any?) {
        pane?.view.removeFromSuperview()
        pane = nil
        pendingA = nil
        urlA = nil
        urlB = nil
        labelA.stringValue = S.left
        labelB.stringValue = S.right
        summary.stringValue = ""
        spots.titles = []
        hint.stringValue = S.dropHint
        hint.isHidden = false
        window?.title = "MrkDiff Hex"
    }

    /// A だけ、B だけを選び直す（ファイル ▸ A を変更… / B を変更…）。
    @objc func replaceA(_ sender: Any?) { chooseOne(forA: true) }
    @objc func replaceB(_ sender: Any?) { chooseOne(forA: false) }

    private func chooseOne(forA: Bool) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.message = forA ? S.chooseA : S.chooseB
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let url = panel.url else { return }
            self.replace(url, forA: forA)
        }
    }

    /// 片方だけ差し替える。相手がまだ無ければ、これを A（または B）として置いて相手を待つ。
    private func replace(_ url: URL, forA: Bool) {
        if forA, let b = urlB {
            load(a: url, b: b)
        } else if !forA, let a = urlA {
            load(a: a, b: url)
        } else {
            drop(urls: [url], at: nil)
        }
    }

    /// メニューの有効・無効。組が無ければ「消す」「次へ／前へ」は押せない。
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(clearComparison(_:)), #selector(nextSpot(_:)), #selector(previousSpot(_:)):
            return pane != nil
        default:
            return true
        }
    }

    /// ドロップ。2 つなら比べる。1 つで、組がもうあるなら**落とした側だけ差し替える**
    /// （左半分なら A、右半分なら B）。組が無ければ、もう 1 つを待つ。
    func drop(urls: [URL], at point: NSPoint?) {
        let files = urls.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false }
        if files.count >= 2 {
            load(a: files[0], b: files[1])
        } else if let one = files.first {
            if let a = urlA, let b = urlB, let point, let width = window?.contentView?.bounds.width {
                if point.x < width / 2 { load(a: one, b: b) } else { load(a: a, b: one) }
            } else if let a = pendingA {
                load(a: a, b: one)
            } else {
                pendingA = one
                labelA.stringValue = S.left + "  " + one.lastPathComponent
                hint.stringValue = S.t("もう 1 つをドロップ（右）", "Drop the other file (right)")
            }
        }
    }

    // MARK: - 次へ／前へ（View メニュー・⌘↓ ⌘↑）

    @objc func nextSpot(_ sender: Any?) {
        guard let i = pane?.revealNextSpot() else { NSSound.beep(); return }
        spots.select(i)
    }

    @objc func previousSpot(_ sender: Any?) {
        guard let i = pane?.revealPreviousSpot() else { NSSound.beep(); return }
        spots.select(i)
    }

    // MARK: - ツールバー

    /// 窓の上のボタン。メニューと同じ命令に絵を付けただけ（中身はメニューの action）。
    /// 初めて開いた人が、ドロップ以外の入口を見つけられるように。
    private enum Tool: String, CaseIterable {
        case open, changeA, changeB, previous, next, clear
        var id: NSToolbarItem.Identifier { NSToolbarItem.Identifier(rawValue) }
        var label: String {
            switch self {
            case .open:     return S.toolOpen
            case .changeA:  return S.toolChangeA
            case .changeB:  return S.toolChangeB
            case .previous: return S.toolPrevious
            case .next:     return S.toolNext
            case .clear:    return S.toolClear
            }
        }
        var symbol: String {
            switch self {
            case .open:     return "folder"
            case .changeA:  return "rectangle.lefthalf.inset.filled"
            case .changeB:  return "rectangle.righthalf.inset.filled"
            case .previous: return "chevron.up"
            case .next:     return "chevron.down"
            case .clear:    return "xmark.circle"
            }
        }
        var action: Selector {
            switch self {
            case .open:     return #selector(AppDelegate.openTwoFiles(_:))
            case .changeA:  return #selector(MainWindowController.replaceA(_:))
            case .changeB:  return #selector(MainWindowController.replaceB(_:))
            case .previous: return #selector(MainWindowController.previousSpot(_:))
            case .next:     return #selector(MainWindowController.nextSpot(_:))
            case .clear:    return #selector(MainWindowController.clearComparison(_:))
            }
        }
    }

    private func buildToolbar() {
        let toolbar = NSToolbar(identifier: "main")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window?.toolbar = toolbar
        window?.toolbarStyle = .unified
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Tool.open.id, Tool.changeA.id, Tool.changeB.id, .space, Tool.previous.id, Tool.next.id, .flexibleSpace, Tool.clear.id]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        guard let tool = Tool(rawValue: id.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = tool.label
        item.toolTip = tool.label
        item.image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.label)
        item.action = tool.action
        // target は nil ＝ responder chain（開く は AppDelegate、あとはこの窓）。
        item.target = nil
        item.isBordered = true
        return item
    }

    /// 組が無いときは「A/B を変更」「前へ／次へ」「消す」を灰色に。「開く」だけは常に。
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch Tool(rawValue: item.itemIdentifier.rawValue) {
        case .open, .none: return true
        case .changeA, .changeB: return true
        case .previous, .next, .clear: return pane != nil
        }
    }

    // MARK: - 組み立て

    private func buildLayout() {
        guard let window else { return }
        let content = DropView()
        content.onDrop = { [weak self] urls, point in self?.drop(urls: urls, at: point) }
        content.hasPair = { [weak self] in self?.urlA != nil && self?.urlB != nil }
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
        split.addArrangedSubview(paneHost)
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

/// 右の一覧。項目を選ぶと表がそこへ飛ぶ。中身の種類は知らない（見出しの文字列だけ）。
@MainActor
final class SpotList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let tableView = NSTableView()
    let scrollView = NSScrollView()
    var titles: [String] = [] { didSet { tableView.reloadData() } }
    var onSelect: ((Int) -> Void)?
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

    func select(_ i: Int) {
        guard titles.indices.contains(i) else { return }
        suppress = true
        tableView.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
        tableView.scrollRowToVisible(i)
        suppress = false
    }

    func numberOfRows(in tableView: NSTableView) -> Int { titles.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeLabelCell(NSUserInterfaceItemIdentifier("spotCell"),
                                           font: .monospacedSystemFont(ofSize: 11, weight: .regular))
        cell.lineBreakMode = .byTruncatingTail
        cell.stringValue = titles[row]
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !suppress, tableView.selectedRow >= 0 else { return }
        onSelect?(tableView.selectedRow)
    }
}

/// ファイルのドロップを受ける地。組がもうあるときは、左右どちらの半分に落とすかを示す。
final class DropView: NSView {
    var onDrop: (([URL], NSPoint) -> Void)?
    /// 組があるか（左右の半分に意味があるのはそのときだけ）。
    var hasPair: (() -> Bool)?
    private var hoverLeft: Bool?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private func fileCount(_ sender: NSDraggingInfo) -> Int {
        (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                options: [.urlReadingFileURLsOnly: true]) as? [URL])?.count ?? 0
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateHover(sender)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateHover(sender)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        hoverLeft = nil
        needsDisplay = true
    }

    private func updateHover(_ sender: NSDraggingInfo) {
        // 1 つだけ、かつ組があるときだけ半分を示す。
        guard fileCount(sender) == 1, hasPair?() == true else { hoverLeft = nil; needsDisplay = true; return }
        let p = convert(sender.draggingLocation, from: nil)
        hoverLeft = p.x < bounds.midX
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hoverLeft = nil
        needsDisplay = true
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                          options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        onDrop?(urls, convert(sender.draggingLocation, from: nil))
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let hoverLeft else { return }
        let half = NSRect(x: hoverLeft ? 0 : bounds.midX, y: 0, width: bounds.midX, height: bounds.height)
        NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
        half.fill()
        let label = hoverLeft ? S.replaceAHint : S.replaceBHint
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
            .foregroundColor: NSColor.controlAccentColor,
        ]
        let size = label.size(withAttributes: attrs)
        label.draw(at: NSPoint(x: half.midX - size.width / 2, y: half.midY - size.height / 2), withAttributes: attrs)
    }
}
