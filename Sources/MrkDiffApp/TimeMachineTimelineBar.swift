import AppKit
import CryptoKit

/// 画面上部に表示される Diff Time Machine のタイムライン操作バー。
/// スライダーを動かすだけで、その時点のファイル内容との差分へリアルタイムに切り替わる。
@MainActor
final class TimeMachineTimelineBar: NSView {

    var onSnapshotSelected: ((TimeMachineStore.SnapshotItem?, URL) -> Void)?
    var onRestore: ((TimeMachineStore.SnapshotItem, URL) -> Void)?
    var onClose: (() -> Void)?
    var onToggleShowAllLines: ((Bool) -> Void)?

    private(set) var showsAllLines: Bool = true

    private var urlA: URL?
    private var urlB: URL?
    /// 版が 1 つも無いときの文言。履歴に残さない種類（Terraform）では、その理由を出す。
    var emptyMessage = S.timeMachineEmpty
    private var activeURL: URL? {
        didSet { reloadSnapshots() }
    }

    /// 時系列順（古い順: index 0 = 最古、index (count-1) = 直近の過去スナップショット）
    private var chronologicalSnapshots: [TimeMachineStore.SnapshotItem] = []

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Time Machine")
    private let filePicker = NSPopUpButton()
    private let prevButton = NSButton()
    private let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let nextButton = NSButton()
    private let statusLabel = NSTextField(labelWithString: "")
    private let showAllCheckbox = NSButton(checkboxWithTitle: S.timeMachineShowAll, target: nil, action: nil)
    private let restoreButton = NSButton(title: S.timeMachineRestore, target: nil, action: nil)
    private let closeButton = NSButton(title: S.timeMachineClose, target: nil, action: nil)

    init() {
        super.init(frame: .zero)
        buildLayout()
        setupActions()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    /// 表示する対象 URL を更新し、スナップショットを読み直す。
    func configure(urlA: URL?, urlB: URL?) {
        self.urlA = urlA
        self.urlB = urlB

        filePicker.removeAllItems()
        var countA = 0
        var countB = 0
        if let a = urlA {
            countA = TimeMachineStore.shared.snapshots(for: a).count
            filePicker.addItem(withTitle: S.left + ": " + a.lastPathComponent)
            filePicker.lastItem?.representedObject = a
        }
        if let b = urlB {
            countB = TimeMachineStore.shared.snapshots(for: b).count
            filePicker.addItem(withTitle: S.right + ": " + b.lastPathComponent)
            filePicker.lastItem?.representedObject = b
        }

        // スナップショットが存在する側を優先して初期選択する
        if countA == 0 && countB > 0 {
            filePicker.selectItem(at: 1)
            activeURL = urlB
        } else {
            filePicker.selectItem(at: 0)
            activeURL = urlA ?? urlB
        }
    }

    private func reloadSnapshots() {
        guard let url = activeURL else {
            chronologicalSnapshots = []
            updateSliderUI()
            return
        }

        // snapshots(for:) は新しい順（DESC）なので、タイムライン（左が過去、右が現在）用に反転
        let list = TimeMachineStore.shared.snapshots(for: url)
        var snapshots = Array(list.reversed())

        // 最新のスナップショットが現在のファイル内容と同一である場合、
        // スライダーの「現在（最新）」枠と重複するため除外する（最後から2つ目と最後の見え方が重複するのを防ぐ）
        if let currentData = try? Data(contentsOf: url) {
            let currentHash = SHA256.hash(data: currentData).map { String(format: "%02x", $0) }.joined()
            if let last = snapshots.last, last.hash == currentHash {
                snapshots.removeLast()
            }
        }

        chronologicalSnapshots = snapshots

        updateSliderUI()
    }

    private func updateSliderUI() {
        guard let url = activeURL else {
            slider.isEnabled = false
            slider.numberOfTickMarks = 0
            statusLabel.stringValue = emptyMessage
            restoreButton.isEnabled = false
            return
        }

        let count = chronologicalSnapshots.count
        if count == 0 {
            slider.isEnabled = false
            slider.numberOfTickMarks = 0
            prevButton.isEnabled = false
            nextButton.isEnabled = false
            statusLabel.stringValue = emptyMessage
            restoreButton.isEnabled = false
            onSnapshotSelected?(nil, url)
            return
        }

        // 目盛り数は 過去スナップショット数 + 現在(最新) 1つ
        // 0 ... (count - 1): 過去スナップショット
        // count: 現在（最新）
        slider.isEnabled = true
        slider.minValue = 0
        slider.maxValue = Double(count)
        slider.numberOfTickMarks = count + 1
        slider.allowsTickMarkValuesOnly = true

        // 過去スナップショットがある場合は直近の過去（count - 1）を初期選択し、差分プレビューを即座に見せる
        slider.doubleValue = Double(max(0, count - 1))
        sliderPositionChanged(slider)
    }

    private func buildLayout() {
        wantsLayer = true
        layer?.backgroundColor = NSColor.windowBackgroundColor.withAlphaComponent(0.95).cgColor

        iconView.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: "Time Machine")
        iconView.contentTintColor = .systemBlue
        iconView.symbolConfiguration = .init(pointSize: 14, weight: .semibold)
        iconView.widthAnchor.constraint(equalToConstant: 20).isActive = true
        iconView.heightAnchor.constraint(equalToConstant: 20).isActive = true

        titleLabel.font = .boldSystemFont(ofSize: 12)
        titleLabel.textColor = .labelColor

        filePicker.controlSize = .small
        filePicker.font = .systemFont(ofSize: 11)

        prevButton.bezelStyle = .accessoryBar
        prevButton.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Previous Snapshot")
        prevButton.imagePosition = .imageOnly
        prevButton.controlSize = .small
        prevButton.widthAnchor.constraint(equalToConstant: 22).isActive = true
        prevButton.heightAnchor.constraint(equalToConstant: 22).isActive = true
        prevButton.toolTip = S.t("1つ前のスナップショット (◀︎)", "Previous snapshot (◀︎)")

        slider.controlSize = .small
        slider.isContinuous = true
        slider.widthAnchor.constraint(greaterThanOrEqualToConstant: 160).isActive = true

        nextButton.bezelStyle = .accessoryBar
        nextButton.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: "Next Snapshot")
        nextButton.imagePosition = .imageOnly
        nextButton.controlSize = .small
        nextButton.widthAnchor.constraint(equalToConstant: 22).isActive = true
        nextButton.heightAnchor.constraint(equalToConstant: 22).isActive = true
        nextButton.toolTip = S.t("1つ次のスナップショット (▶︎)", "Next snapshot (▶︎)")

        statusLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 220).isActive = true

        showAllCheckbox.controlSize = .small
        showAllCheckbox.font = .systemFont(ofSize: 11)
        showAllCheckbox.state = showsAllLines ? .on : .off

        restoreButton.controlSize = .small
        restoreButton.bezelStyle = .rounded
        restoreButton.font = .systemFont(ofSize: 11)

        closeButton.controlSize = .small
        closeButton.bezelStyle = .rounded
        closeButton.font = .systemFont(ofSize: 11)

        let stack = NSStackView(views: [
            iconView,
            titleLabel,
            filePicker,
            prevButton,
            slider,
            nextButton,
            statusLabel,
            showAllCheckbox,
            NSBox.spacer(6),
            restoreButton,
            closeButton
        ])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        // 下線セパレータ
        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 38),

            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),

            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    private func setupActions() {
        filePicker.target = self
        filePicker.action = #selector(filePicked(_:))

        prevButton.target = self
        prevButton.action = #selector(prevTapped(_:))

        slider.target = self
        slider.action = #selector(sliderPositionChanged(_:))

        nextButton.target = self
        nextButton.action = #selector(nextTapped(_:))

        showAllCheckbox.target = self
        showAllCheckbox.action = #selector(showAllToggled(_:))

        restoreButton.target = self
        restoreButton.action = #selector(restoreTapped(_:))

        closeButton.target = self
        closeButton.action = #selector(closeTapped(_:))
    }

    @objc private func prevTapped(_ sender: NSButton) {
        let current = slider.doubleValue.rounded()
        if current > slider.minValue {
            slider.doubleValue = current - 1
            sliderPositionChanged(slider)
        }
    }

    @objc private func nextTapped(_ sender: NSButton) {
        let current = slider.doubleValue.rounded()
        if current < slider.maxValue {
            slider.doubleValue = current + 1
            sliderPositionChanged(slider)
        }
    }

    @objc private func showAllToggled(_ sender: NSButton) {
        showsAllLines = sender.state == .on
        onToggleShowAllLines?(showsAllLines)
        sliderPositionChanged(slider)
    }

    /// 現在選択されているスナップショットを再通知する
    func refreshCurrentSnapshot() {
        sliderPositionChanged(slider)
    }

    @objc private func filePicked(_ sender: NSPopUpButton) {
        activeURL = sender.selectedItem?.representedObject as? URL
    }

    @objc private func sliderPositionChanged(_ sender: NSSlider) {
        let index = Int(sender.doubleValue.rounded())
        let count = chronologicalSnapshots.count

        guard let url = activeURL else { return }

        prevButton.isEnabled = index > 0
        nextButton.isEnabled = index < count

        if index >= count {
            // 現在（最新）
            statusLabel.stringValue = "● " + S.timeMachineCurrent
            statusLabel.textColor = .systemGreen
            restoreButton.isEnabled = false
            onSnapshotSelected?(nil, url)
        } else if index >= 0 && index < count {
            let item = chronologicalSnapshots[index]
            let timeStr = Self.dateFormatter.string(from: item.timestamp)

            statusLabel.stringValue = "[\(index + 1)/\(count)] \(timeStr) (\(item.summary))"
            statusLabel.textColor = .labelColor
            restoreButton.isEnabled = true
            onSnapshotSelected?(item, url)
        }
    }

    @objc private func restoreTapped(_ sender: NSButton) {
        let index = Int(slider.doubleValue.rounded())
        guard index >= 0 && index < chronologicalSnapshots.count, let url = activeURL else { return }
        let snapshot = chronologicalSnapshots[index]

        let alert = NSAlert()
        alert.messageText = S.timeMachineRestore
        alert.informativeText = S.t(
            "\(url.lastPathComponent) をこの時点 (\(snapshot.summary)) の状態に書き戻しますか？",
            "Restore \(url.lastPathComponent) to this point (\(snapshot.summary))?"
        )
        alert.addButton(withTitle: S.timeMachineRestore)
        alert.addButton(withTitle: S.cancel)

        if alert.runModal() == .alertFirstButtonReturn {
            onRestore?(snapshot, url)
        }
    }

    @objc private func closeTapped(_ sender: NSButton) {
        onClose?()
    }
}
