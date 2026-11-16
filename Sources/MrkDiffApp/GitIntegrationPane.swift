import AppKit

/// 設定画面に埋め込む「Git連携」セクション。検出できたクライアントを 1 行ずつ並べる。
/// **`PreferencesWindowController` の 1 グリッド行として差し込む**（既存の作りに合わせる）。
@MainActor
final class GitIntegrationPane {
    let view: NSStackView
    private var rows: [GitClientRow] = []

    /// Tower は plist の構造こそ公式docと複数の独立ソースで裏取り済みだが、
    /// **この機に Tower 自体が無く実機で最後まで確認できていない**（2026-09-28）。
    /// 検証済みの他クライアントと一緒に出すと「確認済み」の顔で並んでしまうので、
    /// 実機確認が取れるまで一覧から外す。コード（`GitClient`/`TowerCompareTools`）は残す。
    private static let unverifiedOnRealHardware: Set<GitClient> = [.tower]

    init() {
        let installed = Set(GitClientDetector.installedClients())
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4

        let clients = GitClient.allCases.filter { installed.contains($0) && !Self.unverifiedOnRealHardware.contains($0) }
        for client in clients {
            let row = GitClientRow(client: client)
            rows.append(row)
            stack.addArrangedSubview(row.view)
        }
        if clients.isEmpty {
            stack.addArrangedSubview(NSTextField(labelWithString: S.gitNoClientsFound))
        }
        // コマンドラインの git があれば、競合の解消（git mergetool）にも使えるようにする。
        if installed.contains(.commandLine) {
            let merge = GitMergeToolRow()
            mergeRow = merge
            stack.addArrangedSubview(merge.view)
        }
        view = stack
    }

    private var mergeRow: GitMergeToolRow?
}

/// `git mergetool`（3-way マージ）の登録行。
@MainActor
private final class GitMergeToolRow: NSObject {
    let view: NSStackView
    private let statusLabel = NSTextField(labelWithString: "")
    private let actionButton = NSButton(title: "", target: nil, action: nil)
    private var executablePath: String { Bundle.main.executableURL?.path ?? "" }

    override init() {
        let nameLabel = NSTextField(labelWithString: S.t("git mergetool（3-way）", "git mergetool (3-way)"))
        nameLabel.widthAnchor.constraint(equalToConstant: 130).isActive = true
        nameLabel.toolTip = S.t("git の競合を、MrkDiff の 3-way マージで解消する。ウインドウを閉じるまで git は待つ。",
                                "Resolve git conflicts in MrkDiff's 3-way merge. git waits until the window is closed.")
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.widthAnchor.constraint(equalToConstant: 90).isActive = true
        view = NSStackView(views: [nameLabel, statusLabel, actionButton])
        view.orientation = .horizontal
        view.spacing = 8
        super.init()
        actionButton.target = self
        actionButton.action = #selector(tapped)
        refresh()
    }

    private func refresh() {
        let registered = GitConfigTool.currentMergeTool() == GitConfigTool.toolName
        statusLabel.stringValue = registered ? S.gitRegistered : S.gitNotRegistered
        actionButton.title = registered ? S.gitUnregisterButton : S.gitRegisterButton
    }

    @objc private func tapped() {
        if GitConfigTool.currentMergeTool() == GitConfigTool.toolName {
            GitConfigTool.unregisterMerge()
        } else {
            if let existing = GitConfigTool.currentMergeTool(), existing != GitConfigTool.toolName {
                let confirm = NSAlert()
                confirm.messageText = S.gitOverwriteConfirmTitle
                confirm.informativeText = S.t("git の merge.tool は、いま「\(existing)」です。MrkDiff に置き換えますか？",
                                              "git's merge.tool is currently “\(existing)”. Replace it with MrkDiff?")
                confirm.addButton(withTitle: S.gitOverwriteConfirmOK)
                confirm.addButton(withTitle: S.cancel)
                guard confirm.runModal() == .alertFirstButtonReturn else { return }
            }
            let message: String?
            switch GitConfigTool.registerMergeDetailed(executablePath: executablePath) {
            case .registered: message = nil
            case .failedAndRolledBack: message = S.gitConfigWriteFailed
            case .partiallyRegistered(let leftover): message = S.gitPartialRegistration(leftover)
            case .noExecutable: message = S.gitNoExecutable
            }
            if let message {
                let alert = NSAlert()
                alert.messageText = message
                alert.runModal()
            }
        }
        refresh()
    }
}

