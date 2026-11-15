import AppKit
import MrDiffCore

/// フォルダ同士・zip の中身の一覧。**どのファイルが違うか・片側にしか無いか**を 1 行 1 ファイルで。
///
/// 判定は公開コア（`TreeDiff`、指紋は `RemoteTree.local` か `ZipArchive`）。ここは行に
/// 並べて色を付けるだけ。フォルダなら行をダブルクリックでその 2 本を新しい窓で開く
/// ── 「どのファイルが」から「そのファイルのどこが」へ 1 手で降りる。zip の中身は
/// 起こさないと開けないので、ダブルクリックは効かない（一覧まで）。
///
/// **JSON/YAML はここに乗せない。**パスと状態だけの一覧を試したが、「何が何だか分からない」
/// で戻した（2026-09-15）── 見るには値が要り、値は文脈（前後の行）込みで読みたいという話に
/// なったので、`MainWindowController.load` はキーを揃えた正規化テキストにしてから
/// 2 画面テキスト（`TextTable`）へ渡す。判定（構造比較）自体は公開コアにそのまま残っている。
enum ListKind { case folder, archive }

@MainActor
final class ListPane: NSObject, NSTableViewDataSource, NSTableViewDelegate, DiffPane {

    let tableView = NSTableView()
    let scrollView = NSScrollView()
    /// 上に絞り込みの帯、下に一覧。
    private let container = NSView()
    private let filterControl = NSSegmentedControl()
    private let searchField = NSSearchField()
    var view: NSView { container }

    let diff: TreeDiff
    private let tree: FolderTree
    /// フォルダのとき、行の 2 本を開くための根。zip なら nil。
    private let roots: (Endpoint, Endpoint)?
    private let kind: ListKind
    /// 行のダブルクリックで、その 2 本を開く（窓が差す）。
    var onOpenPair: ((Endpoint, Endpoint) -> Void)?
    /// コピー・ゴミ箱で、フォルダの中身が変わったとき（窓が、比較をやり直す）。
    var onChanged: (() -> Void)?

    /// 一覧の状態（やり直しても、絞り込みと開閉を引き継ぐため）。
    struct State { var filter: FolderTree.Filter; var query: String; var expanded: Set<String> }
    private(set) var state: State
    var currentState: State { state }

    /// いま画面に出している行。
    private var visible: [FolderTree.Row] = []
    /// 違いのある行（右の一覧と「次へ／前へ」の対象）。ツリーの見た目の順。
    private let spotOrder: [Int]
    private var currentSpot: Int?
    private var selectingProgrammatically = false

    private var font = Settings.font(weight: .regular)

    enum Column: String, CaseIterable { case name, status, actions }

