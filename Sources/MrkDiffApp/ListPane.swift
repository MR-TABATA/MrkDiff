import AppKit
import MrDiffCore

/// フォルダ同士・zip の中身の一覧。**どのファイルが違うか・片側にしか無いか**を 1 行 1 ファイルで。
/// 表は 1 つで、1 行を「左（名前・更新日時・サイズ）｜操作｜右（同じ）」に分けて、行をそろえる
/// （片側にしか無い行は、反対側が灰色の空欄。違うサイズ・新しい日時は青）。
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

    /// 左（名前・更新日時・サイズ）｜操作｜右（同じ）。1 つの表の中で、行をそろえる
    /// （片側にしか無い行は、反対側が灰色の空欄）。余白の列は、窓の見出し（左・右の名前）の位置に合わせるため。
    enum Column: String, CaseIterable {
        case padL, nameL, dateL, sizeL, gutter, padR, nameR, dateR, sizeR, padEnd
        var isName: Bool { self == .nameL || self == .nameR }
        var side: FolderFacts.Side? {
            switch self {
            case .nameL, .dateL, .sizeL: return .left
            case .nameR, .dateR, .sizeR: return .right
            default: return nil
            }
        }
    }
    /// 名前以外の列は、狭く（履歴パネルを出した窓は、一覧に約 800pt しか使えない。名前に、できるだけ残す）。
    static let padWidth: CGFloat = 12
    /// 左端の、チェックボックスの列の幅。
    static let checkWidth: CGFloat = 28
    static let dateWidth: CGFloat = 118
    static let sizeWidth: CGFloat = 66
    /// 更新日時・サイズの列を出すか（手元のフォルダ同士のときだけ。zip・ssh 先は、調べられない）。
    private var showsFacts = false
    /// 行ごとのサイズ・日時（見えている行だけ、必要になったときに調べて覚える）。
    private var factsCache: [String: FileFacts?] = [:]
    /// 前に選んでいた行（選択の見た目を、その 2 行だけ描き直すため）。
    private var lastSelectedRow: Int?
    /// チェックを入れた行（適用の対象）。パスで持つ（絞り込みで隠れても、残る）。
    private(set) var checked = Set<String>()
    private let applyBar = NSStackView()
    private let applyLabel = NSTextField(labelWithString: "")
    private let applyButton = NSButton(title: "", target: nil, action: nil)
    private let clearButton = NSButton(title: "", target: nil, action: nil)

    init(diff: TreeDiff, roots: (Endpoint, Endpoint)?, kind: ListKind, restoring: State? = nil) {
        self.diff = diff
        self.roots = roots
        self.kind = kind
        self.tree = FolderTree(rows: diff.rows)
        self.state = restoring ?? State(filter: .all, query: "", expanded: tree.defaultExpanded)
        self.spotOrder = tree.visibleRows(expanded: [], filter: .different, query: "").compactMap(\.diffIndex)
        super.init()
        if kind == .folder, let roots, case .local = roots.0, case .local = roots.1 { showsFacts = true }
        for c in Column.allCases {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(c.rawValue))
            col.headerCell.font = .systemFont(ofSize: 11, weight: .regular)
            col.headerCell.textColor = .secondaryLabelColor
            col.title = ""          // 余白・操作の列は、見出しを出さない（既定の「Field」を消す）
            col.resizingMask = []
            switch c {
            case .padL: col.width = Self.checkWidth
            case .padR: col.width = Self.padWidth
            case .padEnd: col.width = 14
            case .nameL, .nameR:
                col.title = S.t("名前", "Name")
                col.width = 240
                col.minWidth = 100
            case .dateL, .dateR:
                col.title = S.t("更新日時", "Modified")
                col.width = Self.dateWidth
                col.isHidden = !showsFacts
            case .sizeL, .sizeR:
                col.title = S.t("サイズ", "Size")
                col.width = Self.sizeWidth
                col.isHidden = !showsFacts
            case .gutter: col.width = ListActionCell.width
            }
            col.minWidth = min(col.minWidth, col.width)
            col.maxWidth = c == .nameL || c == .nameR ? 100_000 : col.width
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
        tableView.intercellSpacing = .zero
        tableView.style = .plain                         // 左右に約 16pt の余白が付く既定（インセット）をやめ、帯を端から端まで引く
        tableView.allowsMultipleSelection = false
        tableView.selectionHighlightStyle = .none        // 選んだ行は、セルが太い線で示す
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        tableView.headerView = NSTableHeaderView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        // 窓の幅が変わるたびに、左右の名前の列を、同じ幅に割り直す。
        scrollView.contentView.postsFrameChangedNotifications = true
        scrollView.postsFrameChangedNotifications = true
        for object in [scrollView, scrollView.contentView] as [NSView] {
            NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.fitColumns() }
            }
        }
        DispatchQueue.main.async { [weak self] in self?.fitColumns() }   // 窓に載ったあとの、最初の幅で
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
        buildApplyBar()
        for v in [bar, scrollView, applyBar] {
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
            scrollView.bottomAnchor.constraint(equalTo: applyBar.topAnchor),
            applyBar.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            applyBar.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            applyBar.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            applyBar.heightAnchor.constraint(equalToConstant: 34),
        ])
    }

    // MARK: - チェックして、まとめて適用

    /// 左端のチェックボックスと、下の「N 件をコピー」の帯。手元のフォルダ同士のときだけ出す（zip・ssh 先へは書かない）。
    private func buildApplyBar() {
        applyLabel.font = .systemFont(ofSize: 12)
        applyLabel.textColor = .secondaryLabelColor
        applyButton.title = S.t("適用…", "Apply…")
        applyButton.bezelStyle = .rounded
        applyButton.controlSize = .small
        applyButton.target = self
        applyButton.action = #selector(applyTapped)
        clearButton.title = S.t("チェックを外す", "Clear")
        clearButton.bezelStyle = .inline
        clearButton.controlSize = .small
        clearButton.target = self
        clearButton.action = #selector(clearChecks)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for v in [clearButton, applyLabel, spacer, applyButton] as [NSView] { applyBar.addArrangedSubview(v) }
        applyBar.orientation = .horizontal
        applyBar.spacing = 10
        applyBar.edgeInsets = NSEdgeInsets(top: 4, left: 12, bottom: 4, right: 12)
        applyBar.isHidden = syncRoots == nil
        refreshApplyBar()
    }

    /// その行を写す向き（チェックできるか）。ファイルで、手元のフォルダ同士で、向きが決まるとき。
    private func direction(for r: FolderTree.Row) -> FolderPlan.Direction? {
        guard syncRoots != nil, !r.isDirectory, r.status != .identical else { return nil }
        return FolderPlan.direction(status: r.status, left: facts(.left, r), right: facts(.right, r))
    }

    /// チェックした行の、写し方の一覧。
    func plannedItems() -> [FolderPlan.Item] {
        guard let (left, right) = syncRoots else { return [] }
        return diff.rows.filter { checked.contains($0.path) }.compactMap { row -> FolderPlan.Item? in
            let r = FolderTree.Row(path: row.path, name: (row.path as NSString).lastPathComponent, depth: 0, isDirectory: false,
                                   status: row.status, diffIndex: nil, isExpanded: false)
            guard let d = FolderPlan.direction(status: row.status, left: facts(.left, r), right: facts(.right, r)) else { return nil }
            let target = d == .leftToRight ? right : left
            let exists = (try? FolderSync.resolve(root: target, relative: row.path)).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            return FolderPlan.Item(path: row.path, direction: d, overwrites: exists)
        }
    }

    private func refreshApplyBar() {
        let n = plannedItems().count
        applyLabel.stringValue = n == 0 ? S.t("写す行に、チェックを入れてください", "Check the rows to copy")
                                        : S.t("\(n) 件をコピー", "\(n) item(s) to copy")
        applyButton.isEnabled = n > 0
        clearButton.isHidden = checked.isEmpty
    }

    /// チェックの入れ外し（できない行は、何もしない）。
    func toggleCheck(path: String) {
        guard let r = visible.first(where: { $0.path == path }), direction(for: r) != nil else {
            if checked.remove(path) != nil { refreshApplyBar() }
            return
        }
        if checked.contains(path) { checked.remove(path) } else { checked.insert(path) }
        if let row = visible.firstIndex(where: { $0.path == path }) {
            tableView.reloadData(forRowIndexes: IndexSet(integer: row), columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns))
        }
        refreshApplyBar()
    }

    @objc private func clearChecks() {
        checked.removeAll()
        tableView.reloadData()
        refreshApplyBar()
    }

    @objc private func applyTapped() {
        let items = plannedItems()
        guard !items.isEmpty, let (left, right) = syncRoots else { return }
        confirm(S.t("\(items.count) 件を適用しますか？", "Apply \(items.count) item(s)?"),
                detail: FolderPlan.summary(items), button: S.t("適用", "Apply")) { [weak self] in
            let failures = FolderPlan.execute(items, left: left, right: right)
            self?.checked.removeAll()
            self?.onChanged?()
            if !failures.isEmpty { self?.failMessage(failures.joined(separator: "\n")) }
        }
    }

    private func failMessage(_ text: String) {
        let alert = NSAlert()
        alert.messageText = S.t("写せなかったものがあります", "Some items could not be copied")
        alert.informativeText = text
        alert.alertStyle = .warning
        if let window = container.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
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
        lastSelectedRow = nil
        currentSpot = nil
    }

    /// 名前以外の列は固定。残りの幅を、左右の名前で、半分ずつ。
    func fitColumns() {
        let available = scrollView.contentView.bounds.width
        guard available > 0 else { return }
        let fixed = tableView.tableColumns.filter { !$0.isHidden && Column(rawValue: $0.identifier.rawValue)?.isName == false }
            .reduce(CGFloat(0)) { $0 + $1.width }
        let each = max(100, ((available - fixed) / 2).rounded(.down))
        for col in tableView.tableColumns where Column(rawValue: col.identifier.rawValue)?.isName == true { col.width = each }
        tableView.sizeToFit()
    }

    private func applySettings() {
        font = Settings.font(weight: .regular)
        tableView.rowHeight = (Settings.fontSize * 1.5).rounded()
        tableView.backgroundColor = Tint.base
        tableView.usesAlternatingRowBackgroundColors = false
        fitColumns()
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

    // 行の地は、各セルが自分で描く（選択の見た目も、セルが太い線で示す）。
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { nil }

    /// 一覧の色は、**青 1 色の濃淡**（Kaleidoscope と同じ）。行は、青みの白と、少し濃い淡青の交互。
    /// 「違う」行は、色を付けない（違いは、青い文字：新しい日時・違うサイズで示す）。
    /// 色が付くのは、片側にしか無い行だけ（追加＝緑、削除＝桃）。空欄は、地より少し明るい白。
    enum Tint {
        static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
            func rgb(_ v: UInt32) -> NSColor {
                NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
            }
            return NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? rgb(dark) : rgb(light)
            }
        }
        /// 偶数行＝地、奇数行＝縞。外観（明・暗）に従う。
        static let base = dynamic(light: 0xF4F8FD, dark: 0x1F2329)
        static let stripe = dynamic(light: 0xE9F0FB, dark: 0x262C35)
        static let removed = NSColor.systemRed.withAlphaComponent(0.11)
        static let added = NSColor.systemGreen.withAlphaComponent(0.13)
        /// 空欄（その側に、無い行）：地より少し明るい。
        static let ghost = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor.black.withAlphaComponent(0.16) : NSColor.white.withAlphaComponent(0.55)
        }
        /// 選んだ行：色味を変えず、暗くするだけ（青を重ねると、桃や緑の行が紫になる）。明るい外観は黒、暗い外観は白。
        static let selection = NSColor.labelColor.withAlphaComponent(0.10)
        /// 色の付いた行（追加・削除）は、縞に隠れて、交互に見えなくなる。奇数行は、色を濃くして、縞を保つ。
        static let oddBoost: CGFloat = 1.7
        static func alternating(_ color: NSColor, odd: Bool) -> NSColor {
            guard odd, color.alphaComponent < 1 else { return color }
            return color.withAlphaComponent(min(1, color.alphaComponent * oddBoost))
        }
    }

    /// 左右それぞれの、行の地の色。片側にしか無い行は、反対側が淡い灰色の空欄。
    /// ディレクトリは、空欄以外は塗らない（中身の違いは、ファイルの行で見る）。
    static func tints(for r: FolderTree.Row, odd: Bool = false) -> (left: NSColor?, right: NSColor?) {
        let ghost = Tint.alternating(Tint.ghost, odd: odd)
        func tint(present: Bool, side: FolderFacts.Side) -> NSColor? {
            guard present else { return ghost }
            guard !r.isDirectory else { return nil }
            switch (r.status, side) {
            case (.onlyLeft, .left): return Tint.alternating(Tint.removed, odd: odd)
            case (.onlyRight, .right): return Tint.alternating(Tint.added, odd: odd)
            default: return nil
            }
        }
        return (tint(present: r.hasLeft, side: .left), tint(present: r.hasRight, side: .right))
    }

    /// ファイルのサイズ・日時（手元のフォルダのときだけ。覚えておく）。
    private func facts(_ side: FolderFacts.Side, _ r: FolderTree.Row) -> FileFacts? {
        guard showsFacts, !r.isDirectory, let roots else { return nil }
        let key = (side == .left ? "L|" : "R|") + r.path
        if let cached = factsCache[key] { return cached }
        let endpoint = side == .left ? roots.0 : roots.1
        let loaded = endpoint.localURL.flatMap { FolderFacts.load($0.appendingPathComponent(r.path)) }
        factsCache[key] = .some(loaded)
        return loaded
    }

    private func gridCell(_ id: String) -> GridCellView {
        let cellID = NSUserInterfaceItemIdentifier(id)
        return (tableView.makeView(withIdentifier: cellID, owner: nil) as? GridCellView) ?? {
            let v = GridCellView(); v.identifier = cellID; return v
        }()
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn.flatMap({ Column(rawValue: $0.identifier.rawValue) }),
              visible.indices.contains(row) else { return nil }
        let r = visible[row]
        let selected = tableView.selectedRow == row
        if column == .gutter, selected { return actionCell(for: r, selected: true) }

        let tints = Self.tints(for: r, odd: row % 2 == 1)
        let leftFacts = facts(.left, r), rightFacts = facts(.right, r)
        let emphasis = FolderFacts.emphasis(left: leftFacts, right: rightFacts)
        let accent = NSColor.systemBlue

        var text = "", tint: NSColor? = nil, rightAligned = false, dim = false, bold = false, small = false
        var icon: NSImage?, disclosure: Bool?, symbol: NSImage?
        var textColor: NSColor?, leading: CGFloat = 6
        switch column {
        case .nameL, .nameR:
            let isLeft = column == .nameL
            tint = isLeft ? tints.left : tints.right
            if isLeft ? r.hasLeft : r.hasRight {
                text = r.name       // 普段は太字にしない（フォルダは、青いアイコンで区別する）
                bold = selected     // 選んだ行は、背景の色でなく、名前の太字で示す（状態の色と混ざって、紫にならない）
                leading = 8 + CGFloat(r.depth) * 16
                disclosure = r.isDirectory ? r.isExpanded : nil
                icon = Self.icon(for: r)
            }
        case .dateL, .dateR:
            let isLeft = column == .dateL
            tint = isLeft ? tints.left : tints.right
            if let date = (isLeft ? leftFacts : rightFacts)?.date {
                text = FolderFacts.dateText(date)
                small = true
                dim = true
                if emphasis.newerDate == (isLeft ? .left : .right) { textColor = accent; dim = false }
            }
        case .sizeL, .sizeR:
            let isLeft = column == .sizeL
            tint = isLeft ? tints.left : tints.right
            rightAligned = true
            if let size = (isLeft ? leftFacts : rightFacts)?.size {
                text = FolderFacts.sizeText(size)
                small = true
                dim = true
                if emphasis.sizeDiffers { textColor = accent; dim = false }
            }
        case .gutter:
            // 選ばれていない行は、静かな記号だけ（操作は、選んだ行に出る）。
            if let name = Self.statusSymbol(r.status, isDirectory: r.isDirectory) {
                symbol = GridCellView.symbolImage(name, pointSize: 10, weight: .semibold,
                                                  color: NSColor.secondaryLabelColor.withAlphaComponent(0.55))
            }
        case .padL:
            tint = tints.left            // 余白の列にも、その側の色を通す（色の帯が、端から始まる）
            // 左端のチェックボックス：写せる行だけ（向きが決まる・手元のフォルダ）。チェック済みは、青い印。
            if direction(for: r) != nil {
                let on = checked.contains(r.path)
                symbol = GridCellView.symbolImage(on ? "checkmark.square.fill" : "square", pointSize: 13, weight: .regular,
                                                  color: on ? .controlAccentColor : NSColor.secondaryLabelColor.withAlphaComponent(0.7))
            }
        case .padR, .padEnd: tint = tints.right
        }
        let cell = gridCell("list-grid")
        // 縦線は引かない（行の帯を分断して、ごちゃつく）。左右は、真ん中の列で分かれる。
        let separator = false
        cell.configureMerge(text: text, tint: tint, edgeColor: nil, top: false, bottom: false,
                            rightAligned: rightAligned, dim: dim, current: false, leading: leading, bold: bold, textColor: textColor,
                            thinEmphasis: true, small: small, systemText: true, icon: icon, disclosure: disclosure, symbol: symbol,
                            separator: separator, selectionFill: nil,
                            stripe: row % 2 == 1 ? Tint.stripe : Tint.base)
        cell.toolTip = column == .gutter ? Self.statusLabel(r.status) : nil
        return cell
    }

    /// 状態の記号（操作が出ていない行）。ファイルを持っている側から、空の側へ向く三角（「写すなら、この向き」）。
    /// 違うものは左右の矢印。同じものとディレクトリは、何も出さない。
    static func statusSymbol(_ s: TreeDiff.Status, isDirectory: Bool) -> String? {
        if isDirectory { return nil }
        switch s {
        case .identical: return nil
        case .changed: return "arrow.left.arrow.right"
        case .onlyLeft: return "arrowtriangle.right.fill"
        case .onlyRight: return "arrowtriangle.left.fill"
        }
    }

    /// 行のアイコン：フォルダは青、ファイルは、種類に応じた絵（拡張子から）。
    private static var iconCache: [String: NSImage] = [:]
    static func icon(for r: FolderTree.Row) -> NSImage? {
        let key = r.isDirectory ? "/dir" : (r.name as NSString).pathExtension.lowercased()
        if let cached = iconCache[key] { return cached }
        let image: NSImage
        if r.isDirectory {
            image = GridCellView.symbolImage("folder.fill", pointSize: 13, color: NSColor.systemBlue.withAlphaComponent(0.75)) ?? NSImage()
        } else {
            image = GridCellView.symbolImage("doc", pointSize: 13, color: NSColor.secondaryLabelColor) ?? NSImage()
        }
        iconCache[key] = image
        return image
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        if !selectingProgrammatically, tableView.selectedRow >= 0 {
            let r = visible[tableView.selectedRow]
            if let i = r.diffIndex, let spot = spotOrder.firstIndex(of: i) { currentSpot = spot }
        }
        refreshActionCells()
    }

    /// ディレクトリの行は、クリックで開閉する。
    @objc private func clickRow(_ sender: Any?) {
        let row = tableView.clickedRow
        // 左端の列（チェックボックス）：チェックの入れ外し。行の選択や、開閉は、動かさない。
        if visible.indices.contains(row), tableView.clickedColumn >= 0,
           tableView.tableColumns[tableView.clickedColumn].identifier.rawValue == Column.padL.rawValue {
            toggleCheck(path: visible[row].path)
            return
        }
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

    /// 選択が動いたとき、前の行と今の行の 2 行だけを描き直す（全行は、描き直さない）。
    private func refreshActionCells() {
        var rows = IndexSet()
        if let old = lastSelectedRow, visible.indices.contains(old) { rows.insert(old) }
        let now = tableView.selectedRow
        if now >= 0, visible.indices.contains(now) { rows.insert(now) }
        lastSelectedRow = now >= 0 ? now : nil
        guard !rows.isEmpty else { return }
        tableView.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integersIn: 0..<tableView.numberOfColumns))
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
    /// 同時に出るのは最大 2 つ（左だけ＝[→]とゴミ箱、違う＝[←][→]、右だけ＝[←]とゴミ箱）。
    /// 幅は、テキスト比較の背骨（40pt）と同じ。ボタンは 2 つで、隙間なしに収める。
    static let width: CGFloat = 40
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
        for (b, symbol, tip, action) in items {
            b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
            b.imagePosition = .imageOnly
            b.isBordered = false
            b.contentTintColor = .secondaryLabelColor
            b.toolTip = tip
            b.target = self
            b.action = action
            b.translatesAutoresizingMaskIntoConstraints = false
            b.widthAnchor.constraint(equalToConstant: 19).isActive = true
        }
        // 出ているものだけを、中央に寄せる（隠したボタンは、場所を取らない）。
        let stack = NSStackView(views: [toLeft, toRight, bin])
        stack.orientation = .horizontal
        stack.spacing = 0
        stack.detachesHiddenViews = true
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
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
