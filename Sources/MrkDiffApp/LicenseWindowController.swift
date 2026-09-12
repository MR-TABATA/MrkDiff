import AppKit
import MrLicense

/// キーを入れる窓（MrkEditor の LicenseWindowController の写し）。**買った人が最初に触る UI がこれ**なので、失敗したときに何が起きたかを
/// 日本語で言い切る（AI 接続テストで学んだのと同じ理由 —— 生のエラーを出さない）。
@MainActor
final class LicenseWindowController: NSWindowController {

    private let config: LicenseConfig
    private let activateHandler: @MainActor (String) async throws -> LicenseState
    /// 戻り値の `released` は「サーバ側の枠を返せたか」。false なら手元からは外れているが
    /// 枠は使われたままなので、そう伝える（黙って成功の顔をしない）。
    private let deactivateHandler: @MainActor () async -> (state: LicenseState, released: Bool)

    private let statusLabel = NSTextField(labelWithString: "")
    private let messageLabel = NSTextField(labelWithString: "")
    private let keyField = NSTextField(string: "")
    private let activateButton = NSButton(title: S.activate, target: nil, action: nil)
    private let deactivateButton = NSButton(title: S.deactivate, target: nil, action: nil)
    private let purchaseButton = NSButton(title: S.purchase, target: nil, action: nil)