    init(diff: TreeDiff, roots: (Endpoint, Endpoint)?, kind: ListKind, restoring: State? = nil) {
        self.diff = diff
        self.roots = roots
        self.kind = kind
        self.tree = FolderTree(rows: diff.rows)
        self.state = restoring ?? State(filter: .all, query: "", expanded: tree.defaultExpanded)
        self.spotOrder = tree.visibleRows(expanded: [], filter: .different, query: "").compactMap(\.diffIndex)
        super.init()
        for c in Column.allCases {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(c.rawValue))
            switch c {
            case .name:
                col.title = S.listPath
                col.minWidth = 200
                col.resizingMask = .autoresizingMask
            case .status:
                col.title = ""
                col.width = 90
                col.minWidth = 90
                col.resizingMask = []
            case .actions:
                col.title = ""
                col.width = ListActionCell.width
                col.minWidth = ListActionCell.width
                col.maxWidth = ListActionCell.width
                col.resizingMask = []
            }
            tableView.addTableColumn(col)
        }
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.action = #selector(clickRow(_:))
        tableView.doubleAction = #selector(openRow(_:))
        applySettings()
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySettings() }
        }
        tableView.intercellSpacing = NSSize(width: 6, height: 0)
        tableView.allowsMultipleSelection = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.headerView = nil
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        buildFilterBar()
        rebuild()
    }

    // MARK: - 絞り込みの帯

    private func count(_ f: FolderTree.Filter) -> Int {
        switch f {
        case .all: return diff.rows.count
        case .different: return diff.rows.filter { $0.status != .identical }.count
        case .leftOnly: return diff.onlyLeft.count
        case .rightOnly: return diff.onlyRight.count
        case .same: return diff.identical.count
        }
    }

    private static func title(_ f: FolderTree.Filter) -> String {
        switch f {
        case .all: return S.t("すべて", "All")
        case .different: return S.t("違いあり", "Differences")
        case .leftOnly: return S.t("左のみ", "Left only")
        case .rightOnly: return S.t("右のみ", "Right only")
        case .same: return S.t("同じ", "Same")
        }
    }

    private func buildFilterBar() {
        filterControl.segmentCount = FolderTree.Filter.allCases.count
        filterControl.segmentStyle = .rounded
        filterControl.trackingMode = .selectOne
        for f in FolderTree.Filter.allCases {
            filterControl.setLabel("\(Self.title(f)) \(count(f))", forSegment: f.rawValue)
            filterControl.setWidth(0, forSegment: f.rawValue)
        }
        filterControl.selectedSegment = state.filter.rawValue
        filterControl.target = self
        filterControl.action = #selector(filterChanged(_:))
        searchField.placeholderString = S.t("名前で絞り込み", "Filter by name")
        searchField.stringValue = state.query
        searchField.target = self
        searchField.action = #selector(queryChanged(_:))
        searchField.sendsSearchStringImmediately = true
        searchField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let bar = NSStackView(views: [filterControl, searchField])
        bar.orientation = .horizontal
        bar.spacing = 12
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        for v in [bar, scrollView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(v)
        }
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            bar.topAnchor.constraint(equalTo: container.topAnchor),
            scrollView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
    }

    @objc private func filterChanged(_ sender: NSSegmentedControl) {
        state.filter = FolderTree.Filter(rawValue: sender.selectedSegment) ?? .all
        rebuild()
    }

    @objc private func queryChanged(_ sender: NSSearchField) {
        state.query = sender.stringValue
        rebuild()
    }

    /// 絞り込み・開閉の状態から、出す行を作り直す。
    private func rebuild() {
        visible = tree.visibleRows(expanded: state.expanded, filter: state.filter, query: state.query)
        selectingProgrammatically = true
        tableView.reloadData()
        selectingProgrammatically = false
        currentSpot = nil
    }

    private func applySettings() {
        font = Settings.font(weight: .regular)
        tableView.rowHeight = (Settings.fontSize * 1.6).rounded()
        tableView.backgroundColor = Settings.background ?? .controlBackgroundColor
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.reloadData()
    }

    // MARK: - DiffPane

    var summary: String {
        if diff.allIdentical { return S.listIdentical(diff.rows.count, kind: kind) }
        return S.listSummary(changed: diff.changed.count, onlyA: diff.onlyLeft.count, onlyB: diff.onlyRight.count,
                             same: diff.identical.count, kind: kind)
    }

    var spotTitles: [String] {
        spotOrder.map { i in
            let r = diff.rows[i]
            return "\(Self.statusLabel(r.status))  \(r.path)"
        }
    }

    func reveal(spot index: Int) {
        guard spotOrder.indices.contains(index) else { return }
        currentSpot = index
        let path = diff.rows[spotOrder[index]].path
        // 絞り込みで隠れていたら、解いて出す。畳まれた親は開く。
        if !visible.contains(where: { $0.path == path }) {
            if FolderTree.isFiltering(state.filter, query: state.query) {
                state.filter = .all; state.query = ""
                filterControl.selectedSegment = FolderTree.Filter.all.rawValue
                searchField.stringValue = ""
            }
            var parent = ""
            for part in path.split(separator: "/").dropLast() {
                parent = parent.isEmpty ? String(part) : parent + "/" + part
                state.expanded.insert(parent)
            }
            visible = tree.visibleRows(expanded: state.expanded, filter: state.filter, query: state.query)
            tableView.reloadData()
        }
        guard let row = visible.firstIndex(where: { $0.path == path }) else { return }
        selectingProgrammatically = true
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToCenter(row)
        selectingProgrammatically = false
        refreshActionCells()
    }

    func revealNextSpot() -> Int? {
        let next = (currentSpot ?? -1) + 1
        guard next < spotOrder.count else { return nil }
        reveal(spot: next)
        return next
    }

    func revealPreviousSpot() -> Int? {
        let prev = (currentSpot ?? spotOrder.count) - 1
        guard prev >= 0 else { return nil }
        reveal(spot: prev)
        return prev
    }

    // MARK: - 表

    func numberOfRows(in tableView: NSTableView) -> Int { visible.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        tableView.makeRowView("list-row") { OutlineRowView() }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn.flatMap({ Column(rawValue: $0.identifier.rawValue) }),
              visible.indices.contains(row) else { return nil }
        let r = visible[row]
        if column == .actions { return actionCell(for: r, selected: tableView.selectedRow == row) }
        let cell = tableView.makeLabelCell(NSUserInterfaceItemIdentifier("list-" + column.rawValue), font: font)
        switch column {
        case .name:
            let style = NSMutableParagraphStyle()
            style.firstLineHeadIndent = CGFloat(r.depth) * 16
            style.headIndent = CGFloat(r.depth) * 16
            style.lineBreakMode = .byTruncatingMiddle
            let glyph = r.isDirectory ? (r.isExpanded ? "▾ " : "▸ ") : "   "
            cell.attributedStringValue = NSAttributedString(
                string: glyph + r.name + (r.isDirectory ? "/" : ""),
                attributes: [.font: r.isDirectory ? Settings.font(weight: .semibold) : font,
                             .foregroundColor: NSColor.labelColor,
                             .paragraphStyle: style])
        case .status:
            cell.stringValue = Self.statusLabel(r.status)
            cell.textColor = Self.statusColor(r.status)
            cell.font = font
        case .actions:
            break
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !selectingProgrammatically, tableView.selectedRow >= 0 else { refreshActionCells(); return }
        let r = visible[tableView.selectedRow]
        if let i = r.diffIndex, let spot = spotOrder.firstIndex(of: i) { currentSpot = spot }
        refreshActionCells()
    }

    /// ディレクトリの行は、クリックで開閉する。
    @objc private func clickRow(_ sender: Any?) {
        let row = tableView.clickedRow
        guard visible.indices.contains(row), visible[row].isDirectory else { return }
        let path = visible[row].path
        // 絞り込み中は全部開いている（開閉の状態は動かさない）。
        guard !FolderTree.isFiltering(state.filter, query: state.query) else { return }
        if state.expanded.contains(path) { state.expanded.remove(path) } else { state.expanded.insert(path) }
        rebuild()
        if let again = visible.firstIndex(where: { $0.path == path }) {
            selectingProgrammatically = true
            tableView.selectRowIndexes(IndexSet(integer: again), byExtendingSelection: false)
            selectingProgrammatically = false
        }
    }

    /// ダブルクリック：フォルダなら、その 2 本を開く。片側にしか無いものは開けない（相手が無い）。
    @objc private func openRow(_ sender: Any?) {
        guard let roots, visible.indices.contains(tableView.clickedRow) else { return }
        let r = visible[tableView.clickedRow]
        guard !r.isDirectory else { return }
        guard r.status == .changed else { NSSound.beep(); return }
        onOpenPair?(roots.0.appending(r.path), roots.1.appending(r.path))
    }

    // MARK: - 行の操作（コピー・ゴミ箱）

    /// 手元のフォルダ同士のときだけ、書き込む操作を出す。
    private var syncRoots: (left: URL, right: URL)? {
        guard kind == .folder, let roots,
              case .local(let l) = roots.0, case .local(let r) = roots.1 else { return nil }
        return (l, r)
    }

    private func actionCell(for r: FolderTree.Row, selected: Bool) -> NSView {
        let id = NSUserInterfaceItemIdentifier("list-actions")
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? ListActionCell) ?? {
            let c = ListActionCell(); c.identifier = id; return c
        }()
        let available = selected && !r.isDirectory && syncRoots != nil
        let path = r.path
        cell.configure(
            copyToRight: available && (r.status == .changed || r.status == .onlyLeft),
            copyToLeft: available && (r.status == .changed || r.status == .onlyRight),
            trash: available && (r.status == .onlyLeft || r.status == .onlyRight),
            trashTip: r.status == .onlyLeft ? S.t("左のファイルをゴミ箱へ", "Move the left file to Trash")
                                            : S.t("右のファイルをゴミ箱へ", "Move the right file to Trash"))
        cell.onCopyRight = { [weak self] in self?.copy(path, status: r.status, toRight: true) }
        cell.onCopyLeft = { [weak self] in self?.copy(path, status: r.status, toRight: false) }
        cell.onTrash = { [weak self] in self?.trash(path, status: r.status) }
        return cell
    }

    private func refreshActionCells() {
        guard let col = tableView.column(withIdentifier: NSUserInterfaceItemIdentifier(Column.actions.rawValue)) as Int?,
              col >= 0 else { return }
        tableView.reloadData(forRowIndexes: IndexSet(integersIn: 0..<visible.count), columnIndexes: IndexSet(integer: col))
    }

    private func confirm(_ message: String, detail: String, button: String, then run: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = detail
        alert.addButton(withTitle: button)
        alert.addButton(withTitle: S.t("やめる", "Cancel"))
        alert.alertStyle = .warning
        let handle: (NSApplication.ModalResponse) -> Void = { if $0 == .alertFirstButtonReturn { run() } }
        if let window = container.window { alert.beginSheetModal(for: window, completionHandler: handle) }
        else { handle(alert.runModal()) }
    }

    private func fail(_ error: Error) {
        let alert = NSAlert()
        alert.messageText = S.t("操作できませんでした", "The operation failed")
        alert.informativeText = error.localizedDescription
        alert.alertStyle = .warning
        if let window = container.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
    }

    private func copy(_ path: String, status: TreeDiff.Status, toRight: Bool) {
        guard let (left, right) = syncRoots else { return }
        let from = toRight ? left : right, to = toRight ? right : left
        let run = { [weak self] in
            do { try FolderSync.copy(relative: path, from: from, to: to); self?.onChanged?() }
            catch { self?.fail(error) }
        }
        // 新しく作るだけなら、確認は要らない。ただし、**書く時点で、相手に実在する**なら確認する
        // （一覧を作ったあとに、現れたファイルを、黙って上書きしない）。
        let existsNow = (try? FolderSync.resolve(root: to, relative: path)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        guard Self.needsOverwriteConfirmation(status: status, destinationExists: existsNow) else { run(); return }
        let side = toRight ? S.t("右", "right") : S.t("左", "left")
        confirm(S.t("\(side)のファイルを上書きしますか？", "Overwrite the \(side) file?"),
                detail: S.t("「\(path)」を、もう片方の内容で置き換えます。上書きした内容は、元に戻せません。",
                            "“\(path)” will be replaced with the other side's content. The old content cannot be restored."),
                button: S.t("上書き", "Overwrite"), then: run)
    }

    /// 上書きの確認を出すか。一覧の状態が「違う」なら出す。さらに、**書く時点で相手に実在する**なら、
    /// 状態に関わらず出す（一覧を作ったあとに現れたファイルを、黙って上書きしない）。
    static func needsOverwriteConfirmation(status: TreeDiff.Status, destinationExists: Bool) -> Bool {
        status == .changed || destinationExists
    }

    /// ゴミ箱へ移す対象は、その行がある側だけ（左だけなら左、それ以外は右）。
    static func trashesLeft(status: TreeDiff.Status) -> Bool { status == .onlyLeft }

    private func trash(_ path: String, status: TreeDiff.Status) {
        guard let (left, right) = syncRoots else { return }
        let root = Self.trashesLeft(status: status) ? left : right
        confirm(S.t("ゴミ箱へ移しますか？", "Move to Trash?"),
                detail: S.t("「\(path)」をゴミ箱へ移します（Finder から戻せます）。", "“\(path)” will be moved to the Trash (you can restore it from Finder)."),
                button: S.t("ゴミ箱へ移す", "Move to Trash")) { [weak self] in
            do { try FolderSync.trash(relative: path, in: root); self?.onChanged?() }
            catch { self?.fail(error) }
        }
    }

    static func statusLabel(_ s: TreeDiff.Status) -> String {
        switch s {
        case .identical: return S.listSame
        case .changed:   return S.listChanged
        case .onlyLeft:  return S.onlyA
        case .onlyRight: return S.onlyB
        }
    }

    static func statusColor(_ s: TreeDiff.Status) -> NSColor {
        switch s {
        case .identical: return .secondaryLabelColor
        case .changed:   return NSColor(calibratedRed: 0.86, green: 0.60, blue: 0.10, alpha: 1)
        case .onlyLeft:  return .systemRed
        case .onlyRight: return .systemGreen
        }
    }
}

