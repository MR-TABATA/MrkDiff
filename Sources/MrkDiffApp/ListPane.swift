import AppKit
import MrDiffCore

/// フォルダ同士・zip の中身・JSON/YAML の構造差分を 1 行 1 項目で並べる一覧。
/// **どこが違うか・片側にしか無いか**を、パスと状態の 2 列で見せる。
///
/// 判定は公開コア（`TreeDiff`。フォルダ／zip の指紋は `RemoteTree.local` / `ZipArchive`、
/// JSON/YAML は `StructuredDiff` を `TreeDiff.Row` の形へ写したもの ── `structuredRows` を見る）。
/// ここは行に並べて色を付けるだけ。フォルダなら行をダブルクリックでその 2 本を新しい窓で開く
/// ── 「どこが」から「そこの中のどこが」へ 1 手で降りる。zip の中身と JSON/YAML の項目は
/// 開く相手が無いので、ダブルクリックは効かない（一覧まで）。
enum ListKind { case folder, archive, structured }

@MainActor
final class ListPane: NSObject, NSTableViewDataSource, NSTableViewDelegate, DiffPane {

    let tableView = NSTableView()
    let scrollView = NSScrollView()
    var view: NSView { scrollView }

    let diff: TreeDiff
    /// 同じでない行だけを並べる（同じ行は数だけ要約に出す）。添字は `diff.rows` のもの。
    private let shown: [Int]
    /// フォルダのとき、行の 2 本を開くための根。zip・JSON/YAML なら nil。
    private let roots: (URL, URL)?
    private let kind: ListKind
    /// 行のダブルクリックで、その 2 本を開く（窓が差す）。
    var onOpenPair: ((URL, URL) -> Void)?
    private var currentSpot: Int?
    private var selectingProgrammatically = false

    private var font = NSFont.monospacedSystemFont(ofSize: Settings.fontSize, weight: .regular)

    enum Column: String, CaseIterable { case status, path }

    init(diff: TreeDiff, roots: (URL, URL)?, kind: ListKind) {
        self.diff = diff
        self.roots = roots
        self.kind = kind
        self.shown = diff.rows.indices.filter { diff.rows[$0].status != .identical }
        super.init()
        for c in Column.allCases {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(c.rawValue))
            switch c {
            case .status:
                col.title = ""
                col.width = 110
                col.minWidth = 110
                col.resizingMask = []
            case .path:
                col.title = S.listPath
                col.minWidth = 200
                col.resizingMask = .autoresizingMask
            }
            tableView.addTableColumn(col)
        }
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(openRow(_:))
        applySettings()
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySettings() }
        }
        tableView.intercellSpacing = NSSize(width: 6, height: 0)
        tableView.allowsMultipleSelection = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.headerView = NSTableHeaderView()
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
    }

    private func applySettings() {
        font = .monospacedSystemFont(ofSize: Settings.fontSize, weight: .regular)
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
        shown.map { i in
            let r = diff.rows[i]
            return "\(Self.statusLabel(r.status))  \(r.path.isEmpty ? S.listRootPath : r.path)"
        }
    }

    func reveal(spot index: Int) {
        guard shown.indices.contains(index) else { return }
        currentSpot = index
        selectingProgrammatically = true
        tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        tableView.scrollRowToCenter(index)
        selectingProgrammatically = false
    }

    func revealNextSpot() -> Int? {
        let next = (currentSpot ?? tableView.topVisibleRow - 1) + 1
        guard next < shown.count else { return nil }
        reveal(spot: next)
        return next
    }

    func revealPreviousSpot() -> Int? {
        let prev = (currentSpot ?? tableView.topVisibleRow) - 1
        guard prev >= 0 else { return nil }
        reveal(spot: prev)
        return prev
    }

    // MARK: - 表

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        tableView.makeRowView("list-row") { OutlineRowView() }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn.flatMap({ Column(rawValue: $0.identifier.rawValue) }) else { return nil }
        let r = diff.rows[shown[row]]
        let cell = tableView.makeLabelCell(NSUserInterfaceItemIdentifier("list-" + column.rawValue), font: font)
        switch column {
        case .status:
            cell.stringValue = Self.statusLabel(r.status)
            cell.textColor = Self.statusColor(r.status)
        case .path:
            cell.stringValue = r.path.isEmpty ? S.listRootPath : r.path
            cell.textColor = .labelColor
        }
        cell.font = font
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !selectingProgrammatically, tableView.selectedRow >= 0 else { return }
        currentSpot = tableView.selectedRow
    }

    /// ダブルクリック：フォルダなら、その 2 本を開く。片側にしか無いものは開けない（相手が無い）。
    @objc private func openRow(_ sender: Any?) {
        guard let roots, tableView.clickedRow >= 0 else { return }
        let r = diff.rows[shown[tableView.clickedRow]]
        guard r.status == .changed else { NSSound.beep(); return }
        onOpenPair?(roots.0.appendingPathComponent(r.path), roots.1.appendingPathComponent(r.path))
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
