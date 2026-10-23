import AppKit

/// 過去のスナップショットを選択して現在ファイルと比較するためのシート。
@MainActor
final class TimeMachineSheetController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    private let urlA: URL?
    private let urlB: URL?
    private let onCompare: (URL, URL) -> Void

    private var activeURL: URL? {
        didSet { reloadSnapshots() }
    }
    private var snapshots: [TimeMachineStore.SnapshotItem] = []

    private let filePicker = NSPopUpButton()
    private let tableView = NSTableView()
    private let emptyLabel = NSTextField(labelWithString: S.timeMachineEmpty)
    private let compareButton = NSButton(title: S.timeMachineCompareButton, target: nil, action: nil)
    private let cancelButton = NSButton(title: S.cancel, target: nil, action: nil)

    init(urlA: URL?, urlB: URL?, onCompare: @escaping (URL, URL) -> Void) {
        self.urlA = urlA
        self.urlB = urlB
        self.onCompare = onCompare

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 380),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = S.timeMachineTitle
        super.init(window: window)

        buildLayout()
        setupTargets()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private func setupTargets() {
        if let a = urlA {
            filePicker.addItem(withTitle: S.left + ": " + a.lastPathComponent)
            filePicker.lastItem?.representedObject = a
        }
        if let b = urlB {
            filePicker.addItem(withTitle: S.right + ": " + b.lastPathComponent)
            filePicker.lastItem?.representedObject = b
        }
        filePicker.target = self
        filePicker.action = #selector(fileChanged(_:))

        activeURL = urlA ?? urlB
    }

    @objc private func fileChanged(_ sender: NSPopUpButton) {
        activeURL = sender.selectedItem?.representedObject as? URL
    }

    private func reloadSnapshots() {
        guard let url = activeURL else {
            snapshots = []
            tableView.reloadData()
            updateUI()
            return
        }
        snapshots = TimeMachineStore.shared.snapshots(for: url)
        tableView.reloadData()
        if !snapshots.isEmpty {
            tableView.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        }
        updateUI()
    }

    private func updateUI() {
        let hasItems = !snapshots.isEmpty
        emptyLabel.isHidden = hasItems
        compareButton.isEnabled = hasItems && tableView.selectedRow >= 0
    }

    private func buildLayout() {
        guard let content = window?.contentView else { return }

        let titleLabel = NSTextField(labelWithString: S.timeMachineTitle)
        titleLabel.font = .boldSystemFont(ofSize: 15)

        let targetLabel = NSTextField(labelWithString: S.timeMachineTargetFile)

        let targetRow = NSStackView(views: [targetLabel, filePicker])
        targetRow.orientation = .horizontal
        targetRow.spacing = 8

        // テーブルビュー構築
        let colDate = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("date"))
        colDate.title = S.timeMachineDate
        colDate.width = 170

        let colDesc = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("desc"))
        colDesc.title = S.timeMachineOperation
        colDesc.width = 240

        let colSize = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("size"))
        colSize.title = S.timeMachineSize
        colSize.width = 90

        tableView.addTableColumn(colDate)
        tableView.addTableColumn(colDesc)
        tableView.addTableColumn(colSize)
        tableView.headerView = NSTableHeaderView()
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(compareTapped)
        tableView.usesAlternatingRowBackgroundColors = true

        let scroll = NSScrollView()
        scroll.documentView = tableView
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder

        emptyLabel.alignment = .center
        emptyLabel.textColor = .secondaryLabelColor

        compareButton.target = self
        compareButton.action = #selector(compareTapped)
        compareButton.keyEquivalent = "\r"

        cancelButton.target = self
        cancelButton.action = #selector(cancelTapped)
        cancelButton.keyEquivalent = "\u{1b}"

        let buttonRow = NSStackView(views: [cancelButton, compareButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 12

        for v in [titleLabel, targetRow, scroll, emptyLabel, buttonRow] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),

            targetRow.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 14),
            targetRow.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),

            scroll.topAnchor.constraint(equalTo: targetRow.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            scroll.bottomAnchor.constraint(equalTo: buttonRow.topAnchor, constant: -16),

            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),

            buttonRow.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            buttonRow.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
        ])
    }

    // MARK: - NSTableViewDataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        snapshots.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < snapshots.count, let col = tableColumn else { return nil }
        let item = snapshots[row]

        let identifier = NSUserInterfaceItemIdentifier("cell_\(col.identifier.rawValue)")
        var textCell = tableView.makeView(withIdentifier: identifier, owner: self) as? NSTextField
        if textCell == nil {
            textCell = NSTextField(labelWithString: "")
            textCell?.identifier = identifier
        }

        switch col.identifier.rawValue {
        case "date":
            textCell?.stringValue = Self.dateFormatter.string(from: item.timestamp)
            textCell?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        case "desc":
            textCell?.stringValue = item.summary
            textCell?.font = .systemFont(ofSize: 12)
        case "size":
            textCell?.stringValue = S.fmt(Int(item.sizeBytes)) + " B"
            textCell?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            textCell?.alignment = .right
        default:
            break
        }
        return textCell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updateUI()
    }

    // MARK: - アクション

    @objc private func cancelTapped() {
        guard let window else { return }
        window.sheetParent?.endSheet(window, returnCode: .cancel)
    }

    @objc private func compareTapped() {
        let row = tableView.selectedRow
        guard row >= 0, row < snapshots.count, let targetURL = activeURL else { return }
        let snapshot = snapshots[row]

        guard let blob = try? TimeMachineStore.shared.fetchBlob(hash: snapshot.hash) else {
            NSSound.beep()
            return
        }

        do {
            let exportedURL = try TimeMachineScratch.exportSnapshot(
                data: blob,
                originalURL: targetURL,
                timestamp: snapshot.timestamp
            )
            guard let window else { return }
            window.sheetParent?.endSheet(window, returnCode: .OK)
            // 過去スナップショット（左）と現在のファイル（右）を比較
            onCompare(exportedURL, targetURL)
        } catch {
            NSSound.beep()
        }
    }
}
