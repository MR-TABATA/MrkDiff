import AppKit
import UniformTypeIdentifiers

/// 設定の窓（⌘,）。項目は Settings にあるものだけ。
@MainActor
final class PreferencesWindowController: NSWindowController {

    private let fontSize = NSPopUpButton()
    private let fontName = NSPopUpButton()
    private let bytesPerRow = NSPopUpButton()
    private let imageMode = NSPopUpButton()
    private let tolerance = NSSlider(value: 0, minValue: 0, maxValue: 64, target: nil, action: nil)
    private let toleranceLabel = NSTextField(labelWithString: "")
    private let highlight = NSButton(checkboxWithTitle: S.highlightDifferences, target: nil, action: nil)
    private let ignoreWhitespace = NSButton(checkboxWithTitle: S.prefsIgnoreWhitespace, target: nil, action: nil)
    private let showInvisibles = NSButton(checkboxWithTitle: S.prefsShowInvisibles, target: nil, action: nil)
    private let textLayout = NSPopUpButton(frame: .zero, pullsDown: false)
    private let forceTextField = NSTextField()
    private let themePopup = NSPopUpButton()
    private let sample = NSTextField(labelWithString: "AaBbYy 0123 ()=>{} 日本語ログ")
    private let customText = NSColorWell()
    private let customBackground = NSColorWell()
    private var customRow: NSStackView!
    private let editorLabel = NSTextField(labelWithString: "")
    private let editorChoose = NSButton(title: S.prefsChooseEditor, target: nil, action: nil)
    private let editorReset = NSButton(title: S.prefsResetEditor, target: nil, action: nil)
    private let hexEditorLabel = NSTextField(labelWithString: "")
    private let hexEditorChoose = NSButton(title: S.prefsChooseEditor, target: nil, action: nil)
    private let hexEditorReset = NSButton(title: S.prefsResetEditor, target: nil, action: nil)
    private let timeMachineEnabled = NSButton(checkboxWithTitle: S.prefsTimeMachineEnable, target: nil, action: nil)
    private let timeMachineMaxFileSize = NSPopUpButton()
    private let timeMachineRetention = NSPopUpButton()
    private let timeMachineUsageLabel = NSTextField(labelWithString: "")
    private let timeMachinePurgeButton = NSButton(title: S.prefsTimeMachinePurgeNow, target: nil, action: nil)
    private let gitIntegration = GitIntegrationPane()

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 720),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = S.prefsTitle
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildLayout()
        load()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    func show() {
        load()
        guard let window else { return }
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }

    private func load() {
        fontSize.selectItem(withTitle: "\(Int(Settings.fontSize))")
        fontName.selectItem(withTitle: Settings.fontName ?? S.prefsSystemDefault)
        if fontName.indexOfSelectedItem < 0 { fontName.selectItem(at: 0) }
        sample.font = Settings.font(weight: .regular)
        bytesPerRow.selectItem(withTitle: "\(Settings.bytesPerRow)")
        let modeIndex: Int
        switch Settings.imageMode { case .sideBySide: modeIndex = 0; case .onion: modeIndex = 1; case .swipe: modeIndex = 2 }
        imageMode.selectItem(at: modeIndex)
        tolerance.integerValue = Settings.imageTolerance
        toleranceLabel.stringValue = Settings.imageTolerance == 0 ? S.toleranceExact : "±\(Settings.imageTolerance)"
        highlight.state = Settings.imageHighlight ? .on : .off
        ignoreWhitespace.state = Settings.ignoreWhitespace ? .on : .off
        showInvisibles.state = Settings.showInvisibles ? .on : .off
        textLayout.selectItem(at: TextLayout.allCases.firstIndex(of: Settings.textLayout) ?? 0)
        forceTextField.stringValue = Settings.forceTextExtensionsRaw
        themePopup.selectItem(at: ThemePreset.allCases.firstIndex(of: Theme.preset) ?? 0)
        let t = Theme.current()
        sample.textColor = t.text
        sample.backgroundColor = t.background
        customRow.isHidden = Theme.preset != .custom
        customText.color = Theme.customText
        customBackground.color = Theme.customBackground
        editorLabel.stringValue = Settings.textEditorDisplayName ?? S.prefsSystemDefault
        editorReset.isEnabled = Settings.textEditorURL != nil
        hexEditorLabel.stringValue = Settings.hexEditorDisplayName ?? S.prefsNotSet
        hexEditorReset.isEnabled = Settings.hexEditorURL != nil

        timeMachineEnabled.state = Settings.timeMachineEnabled ? .on : .off
        timeMachineMaxFileSize.isEnabled = Settings.timeMachineEnabled
        timeMachineRetention.isEnabled = Settings.timeMachineEnabled
        timeMachinePurgeButton.isEnabled = true

        let currentSize = Settings.timeMachineMaxFileSize
        if let idx = Settings.timeMachineMaxFileSizeChoices.firstIndex(of: currentSize) {
            timeMachineMaxFileSize.selectItem(at: idx)
        }

        let currentDays = Settings.timeMachineRetentionDays
        if let idx = Settings.timeMachineRetentionDaysChoices.firstIndex(of: currentDays) {
            timeMachineRetention.selectItem(at: idx)
        }

        updateTimeMachineUsage()
    }

    private func updateTimeMachineUsage() {
        let bytes = TimeMachineStore.shared.databaseSizeBytes()
        timeMachineUsageLabel.stringValue = S.fmt(Int(bytes)) + " B"
    }

    @objc private func themePicked(_ s: NSPopUpButton) {
        Theme.preset = ThemePreset.allCases[max(0, s.indexOfSelectedItem)]
        load()
    }
    @objc private func customTextPicked(_ w: NSColorWell) { Theme.setCustom(text: w.color); load() }
    @objc private func customBackgroundPicked(_ w: NSColorWell) { Theme.setCustom(background: w.color); load() }

    @objc private func fontSizeChanged(_ s: NSPopUpButton) {
        Settings.fontSize = CGFloat(Int(s.titleOfSelectedItem ?? "11") ?? 11)
        sample.font = Settings.font(weight: .regular)
    }
    @objc private func fontNameChanged(_ s: NSPopUpButton) {
        let title = s.titleOfSelectedItem
        Settings.fontName = (title == nil || title == S.prefsSystemDefault) ? nil : title
        sample.font = Settings.font(weight: .regular)
    }
    @objc private func bytesPerRowChanged(_ s: NSPopUpButton) { Settings.bytesPerRow = Int(s.titleOfSelectedItem ?? "16") ?? 16 }
    @objc private func imageModeChanged(_ s: NSPopUpButton) {
        Settings.imageMode = [ImageCanvas.Mode.sideBySide, .onion, .swipe][max(0, s.indexOfSelectedItem)]
    }
    @objc private func toleranceChanged(_ s: NSSlider) {
        Settings.imageTolerance = Int(s.doubleValue.rounded())
        toleranceLabel.stringValue = Settings.imageTolerance == 0 ? S.toleranceExact : "±\(Settings.imageTolerance)"
    }
    @objc private func highlightChanged(_ s: NSButton) { Settings.imageHighlight = s.state == .on }
    @objc private func ignoreWhitespaceChanged(_ s: NSButton) { Settings.ignoreWhitespace = s.state == .on }
    @objc private func showInvisiblesChanged(_ s: NSButton) { Settings.showInvisibles = s.state == .on }
    @objc private func textLayoutChanged(_ s: NSPopUpButton) {
        Settings.textLayout = TextLayout.allCases[max(0, s.indexOfSelectedItem)]
    }
    @objc private func forceTextChanged(_ s: NSTextField) { Settings.forceTextExtensionsRaw = s.stringValue }

    @objc private func chooseEditorTapped() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.title = S.chooseEditorTitle
        panel.message = S.chooseEditorTitle
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Settings.textEditorURL = url
            self?.load()
        }
    }

    @objc private func resetEditorTapped() {
        Settings.textEditorURL = nil
        load()
    }

    @objc private func chooseHexEditorTapped() {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.title = S.chooseEditorTitle
        panel.message = S.chooseEditorTitle
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Settings.hexEditorURL = url
            self?.load()
        }
    }

    @objc private func resetHexEditorTapped() {
        Settings.hexEditorURL = nil
        load()
    }

    @objc private func timeMachineEnabledChanged(_ s: NSButton) {
        Settings.timeMachineEnabled = s.state == .on
        load()
    }

    @objc private func timeMachineMaxFileSizeChanged(_ s: NSPopUpButton) {
        let idx = max(0, s.indexOfSelectedItem)
        if idx < Settings.timeMachineMaxFileSizeChoices.count {
            Settings.timeMachineMaxFileSize = Settings.timeMachineMaxFileSizeChoices[idx]
        }
    }

    @objc private func timeMachineRetentionChanged(_ s: NSPopUpButton) {
        let idx = max(0, s.indexOfSelectedItem)
        if idx < Settings.timeMachineRetentionDaysChoices.count {
            Settings.timeMachineRetentionDays = Settings.timeMachineRetentionDaysChoices[idx]
        }
    }

    @objc private func purgeTimeMachineTapped() {
        let alert = NSAlert()
        alert.messageText = S.prefsTimeMachinePurgeNow
        alert.informativeText = S.t(
            "保存されているすべての履歴（比較履歴・マージ記録・スナップショット）を完全に消去しますか？\n消去したデータは元に戻せません。",
            "Do you want to permanently delete all stored history (comparisons, merge records, and snapshots)?\nThis action cannot be undone."
        )
        alert.addButton(withTitle: S.t("すべて消去", "Delete All"))
        alert.addButton(withTitle: S.cancel)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        timeMachinePurgeButton.isEnabled = false
        Task {
            _ = try? await Task.detached(priority: .utility) {
                try TimeMachineStore.shared.clearAll()
            }.value
            await MainActor.run {
                self.timeMachinePurgeButton.isEnabled = true
                self.updateTimeMachineUsage()
            }
        }
    }

    private func buildLayout() {
        guard let content = window?.contentView else { return }
        for p in ThemePreset.allCases { themePopup.addItem(withTitle: p.title) }
        themePopup.target = self; themePopup.action = #selector(themePicked(_:))
        sample.drawsBackground = true
        sample.isBezeled = true
        sample.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        sample.widthAnchor.constraint(equalToConstant: 300).isActive = true
        for w in [customText, customBackground] {
            w.isContinuous = true
            w.widthAnchor.constraint(equalToConstant: 44).isActive = true
            w.heightAnchor.constraint(equalToConstant: 22).isActive = true
        }
        customText.target = self; customText.action = #selector(customTextPicked(_:))
        customBackground.target = self; customBackground.action = #selector(customBackgroundPicked(_:))
        let tl = NSTextField(labelWithString: S.prefsCustomText), bl = NSTextField(labelWithString: S.prefsCustomBackground)
        customRow = NSStackView(views: [customText, tl, NSBox.spacer(12), customBackground, bl])
        customRow.orientation = .horizontal; customRow.spacing = 6
        for size in Settings.fontSizes { fontSize.addItem(withTitle: "\(Int(size))") }
        fontSize.target = self; fontSize.action = #selector(fontSizeChanged(_:))
        fontName.addItem(withTitle: S.prefsSystemDefault)
        for name in Settings.fontNames { fontName.addItem(withTitle: name) }
        fontName.target = self; fontName.action = #selector(fontNameChanged(_:))
        for n in Settings.bytesPerRowChoices { bytesPerRow.addItem(withTitle: "\(n)") }
        bytesPerRow.target = self; bytesPerRow.action = #selector(bytesPerRowChanged(_:))
        for t in [S.modeSideBySide, S.modeOnion, S.modeSwipe] { imageMode.addItem(withTitle: t) }
        imageMode.target = self; imageMode.action = #selector(imageModeChanged(_:))
        tolerance.target = self; tolerance.action = #selector(toleranceChanged(_:))
        tolerance.isContinuous = true
        tolerance.widthAnchor.constraint(equalToConstant: 160).isActive = true
        toleranceLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        toleranceLabel.widthAnchor.constraint(equalToConstant: 64).isActive = true
        highlight.target = self; highlight.action = #selector(highlightChanged(_:))
        ignoreWhitespace.target = self; ignoreWhitespace.action = #selector(ignoreWhitespaceChanged(_:))
        showInvisibles.target = self; showInvisibles.action = #selector(showInvisiblesChanged(_:))
        for t in [S.layoutAutomatic, S.layoutSideBySide, S.layoutUnified] { textLayout.addItem(withTitle: t) }
        textLayout.target = self; textLayout.action = #selector(textLayoutChanged(_:))
        forceTextField.placeholderString = S.prefsForceTextPlaceholder
        forceTextField.target = self; forceTextField.action = #selector(forceTextChanged(_:))
        forceTextField.widthAnchor.constraint(equalToConstant: 220).isActive = true

        editorChoose.target = self; editorChoose.action = #selector(chooseEditorTapped)
        editorReset.target = self; editorReset.action = #selector(resetEditorTapped)
        editorLabel.lineBreakMode = .byTruncatingMiddle
        editorLabel.widthAnchor.constraint(equalToConstant: 160).isActive = true
        let editorRow = NSStackView(views: [editorLabel, editorChoose, editorReset])
        editorRow.orientation = .horizontal; editorRow.spacing = 8

        hexEditorChoose.target = self; hexEditorChoose.action = #selector(chooseHexEditorTapped)
        hexEditorReset.target = self; hexEditorReset.action = #selector(resetHexEditorTapped)
        hexEditorLabel.lineBreakMode = .byTruncatingMiddle
        hexEditorLabel.widthAnchor.constraint(equalToConstant: 160).isActive = true
        let hexEditorRow = NSStackView(views: [hexEditorLabel, hexEditorChoose, hexEditorReset])
        hexEditorRow.orientation = .horizontal; hexEditorRow.spacing = 8

        let tolRow = NSStackView(views: [tolerance, toleranceLabel])
        tolRow.orientation = .horizontal; tolRow.spacing = 8

        timeMachineEnabled.target = self; timeMachineEnabled.action = #selector(timeMachineEnabledChanged(_:))
        for size in Settings.timeMachineMaxFileSizeChoices {
            let mb = size / (1024 * 1024)
            timeMachineMaxFileSize.addItem(withTitle: "\(mb) MB")
        }
        timeMachineMaxFileSize.target = self; timeMachineMaxFileSize.action = #selector(timeMachineMaxFileSizeChanged(_:))

        for days in Settings.timeMachineRetentionDaysChoices {
            timeMachineRetention.addItem(withTitle: S.prefsDays(days))
        }
        timeMachineRetention.target = self; timeMachineRetention.action = #selector(timeMachineRetentionChanged(_:))

        timeMachinePurgeButton.target = self; timeMachinePurgeButton.action = #selector(purgeTimeMachineTapped)
        timeMachineUsageLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let tmStorageRow = NSStackView(views: [timeMachineUsageLabel, timeMachinePurgeButton])
        tmStorageRow.orientation = .horizontal; tmStorageRow.spacing = 8

        let grid = NSGridView(views: [
            [label(S.prefsTheme), themePopup],
            [NSGridCell.emptyContentView, sample],
            [NSGridCell.emptyContentView, customRow],
            [label(S.prefsFontName), fontName],
            [label(S.prefsFontSize), fontSize],
            [label(S.prefsBytesPerRow), bytesPerRow],
            [label(S.prefsImageMode), imageMode],
            [label(S.prefsImageTolerance), tolRow],
            [NSGridCell.emptyContentView, highlight],
            [label(S.prefsTextEditor), editorRow],
            [label(S.prefsHexEditor), hexEditorRow],
            [NSGridCell.emptyContentView, ignoreWhitespace],
            [NSGridCell.emptyContentView, showInvisibles],
            [label(S.prefsTextLayout), textLayout],
            [label(S.prefsForceText), forceTextField],
            [label(S.prefsTimeMachine), timeMachineEnabled],
            [label(S.prefsTimeMachineMaxFileSize), timeMachineMaxFileSize],
            [label(S.prefsTimeMachineRetention), timeMachineRetention],
            [label(S.prefsTimeMachineUsage), tmStorageRow],
            [label(S.prefsGitIntegration), gitIntegration.view],
        ])
        grid.rowSpacing = 12
        grid.columnSpacing = 12
        grid.column(at: 0).xPlacement = .trailing
        grid.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            grid.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -24),
            grid.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            grid.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor, constant: -20),
        ])
    }

    private func label(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.alignment = .right
        return l
    }
}