    init(config: LicenseConfig,
         activate: @escaping @MainActor (String) async throws -> LicenseState,
         deactivate: @escaping @MainActor () async -> (state: LicenseState, released: Bool)) {
        self.config = config
        self.activateHandler = activate
        self.deactivateHandler = deactivate

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 210),
                              styleMask: [.titled, .closable],
                              backing: .buffered,
                              defer: false)
        window.title = S.windowTitle
        window.isReleasedWhenClosed = false
        super.init(window: window)
        buildLayout()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    // MARK: - 表示

    /// 状態を反映して前面に出す。すでに開いていれば表示を差し替えるだけ。
    func show(state: LicenseState, keySuffix: String?) {
        render(state: state, keySuffix: keySuffix)
        guard let window else { return }
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func render(state: LicenseState, keySuffix: String?) {
        let entitled = state.isEntitled
        statusLabel.stringValue = statusText(for: state, keySuffix: keySuffix)
        statusLabel.textColor = entitled ? .labelColor : .secondaryLabelColor

        // 有効なら入力欄は要らない。外すためのボタンだけ残す。
        keyField.isHidden = entitled
        activateButton.isHidden = entitled
        deactivateButton.isHidden = !entitled
        purchaseButton.isHidden = entitled || config.purchaseURL == nil

        if !config.isSellable {
            // 販売設定が済むまではネットワークへ出さない（意味の分からない失敗を見せない）。
            keyField.isEnabled = false
            activateButton.isEnabled = false
            message(S.notSellable, isError: false)
        } else {
            keyField.isEnabled = true
            activateButton.isEnabled = true
            if messageLabel.stringValue == S.notSellable { message("", isError: false) }
        }
    }

    private func statusText(for state: LicenseState, keySuffix: String?) -> String {
        let suffix = keySuffix.map { "  " + S.keySuffix($0) } ?? ""
        switch state {
        case .none:                    return S.statusNone
        case .active(let expiresAt):
            guard let expiresAt else { return S.statusActive + suffix }
            return S.statusActive(until: expiresAt) + suffix
        case .grace(let until):        return S.statusGrace(until: until) + suffix
        case .lapsed:                  return S.statusLapsed
        case .revoked:                 return S.statusRevoked
        }
    }

    private func message(_ text: String, isError: Bool) {
        messageLabel.stringValue = text
        messageLabel.textColor = isError ? .systemRed : .secondaryLabelColor
    }

    // MARK: - 操作

    @objc private func activateTapped() {
        let key = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        setBusy(true)
        message(S.working, isError: false)
        Task { @MainActor in
            do {
                let state = try await activateHandler(key)
                keyField.stringValue = ""
                setBusy(false)
                render(state: state, keySuffix: String(key.suffix(4)))
                message("", isError: false)
            } catch {
                setBusy(false)
                message(S.failed + " — " + explain(error), isError: true)
            }
        }
    }

    @objc private func deactivateTapped() {
        deactivateButton.isEnabled = false
        message(S.working, isError: false)
        Task { @MainActor in
            let (state, released) = await deactivateHandler()
            deactivateButton.isEnabled = true
            render(state: state, keySuffix: nil)
            // 外れたことは確か。**枠が戻ったかどうかだけ**、正直に分けて言う。
            message(released ? "" : S.deactivatedButSlotHeld, isError: !released)
        }
    }

    @objc private func purchaseTapped() {
        if let url = config.purchaseURL { NSWorkspace.shared.open(url) }
    }

    private func setBusy(_ busy: Bool) {
        activateButton.isEnabled = !busy
        keyField.isEnabled = !busy
    }

    /// 生のエラーを出さない。**利用者が次に何をすればよいか**まで書く。
    private func explain(_ error: Error) -> String {
        switch error as? LicenseServerError {
        case .notFound:
            return S.t("キーが見つかりません。購入時のメールからそのまま貼り付けてください。",
                       "No such key. Paste it straight from your purchase email.")
        case .activationLimitReached:
            return S.t("台数の上限に達しています。使わない Mac のライセンスを外してください。",
                       "Device limit reached. Remove the license from a Mac you no longer use.")
        case .unreachable:
            return S.t("インターネットに繋がりませんでした。接続を確かめてもう一度。",
                       "Could not reach the server. Check your connection and try again.")
        case .malformedResponse:
            return S.t("サーバの返事を解釈できませんでした。時間をおいて試してください。",
                       "The server's reply could not be understood. Please try again later.")
        case .rejected(let status, let message):
            return S.t("サーバが受け付けませんでした（\(status) \(message)）",
                       "The server refused it (\(status) \(message))")
        case nil:
            return error.localizedDescription
        }
    }

    // MARK: - 組み立て

    private func buildLayout() {
        guard let content = window?.contentView else { return }

        let title = NSTextField(labelWithString: productName())
        title.font = .systemFont(ofSize: 15, weight: .semibold)

        statusLabel.lineBreakMode = .byWordWrapping
        statusLabel.maximumNumberOfLines = 2
        messageLabel.lineBreakMode = .byWordWrapping
        messageLabel.maximumNumberOfLines = 3
        messageLabel.font = .systemFont(ofSize: 11)
        messageLabel.textColor = .secondaryLabelColor

        keyField.placeholderString = S.keyPlaceholder
        keyField.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        keyField.target = self
        keyField.action = #selector(activateTapped)

        activateButton.target = self
        activateButton.action = #selector(activateTapped)
        activateButton.keyEquivalent = "\r"
        deactivateButton.target = self
        deactivateButton.action = #selector(deactivateTapped)
        purchaseButton.target = self
        purchaseButton.action = #selector(purchaseTapped)

        let entryRow = NSStackView(views: [keyField, activateButton])
        entryRow.orientation = .horizontal
        entryRow.spacing = 8
        keyField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let buttonRow = NSStackView(views: [purchaseButton, deactivateButton])
        buttonRow.orientation = .horizontal
        buttonRow.spacing = 8

        let stack = NSStackView(views: [title, statusLabel, entryRow, messageLabel, buttonRow])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            entryRow.widthAnchor.constraint(equalTo: stack.widthAnchor),
            statusLabel.widthAnchor.constraint(equalTo: stack.widthAnchor),
            messageLabel.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
    }

    /// 表示名はバンドルから引く（core の `AppInfo` は internal で見えない）。
    private func productName() -> String {
        (Bundle.main.infoDictionary?["CFBundleName"] as? String) ?? "MrkDiff Hex"
    }
}