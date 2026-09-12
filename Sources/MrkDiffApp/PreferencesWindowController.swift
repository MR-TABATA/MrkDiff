import AppKit

/// 設定の窓（⌘,）。項目は Settings にあるものだけ。
@MainActor
final class PreferencesWindowController: NSWindowController {

    private let fontSize = NSPopUpButton()
    private let bytesPerRow = NSPopUpButton()
    private let imageMode = NSPopUpButton()
    private let tolerance = NSSlider(value: 0, minValue: 0, maxValue: 64, target: nil, action: nil)
    private let toleranceLabel = NSTextField(labelWithString: "")
    private let highlight = NSButton(checkboxWithTitle: S.highlightDifferences, target: nil, action: nil)
    /// 色の行（井戸と「システムに戻す」）。設定の ColorKey ごとに 1 つ。
    private final class ColorRow: NSStackView {
        let which: Settings.ColorKey
        let well = NSColorWell()
        let reset = NSButton(title: S.prefsBackgroundSystem, target: nil, action: nil)
        init(_ which: Settings.ColorKey, fallback: NSColor) {
            self.which = which
            super.init(frame: .zero)
            orientation = .horizontal
            spacing = 8
            well.isContinuous = true
            well.widthAnchor.constraint(equalToConstant: 56).isActive = true
            well.target = self; well.action = #selector(changed)
            reset.bezelStyle = .accessoryBarAction; reset.controlSize = .small
            reset.target = self; reset.action = #selector(resetTapped)
            addArrangedSubview(well); addArrangedSubview(reset)
            self.fallback = fallback
            load()
        }
        required init?(coder: NSCoder) { fatalError() }
        private var fallback: NSColor = .clear
        func load() {
            well.color = Settings.color(which) ?? fallback
            reset.isEnabled = Settings.color(which) != nil
        }
        @objc private func changed() { Settings.setColor(which, well.color); reset.isEnabled = true }
        @objc private func resetTapped() { Settings.setColor(which, nil); load() }
    }
    private let backgroundRow = ColorRow(.background, fallback: .controlBackgroundColor)
    private let headerRow = ColorRow(.headerBackground, fallback: .windowBackgroundColor)
    private let sidebarRow = ColorRow(.sidebarBackground, fallback: .controlBackgroundColor)
    private let textRow = ColorRow(.textColor, fallback: .labelColor)

    init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 380),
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
        bytesPerRow.selectItem(withTitle: "\(Settings.bytesPerRow)")
        let modeIndex: Int
        switch Settings.imageMode { case .sideBySide: modeIndex = 0; case .onion: modeIndex = 1; case .swipe: modeIndex = 2 }
        imageMode.selectItem(at: modeIndex)
        tolerance.integerValue = Settings.imageTolerance
        toleranceLabel.stringValue = Settings.imageTolerance == 0 ? S.toleranceExact : "±\(Settings.imageTolerance)"
        highlight.state = Settings.imageHighlight ? .on : .off
        for r in [backgroundRow, headerRow, sidebarRow, textRow] { r.load() }
    }

    @objc private func fontSizeChanged(_ s: NSPopUpButton) { Settings.fontSize = CGFloat(Int(s.titleOfSelectedItem ?? "11") ?? 11) }
    @objc private func bytesPerRowChanged(_ s: NSPopUpButton) { Settings.bytesPerRow = Int(s.titleOfSelectedItem ?? "16") ?? 16 }
    @objc private func imageModeChanged(_ s: NSPopUpButton) {
        Settings.imageMode = [ImageCanvas.Mode.sideBySide, .onion, .swipe][max(0, s.indexOfSelectedItem)]
    }
    @objc private func toleranceChanged(_ s: NSSlider) {
        Settings.imageTolerance = Int(s.doubleValue.rounded())
        toleranceLabel.stringValue = Settings.imageTolerance == 0 ? S.toleranceExact : "±\(Settings.imageTolerance)"
    }
    @objc private func highlightChanged(_ s: NSButton) { Settings.imageHighlight = s.state == .on }


    private func buildLayout() {
        guard let content = window?.contentView else { return }
        for size in Settings.fontSizes { fontSize.addItem(withTitle: "\(Int(size))") }
        fontSize.target = self; fontSize.action = #selector(fontSizeChanged(_:))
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

        let tolRow = NSStackView(views: [tolerance, toleranceLabel])
        tolRow.orientation = .horizontal; tolRow.spacing = 8

        let grid = NSGridView(views: [
            [label(S.prefsBackground), backgroundRow],
            [label(S.prefsHeaderBackground), headerRow],
            [label(S.prefsSidebarBackground), sidebarRow],
            [label(S.prefsTextColor), textRow],
            [label(S.prefsFontSize), fontSize],
            [label(S.prefsBytesPerRow), bytesPerRow],
            [label(S.prefsImageMode), imageMode],
            [label(S.prefsImageTolerance), tolRow],
            [NSGridCell.emptyContentView, highlight],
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