/// 行の右端の操作。選んだ行にだけ出る（常に並べない）。[→] 左を右へ、[←] 右を左へ、[ゴミ箱]。
@MainActor
final class ListActionCell: NSView {
    static let width: CGFloat = 84
    var onCopyRight: (() -> Void)?
    var onCopyLeft: (() -> Void)?
    var onTrash: (() -> Void)?
    private let toRight = NSButton()
    private let toLeft = NSButton()
    private let bin = NSButton()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let items: [(NSButton, String, String, Selector)] = [
            (toLeft, "arrow.left", S.menuApplyToLeft, #selector(tapLeft)),
            (toRight, "arrow.right", S.menuApplyToRight, #selector(tapRight)),
            (bin, "trash", S.t("ゴミ箱へ", "Move to Trash"), #selector(tapTrash)),
        ]
        var previous: NSLayoutXAxisAnchor = leadingAnchor
        for (b, symbol, tip, action) in items {
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
                .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
            b.imagePosition = .imageOnly
            b.isBordered = false
            b.contentTintColor = .secondaryLabelColor
            b.toolTip = tip
            b.target = self
            b.action = action
            b.translatesAutoresizingMaskIntoConstraints = false
            addSubview(b)
            b.leadingAnchor.constraint(equalTo: previous, constant: 4).isActive = true
            b.widthAnchor.constraint(equalToConstant: 24).isActive = true
            b.centerYAnchor.constraint(equalTo: centerYAnchor).isActive = true
            previous = b.trailingAnchor
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    func configure(copyToRight: Bool, copyToLeft: Bool, trash: Bool, trashTip: String) {
        toRight.isHidden = !copyToRight
        toLeft.isHidden = !copyToLeft
        bin.isHidden = !trash
        bin.toolTip = trashTip
    }

    @objc private func tapRight() { onCopyRight?() }
    @objc private func tapLeft() { onCopyLeft?() }
    @objc private func tapTrash() { onTrash?() }
}