/// 1 クライアント分の行。表示と操作をここに閉じる。
@MainActor
private final class GitClientRow: NSObject {
    let client: GitClient
    let view: NSStackView
    private let statusLabel = NSTextField(labelWithString: "")
    private let actionButton = NSButton(title: "", target: nil, action: nil)

    private var executablePath: String { Bundle.main.executableURL?.path ?? "" }
    private var bundleIdentifier: String { Bundle.main.bundleIdentifier ?? "com.mr-tabata.MrkDiffHex" }
    private var towerRegistrar: TowerRegistrar {
        TowerRegistrar.standard(executablePath: executablePath, bundleIdentifier: bundleIdentifier)
    }

    init(client: GitClient) {
        self.client = client
        let nameLabel = NSTextField(labelWithString: client.displayName)
        nameLabel.widthAnchor.constraint(equalToConstant: 130).isActive = true
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.widthAnchor.constraint(equalToConstant: 90).isActive = true
        view = NSStackView(views: [nameLabel, statusLabel, actionButton])
        view.orientation = .horizontal
        view.spacing = 8
        super.init()
        actionButton.target = self
        actionButton.action = #selector(tapped)
        refresh()
    }

    private func refresh() {
        switch client.supportLevel {
        case .unsupported:
            statusLabel.stringValue = S.gitUnsupported
            actionButton.isHidden = true

        case .autoGitConfig, .gitConfigPlusManualToggle:
            let registered = GitConfigTool.currentDiffTool() == GitConfigTool.toolName
            statusLabel.stringValue = registered ? S.gitRegistered : S.gitNotRegistered
            actionButton.title = registered ? S.gitUnregisterButton : S.gitRegisterButton
            actionButton.isHidden = false

        case .autoProprietary:
            let registered = towerRegistrar.isRegistered
            statusLabel.stringValue = registered ? S.gitRegistered : S.gitNotRegistered
            actionButton.title = S.gitRegisterButton
            actionButton.isHidden = false

        case .instructionsOnly:
            statusLabel.stringValue = ""
            actionButton.title = S.gitShowInstructions
            actionButton.isHidden = false
        }
    }

    @objc private func tapped() {
        switch client.supportLevel {
        case .autoGitConfig, .gitConfigPlusManualToggle:
            if GitConfigTool.currentDiffTool() == GitConfigTool.toolName {
                GitConfigTool.unregister()
            } else {
                registerViaGitConfig()
            }
            refresh()

        case .autoProprietary:
            do {
                try towerRegistrar.register()
            } catch {
                alert(S.gitTowerWriteFailed(error))
            }
            refresh()

        case .instructionsOnly:
            showInstructions()

        case .unsupported:
            break
        }
    }

    private func registerViaGitConfig() {
        if let existing = GitConfigTool.currentDiffTool(), existing != GitConfigTool.toolName {
            let confirm = NSAlert()
            confirm.messageText = S.gitOverwriteConfirmTitle
            confirm.informativeText = S.gitOverwriteConfirmMessage(existing)
            confirm.addButton(withTitle: S.gitOverwriteConfirmOK)
            confirm.addButton(withTitle: S.cancel)
            guard confirm.runModal() == .alertFirstButtonReturn else { return }
        }
        guard GitConfigTool.register(executablePath: executablePath) else {
            alert(S.gitConfigWriteFailed)
            return
        }
        if let note = client.postRegisterNote {
            let done = NSAlert()
            done.messageText = S.gitRegisteredTitle
            done.informativeText = note
            done.runModal()
        }
    }

    private func showInstructions() {
        // Fork / Sourcetree はコマンドをシェル経由で組み立てて実行しており、
        // パスにスペースがあると単語分割されて起動に失敗する（実機で確認済み）。
        // 旧アプリ名は "MrkDiff Hex"（スペース入り）だった。置き場所にスペースがあることもあるので、
        // スペースを含まない安定したシンボリックリンクを作ってそちらを案内する。
        let path: String
        do {
            path = try StableExecutableLink.ensureStandard(target: executablePath)
        } catch {
            path = executablePath
        }
        let sheet = NSAlert()
        sheet.messageText = S.gitInstructionsTitle(client.displayName)
        sheet.informativeText = GitClientInstructions.text(for: client, executablePath: path)
        sheet.addButton(withTitle: S.gitCopyCommand)
        sheet.addButton(withTitle: S.menuClose)
        if sheet.runModal() == .alertFirstButtonReturn {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(GitClientInstructions.copyText(for: client, executablePath: path), forType: .string)
        }
    }

    private func alert(_ message: String) {
        let a = NSAlert()
        a.messageText = message
        a.runModal()
    }
}
