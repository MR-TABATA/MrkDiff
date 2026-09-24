import AppKit

/// 標準の About に近い小さな窓。⌥ を押しながらアイコンをクリックした人にだけ、
/// この app を作った理由を 1 行だけ見せる。
@MainActor
final class AboutWindowController: NSWindowController {
    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 330),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = S.menuAbout
        window.isReleasedWhenClosed = false
        window.center()

        super.init(window: window)
        window.contentView = makeContent()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show() {
        showWindow(nil)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func makeContent() -> NSView {
        let icon = OptionClickImageView()
        icon.image = NSApp.applicationIconImage
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 128),
            icon.heightAnchor.constraint(equalToConstant: 128),
        ])
        icon.onOptionClick = { [weak self] in self?.showEasterEgg() }

        let name = NSTextField(labelWithString: "MrkDiff Hex")
        name.font = .systemFont(ofSize: 24, weight: .semibold)
        name.alignment = .center

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let versionLabel = NSTextField(labelWithString: version.isEmpty ? "" : S.t("バージョン \(version)", "Version \(version)"))
        versionLabel.textColor = .secondaryLabelColor
        versionLabel.alignment = .center

        let copyright = NSTextField(labelWithString: "© 2026 Hitoshi Tabata")
        copyright.textColor = .secondaryLabelColor
        copyright.alignment = .center

        let stack = NSStackView(views: [icon, name, versionLabel, copyright])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 9
        stack.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: root.centerYAnchor, constant: -4),
        ])
        return root
    }

    private func showEasterEgg() {
        let alert = NSAlert()
        alert.messageText = S.t("これは62歳で作りました。", "I made this at 62.")
        alert.informativeText = S.t(
            "手に馴染む道具がなければ、自分で作ればいい。",
            "If a tool doesn’t fit your hand, you can make your own."
        )
        alert.addButton(withTitle: "OK")
        if let window { alert.beginSheetModal(for: window) }
    }
}

/// 普通のクリックは何もしない。⌥ を伴うクリックだけを About 側へ知らせる。
@MainActor
private final class OptionClickImageView: NSImageView {
    var onOptionClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.option) {
            onOptionClick?()
        } else {
            super.mouseDown(with: event)
        }
    }
}
