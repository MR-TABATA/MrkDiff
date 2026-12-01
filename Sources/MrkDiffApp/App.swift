import AppKit
import MrLicense

/// Debug-only capture mode keeps screenshot recipes from touching user persistence.
enum CaptureMode {
    static func isEnabled(arguments: [String]) -> Bool {
        #if DEBUG
        arguments.contains("--capture")
        #else
        false
        #endif
    }

    static func autoAlignOnLaunch(arguments: [String]) -> Bool {
        #if DEBUG
        isEnabled(arguments: arguments) && arguments.contains("--capture-auto-align")
        #else
        false
        #endif
    }

    static var isEnabled: Bool { isEnabled(arguments: ProcessInfo.processInfo.arguments) }
    static var autoAlignOnLaunch: Bool { autoAlignOnLaunch(arguments: ProcessInfo.processInfo.arguments) }
}

/// アプリの入口。実行ファイル（Sources/MrkDiff/main.swift）はこれを 1 行呼ぶだけ。
public enum MrkDiffApp {
    @MainActor
    public static func main() {
        let app = NSApplication.shared
        #if DEBUG
        // 確認用：`MRKDIFF_APPEARANCE=dark`（または light）で、このアプリだけ、外観を決める（システムの設定は、変えない）。
        // 起動の引数（`-AppleInterfaceStyle Dark`）では、アプリごとの外観は変わらないため。製品版には、入らない。
        switch ProcessInfo.processInfo.environment["MRKDIFF_APPEARANCE"] {
        case "dark": app.appearance = NSAppearance(named: .darkAqua)
        case "light": app.appearance = NSAppearance(named: .aqua)
        default: break
        }
        #endif
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSToolbarItemValidation, NSMenuItemValidation {

    private var windows: [MainWindowController] = []
    private let license = LicenseController()
    private var preferences: PreferencesWindowController?
    private var about: AboutWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !CaptureMode.isEnabled {
            RemoteScratch.removeAll()   // 前に落ちたときの、ssh 先から取ったファイルの残りを消す
            ClipboardScratch.removeAll() // 前に落ちたときの、クリップボードから取った一時ファイルを消す
            TimeMachineScratch.removeAll()
            Settings.syncTimeMachineConfig()
            Task.detached(priority: .background) {
                try? TimeMachineStore.shared.purge()
            }
        }
        buildMenu()
        if !CaptureMode.isEnabled { license.activate() }
        NSApp.activate(ignoringOtherApps: true)

        // 引数に 2 つ来ていればそれを開く（`open -a "MrkDiff" a.bin b.bin` と、開発中の直起動）。
        // `--tolerance=N` は CLI と同じ意味（画像のしきい値の初期値）。
        if let raw = CommandLine.arguments.first(where: { $0.hasPrefix("--tolerance=") })?.dropFirst("--tolerance=".count),
           let n = Int(raw), n >= 0 {
            ImagePane.toleranceOverride = n
        }
        let args = CommandLine.arguments.dropFirst().filter { arg in
            !arg.hasPrefix("-") && (FileManager.default.fileExists(atPath: arg) || arg.contains(":"))
        }
        // `MrkDiff --merge3 [--wait] 自分 元 相手 [結果の書き出し先]`（git mergetool の LOCAL BASE REMOTE MERGED と同じ順）。
        // 共通の元は、両方が足したときは存在しないパスで渡される。存在で絞らず、並びのまま読む。
        let mergeArgs = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        if CommandLine.arguments.contains("--merge3"), mergeArgs.count >= 3 {
            let urls = mergeArgs.map { URL(fileURLWithPath: $0) }
            let waiting = CommandLine.arguments.contains("--wait")
            let opened = frontOrNewWindow().openMerge3(mine: urls[0], base: urls[1], theirs: urls[2], output: urls.count >= 4 ? urls[3] : nil,
                                                       waitForExit: waiting)
            // git mergetool（--wait）で開けなかったら、解消していないので、終了コード 1 で終わる
            // （`trustExitCode` のもとでは、0 で終わると、競合マーカー入りのファイルが解消済みにされる）。
            if waiting, !opened { exit(1) }
        } else if CommandLine.arguments.contains("--merge3") {
            // 引数が足りない。黙って通常起動しない（何も開かない理由が、分からなくなる）。
            let usage = "MrkDiff: --merge3 には、自分・共通の元・相手の 3 つのファイル（と、結果の書き出し先）が要ります。"
                + " / --merge3 needs three files: mine, base, theirs (and optionally the output)."
            FileHandle.standardError.write(Data((usage + "\n").utf8))
            if CommandLine.arguments.contains("--wait") { exit(1) }   // git mergetool：解消していない
            let alert = NSAlert()
            alert.messageText = S.t("3-way マージを開けません", "Cannot open the 3-way merge")
            alert.informativeText = S.t("自分・共通の元・相手の、3 つのファイルを指定してください。", "Specify three files: mine, base and theirs.")
            alert.runModal()
            newWindow()
        } else if args.count == 2 {
            // `MrkDiff a.txt host:/path/a.txt` のように、ssh 先も渡せる（CLI の `mrdiff` と同じ書き方）。
            let sides = args.map { arg -> Endpoint in
                PathInput.parseRemote(arg).map { .remote($0) } ?? .local(URL(fileURLWithPath: arg))
            }
            openEndpointPair(sides[0], sides[1])
        } else if args.count == 1 {
            let window = frontOrNewWindow()
            let endpoint = PathInput.parseRemote(args[0]).map { Endpoint.remote($0) }
                ?? .local(URL(fileURLWithPath: args[0]))
            if let local = endpoint.localURL {
                window.drop(urls: [local], at: nil)
            }
        } else if windows.isEmpty {
            newWindow()
        }
    }

    /// git mergetool から起動されたマージは、ウインドウを閉じたら終わる（git が、終了を待っている）。
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { MergeToolRun.isWaiting }

    /// 終わる前に、未保存の編集を確かめる（保存する・しない・やめる）。
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // 全部の窓の確認が済んでから、「保存しない」の後始末をする（途中で「やめる」なら、何も捨てない）。
        CloseCoordinator.run(windows) { window, discards in window.confirmCanClose(collecting: &discards) }
            ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !CaptureMode.isEnabled {
            RemoteScratch.removeAll()   // 閉じずに終わったタブの、ssh 先から取ったファイルを消す
            ClipboardScratch.removeAll()
            TimeMachineScratch.removeAll()
        }
        MergeToolRun.exitIfWaiting()   // git mergetool へ、終了コードを返す
    }

    /// Finder から 2 つ選んで開いたとき。1 つだけなら空の窓に載せて、もう 1 つを待つ。
    func application(_ application: NSApplication, open urls: [URL]) {
        if urls.count >= 2 {
            openPair(urls[0], urls[1])
        } else if let one = urls.first {
            let w = frontOrNewWindow()
            w.drop(urls: [one], at: nil)
        }
    }

    // MARK: - 窓

    @discardableResult
    private func newWindow() -> MainWindowController {
        let w = MainWindowController(access: { [weak self] in self?.license.access ?? .licensed },
                                     openLicense: { [weak self] in self?.license.openWindow() },
                                     purchaseURL: LicenseConfig.shipping.purchaseURL)
        windows.append(w)
        w.showWindow(nil)
        return w
    }

    private func frontOrNewWindow() -> MainWindowController {
        if let key = NSApp.keyWindow?.windowController as? MainWindowController { return key }
        return newWindow()
    }

    private func openPair(_ a: URL, _ b: URL) {
        let w = frontOrNewWindow()
        w.openNewComparison(a: a, b: b)
    }

    private func openEndpointPair(_ a: Endpoint, _ b: Endpoint) {
        let w = frontOrNewWindow()
        w.openNewEndpoints(a: a, b: b)
    }

    // MARK: - メニュー

    /// 3-way マージ：自分・共通の元・相手を、順に選ぶ。結果を書く先は、保存のときに決める。
    @objc func openMerge3Files(_ sender: Any?) {
        let target = frontOrNewWindow()
        let steps = [(S.t("自分のファイル", "Your file (mine)"), S.t("自分が変更した版", "The version you changed")),
                     (S.t("共通の元のファイル", "Common ancestor (base)"), S.t("どちらも変更する前の版", "The version before either change")),
                     (S.t("相手のファイル", "Their file (theirs)"), S.t("相手が変更した版", "The version they changed"))]
        func ask(_ i: Int, _ picked: [URL]) {
            let panel = NSOpenPanel()
            panel.title = S.t("3-way マージ（\(i + 1) / 3）", "3-Way Merge (\(i + 1) of 3)")
            panel.message = steps[i].0 + " — " + steps[i].1
            panel.prompt = i == 2 ? S.t("マージを開く", "Open Merge") : S.t("次へ", "Next")
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            panel.begin { response in
                guard response == .OK, let url = panel.url else { return }
                if i == 2 { target.openMerge3(mine: picked[0], base: picked[1], theirs: url, output: nil) } else { ask(i + 1, picked + [url]) }
            }
        }
        ask(0, [])
    }

    @objc func openTwoFiles(_ sender: Any?) {
        // どのタブへ入れるかは、パネルを出す前に決めておく。パネルを閉じた直後は
        // 一瞬 NSApp.keyWindow がずれることがあり、あとで決めると別の新しい窓を
        // 作ってしまう（タブに入らず、窓が増える不具合の原因だった）。
        let target = frontOrNewWindow()
        let panel = NSOpenPanel()
        panel.title = S.openTitle
        panel.message = S.openFirstMessage
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.begin { response in
            guard response == .OK else { return }
            switch OpenSelection.decideFirst(urls: panel.urls) {
            case .none:
                return
            case .openPair(let a, let b):
                target.openNewComparison(a: a, b: b)
            case .mixedTypes(let a, let b):
                let alert = NSAlert()
                alert.messageText = S.remoteMismatch(a.lastPathComponent, b.lastPathComponent)
                alert.runModal()
            case .tooMany:
                let alert = NSAlert()
                alert.messageText = S.openTooMany
                alert.runModal()
            case .needSecond(let first, let isFolder):
                self.chooseSecondFile(first: first, isFolder: isFolder, target: target)
            }
        }
    }

    /// ⌘O の 2 回目（右）を選ぶパネル。種類が噛み合わない場合は警告を出して 2 回目からやり直せる。
    private func chooseSecondFile(first: URL, isFolder: Bool, target: MainWindowController) {
        let secondPanel = NSOpenPanel()
        secondPanel.title = S.openSecondTitle
        secondPanel.message = S.openSecondMessage(left: OpenSelection.leftContextLabel(for: first), isFolder: isFolder)
        secondPanel.prompt = S.openSecondPrompt
        secondPanel.allowsMultipleSelection = false
        secondPanel.canChooseFiles = !isFolder
        secondPanel.canChooseDirectories = isFolder
        secondPanel.begin { [weak self] secondResponse in
            guard secondResponse == .OK, let second = secondPanel.url else { return }
            switch OpenSelection.decideSecond(first: first, second: second) {
            case .openPair(let a, let b):
                target.openNewComparison(a: a, b: b)
            case .mixedTypes(let a, let b):
                let alert = NSAlert()
                alert.messageText = S.remoteMismatch(a.lastPathComponent, b.lastPathComponent)
                alert.runModal()
                self?.chooseSecondFile(first: first, isFolder: isFolder, target: target)
            }
        }
    }

    /// パスを貼り付けるか「選ぶ…」から開く。左・右の 2 欄。空の側は「指定なし」。入力が読めなければ、
    /// 理由を出してダイアログを開いたまま直させる（貼り付けた文字を消さない）。
    @objc func openByPath(_ sender: Any?) {
        let target = frontOrNewWindow()   // ダイアログを出す前に決める（openTwoFiles と同じ理由）
        let helper = PathDialogHelper()
        let form = helper.makeForm()

        let alert = NSAlert()
        alert.messageText = S.pathDialogTitle
        alert.informativeText = S.pathDialogMessage
        alert.accessoryView = form
        alert.addButton(withTitle: S.pathOpen)
        alert.addButton(withTitle: S.pathCancel)
        alert.layout()
        alert.window.initialFirstResponder = helper.left

        withExtendedLifetime(helper) {
            while alert.runModal() == .alertFirstButtonReturn {
                // クリップボードから作った一時置き場は、開けなかったときに、ここで消す（開けたら、タブが持つ）。
                var made: [Endpoint?] = []
                defer { ClipboardScratch.discard(made) }
                do {
                    let a = try OpenSelection.resolvePathField(raw: helper.left.stringValue, picked: helper.pickedLeft)
                    made.append(a)
                    let b = try OpenSelection.resolvePathField(raw: helper.right.stringValue, picked: helper.pickedRight)
                    made.append(b)
                    guard a != nil || b != nil else { alert.informativeText = S.pathNeedOne; continue }
                    if let (aName, bName) = OpenSelection.localTypeMismatch(left: a, right: b) {
                        alert.informativeText = S.remoteMismatch(aName, bName)
                        continue
                    }
                    // ssh 先を含むときは、相手が足りないなどの理由を返す（ダイアログを開いたまま直させる）。
                    if let reason = target.openEndpoints(left: a, right: b) { alert.informativeText = reason; continue }
                    made = []   // 開けた。置き場は、タブのもの
                    return
                } catch PathInput.Failure.notFound(let p) {
                    alert.informativeText = S.pathNotFound(p)
                } catch PathInput.Failure.notAbsolute(let p) {
                    alert.informativeText = S.pathNotAbsolute(p)
                } catch {
                    alert.informativeText = error.localizedDescription
                }
            }
        }
    }

    @objc private func newDocument(_ sender: Any?) { newWindow() }

    /// 「開く」は AppDelegate が受けるので、試用切れの灰色もここで。
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool { license.access.allowsUse }
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(setLayoutAutomatic(_:)): item.state = Settings.textLayout == .automatic ? .on : .off
        case #selector(setLayoutSideBySide(_:)): item.state = Settings.textLayout == .sideBySide ? .on : .off
        case #selector(setLayoutUnified(_:)): item.state = Settings.textLayout == .unified ? .on : .off
        default: break
        }
        return item.action == #selector(openTwoFiles(_:)) || item.action == #selector(openByPath(_:))
            ? license.access.allowsUse : true
    }

    @objc private func setLayoutAutomatic(_ sender: Any?) { Settings.textLayout = .automatic }
    @objc private func setLayoutSideBySide(_ sender: Any?) { Settings.textLayout = .sideBySide }
    @objc private func setLayoutUnified(_ sender: Any?) { Settings.textLayout = .unified }

    @objc private func openLicense(_ sender: Any?) { license.openWindow() }

    @objc private func openAbout(_ sender: Any?) {
        let controller = about ?? AboutWindowController()
        about = controller
        controller.show()
    }

    @objc private func openPreferences(_ sender: Any?) {
        let p = preferences ?? PreferencesWindowController()
        preferences = p
        p.show()
    }

    private func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        let about = NSMenuItem(title: S.menuAbout, action: #selector(openAbout(_:)), keyEquivalent: "")
        about.target = self
        appMenu.addItem(about)
        // 「ライセンス…」は「…について」の直下、設定の上（MrkEditor・MrkDown と同じ並び）
        let lic = NSMenuItem(title: S.menuLicense, action: #selector(openLicense(_:)), keyEquivalent: "")
        lic.target = self
        appMenu.addItem(lic)
        appMenu.addItem(.separator())
        let prefs = NSMenuItem(title: S.menuPreferences, action: #selector(openPreferences(_:)), keyEquivalent: ",")
        prefs.target = self
        appMenu.addItem(prefs)
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: S.menuQuit, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: S.menuFile)
        let newItem = NSMenuItem(title: S.t("新規ウインドウ", "New Window"), action: #selector(newDocument(_:)), keyEquivalent: "n")
        newItem.target = self
        fileMenu.addItem(newItem)
        let open = NSMenuItem(title: S.menuOpen, action: #selector(openTwoFiles(_:)), keyEquivalent: "o")
        open.target = self
        fileMenu.addItem(open)
        let openMerge3 = NSMenuItem(title: S.t("3 つのファイルでマージ…", "3-Way Merge…"), action: #selector(openMerge3Files(_:)), keyEquivalent: "")
        openMerge3.target = self
        fileMenu.addItem(openMerge3)
        let openPath = NSMenuItem(title: S.menuOpenByPath, action: #selector(openByPath(_:)), keyEquivalent: "o")
        openPath.keyEquivalentModifierMask = [.command, .shift]
        openPath.target = self
        fileMenu.addItem(openPath)
        let openClip = NSMenuItem(
            title: S.menuCompareClipboard,
            action: #selector(MainWindowController.compareWithClipboard(_:)),
            keyEquivalent: "v")
        openClip.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(openClip)
        // 片方だけ選び直す。ドロップなら左半分が A、右半分が B。
        fileMenu.addItem(.separator())
        let ra = NSMenuItem(title: S.menuReplaceA, action: #selector(MainWindowController.replaceA(_:)), keyEquivalent: "1")
        ra.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(ra)
        let rb = NSMenuItem(title: S.menuReplaceB, action: #selector(MainWindowController.replaceB(_:)), keyEquivalent: "2")
        rb.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(rb)
        let pasteLeft = NSMenuItem(
            title: S.menuPasteA,
            action: #selector(MainWindowController.replaceLeftWithClipboard(_:)),
            keyEquivalent: "")
        fileMenu.addItem(pasteLeft)
        let pasteRight = NSMenuItem(
            title: S.menuPasteB,
            action: #selector(MainWindowController.replaceRightWithClipboard(_:)),
            keyEquivalent: "")
        fileMenu.addItem(pasteRight)
        fileMenu.addItem(.separator())
        fileMenu.addItem(NSMenuItem(title: S.menuOpenEditorA, action: #selector(MainWindowController.openLeftInEditor(_:)), keyEquivalent: ""))
        fileMenu.addItem(NSMenuItem(title: S.menuOpenEditorB, action: #selector(MainWindowController.openRightInEditor(_:)), keyEquivalent: ""))
        fileMenu.addItem(.separator())
        // ⌘⌫ で組を消す（窓はそのまま）。⌘W は窓ごと閉じる。
        let clear = NSMenuItem(title: S.menuClear, action: #selector(MainWindowController.clearComparison(_:)), keyEquivalent: "\u{8}")
        clear.keyEquivalentModifierMask = [.command]
        fileMenu.addItem(clear)
        // ⌘⇧T で、閉じた比較を新しいものから 1 つずつ開き直す（ブラウザの「閉じたタブを開く」と同じ）。
        let reopen = NSMenuItem(title: S.menuReopenClosed, action: #selector(MainWindowController.reopenClosedComparison(_:)), keyEquivalent: "t")
        reopen.keyEquivalentModifierMask = [.command, .shift]
        fileMenu.addItem(reopen)
        let tm = NSMenuItem(title: S.menuTimeMachine, action: #selector(MainWindowController.openTimeMachineSnapshot(_:)), keyEquivalent: "t")
        tm.keyEquivalentModifierMask = [.command, .option]
        fileMenu.addItem(tm)
        fileMenu.addItem(NSMenuItem(title: S.t("保存", "Save"), action: #selector(MainWindowController.saveEdits(_:)), keyEquivalent: "s"))
        fileMenu.addItem(withTitle: S.menuClose, action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        // 編集メニュー。無いと、入力欄（パスを指定して開く・設定）で ⌘V ⌘C ⌘X ⌘A が効かない。
        // 元に戻す（⌘Z）は入れない ── ⌘Z は「マージ ▸ 適用を元に戻す」が使っている。
        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: S.menuEdit)
        editMenu.addItem(withTitle: S.menuCut, action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: S.menuCopy, action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: S.menuPaste, action: #selector(MainWindowController.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: S.menuSelectAll, action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let viewItem = NSMenuItem()
        let viewMenu = NSMenu(title: S.menuView)
        // ⌘↑ / ⌘↓ は Mac 標準の「先頭／末尾へ」。fn+↑↓（PageUp／PageDown）は表が受ける標準のページ送り。
        let top = NSMenuItem(title: S.menuScrollTop, action: #selector(MainWindowController.scrollToTop(_:)), keyEquivalent: String(UnicodeScalar(NSUpArrowFunctionKey)!))
        top.keyEquivalentModifierMask = [.command]
        viewMenu.addItem(top)
        let bottom = NSMenuItem(title: S.menuScrollBottom, action: #selector(MainWindowController.scrollToBottom(_:)), keyEquivalent: String(UnicodeScalar(NSDownArrowFunctionKey)!))
        bottom.keyEquivalentModifierMask = [.command]
        viewMenu.addItem(bottom)
        viewMenu.addItem(.separator())
        // ⌥↓ / ⌥↑ で次・前の違いへ（以前は ⌘↓ / ⌘↑ だった）。
        let next = NSMenuItem(title: S.menuNextSpot, action: #selector(MainWindowController.nextSpot(_:)), keyEquivalent: String(UnicodeScalar(NSDownArrowFunctionKey)!))
        next.keyEquivalentModifierMask = [.option]
        viewMenu.addItem(next)
        let prev = NSMenuItem(title: S.menuPrevSpot, action: #selector(MainWindowController.previousSpot(_:)), keyEquivalent: String(UnicodeScalar(NSUpArrowFunctionKey)!))
        prev.keyEquivalentModifierMask = [.option]
        viewMenu.addItem(prev)
        viewMenu.addItem(.separator())
        // テキストの並べ方（自動・左右・1 列）。VS Code の Inline / Side by Side / Automatic と同じ 3 択。
        let layoutItem = NSMenuItem(title: S.menuTextLayout, action: nil, keyEquivalent: "")
        let layoutMenu = NSMenu(title: S.menuTextLayout)
        for (title, action) in [(S.menuLayoutAutomatic, #selector(setLayoutAutomatic(_:))),
                                (S.menuLayoutSideBySide, #selector(setLayoutSideBySide(_:))),
                                (S.menuLayoutUnified, #selector(setLayoutUnified(_:)))] {
            layoutMenu.addItem(NSMenuItem(title: title, action: action, keyEquivalent: ""))
        }
        layoutItem.submenu = layoutMenu
        viewMenu.addItem(layoutItem)
        let editMode = NSMenuItem(title: S.t("編集モード", "Edit Mode"), action: #selector(MainWindowController.toggleEditMode(_:)), keyEquivalent: "e")
        editMode.keyEquivalentModifierMask = [.command]
        viewMenu.addItem(editMode)
        let history = NSMenuItem(title: S.t("履歴", "History"), action: #selector(MainWindowController.toggleHistory(_:)), keyEquivalent: "y")
        history.keyEquivalentModifierMask = [.command]
        viewMenu.addItem(history)
        viewItem.submenu = viewMenu
        main.addItem(viewItem)

        let mergeItem = NSMenuItem()
        let mergeMenu = NSMenu(title: S.menuMerge)
        let applyRight = NSMenuItem(title: S.menuApplyToRight, action: #selector(MainWindowController.applyLeftToRight(_:)), keyEquivalent: String(UnicodeScalar(NSRightArrowFunctionKey)!))
        applyRight.keyEquivalentModifierMask = [.command, .option]
        mergeMenu.addItem(applyRight)
        let applyLeft = NSMenuItem(title: S.menuApplyToLeft, action: #selector(MainWindowController.applyRightToLeft(_:)), keyEquivalent: String(UnicodeScalar(NSLeftArrowFunctionKey)!))
        applyLeft.keyEquivalentModifierMask = [.command, .option]
        mergeMenu.addItem(applyLeft)
        mergeMenu.addItem(.separator())
        // 編集メニューが無いので ⌘Z は空いている。書いたファイルを、適用の直前の中身へ戻す。
        let undoMerge = NSMenuItem(title: S.menuUndoMerge, action: #selector(MainWindowController.undoMerge(_:)), keyEquivalent: "z")
        undoMerge.keyEquivalentModifierMask = [.command]
        mergeMenu.addItem(undoMerge)
        let redoMerge = NSMenuItem(title: S.menuRedoMerge, action: #selector(MainWindowController.redoMerge(_:)), keyEquivalent: "z")
        redoMerge.keyEquivalentModifierMask = [.command, .shift]
        mergeMenu.addItem(redoMerge)
        mergeItem.submenu = mergeMenu
        main.addItem(mergeItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: S.menuWindow)
        windowMenu.addItem(withTitle: S.t("しまう", "Minimize"), action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = windowMenu
        main.addItem(windowItem)
        NSApp.windowsMenu = windowMenu

        NSApp.mainMenu = main
    }
}

/// ライセンスの状態と窓。**この app は全部が有償**なので、MrkEditor のように core へ
/// 「権利」を差し込む形ではなく、ここが状態を持つだけ。何を制限するか（試用の形）は未決で、
/// いまは窓とメニューだけ ── 販売設定が空のあいだは「販売の準備中」と出て、ネットへ出ない。
@MainActor
final class LicenseController {
    private let config: LicenseConfig
    private let license: LicenseManager
    private(set) var state: LicenseState { didSet { NotificationCenter.default.post(name: .accessChanged, object: nil) } }
    private var window: LicenseWindowController?
    private let trialStore: TrialStore

    init(config: LicenseConfig = .shipping) {
        self.config = config
        self.license = config.makeManager()
        // 起動時はネットワークに触らない（保存済みの答えだけを見る）。
        self.state = CaptureMode.isEnabled ? .none : license.currentState()
        // 試用の始まりは、ライセンスと同じ Keychain のサービスに別の鍵で。
        self.trialStore = TrialStore(store: KeychainSecretStore(service: config.keychainService), secret: config.recordSecret)
    }

    var isEntitled: Bool { state.isEntitled }

    /// いま比較してよいか。買っていれば常に。買っていなければ試用の間だけ。
    var access: Access {
        if CaptureMode.isEnabled { return .licensed }
        if isEntitled { return .licensed }
        var now = Date()
        #if DEBUG
        // 試用切れの画面を見るための逃げ道。配布ビルドには存在しない。
        //   MRKDIFF_TRIAL_DAYS_AGO=20 open -a "MrkDiff"
        if let raw = ProcessInfo.processInfo.environment["MRKDIFF_TRIAL_DAYS_AGO"], let days = Double(raw) {
            now = trialStore.trial().start.addingTimeInterval(days * 86_400)
        }
        #endif
        switch trialStore.trial().state(now: now) {
        case .active(let until):  return .trial(until: until)
        case .expired(let since): return .expired(since: since)
        }
    }

    /// 起動後に 1 度。再検証は裏で、失敗しても何も起きない（猶予の中なら状態は変わらない）。
    func activate() {
        Task { @MainActor in
            let refreshed = await license.refresh()
            self.state = refreshed
            self.window?.show(state: refreshed, keySuffix: self.license.displayKey())
        }
    }

    func openWindow() {
        let controller = window ?? LicenseWindowController(
            config: config,
            activate: { [weak self] key in
                guard let self else { return .none }
                let s = try await self.license.activate(key: key)
                self.state = s
                return s
            },
            deactivate: { [weak self] in
                guard let self else { return (.none, true) }
                let released = await self.license.deactivate()
                self.state = .none
                return (.none, released)
            }
        )
        window = controller
        controller.show(state: state, keySuffix: license.displayKey())
    }
}

extension Notification.Name {
    /// ライセンスの状態が変わった（鍵を入れた・外した）。窓が表示を引き直す。
    static let accessChanged = Notification.Name("MrkDiff.accessChanged")
}

/// 「パスを指定して開く」のフォーム組み立て、入力欄（Esc 処理）、左右「選ぶ…」ボタンの動き。
/// 検索欄は Esc を自分で受けるので、文字があれば欄を空にし、空ならダイアログを閉じる。
@MainActor
final class PathDialogHelper: NSObject, NSSearchFieldDelegate {
    let left: NSSearchField
    let right: NSSearchField
    private(set) var pickedLeft: OpenSelection.PickedPath?
    private(set) var pickedRight: OpenSelection.PickedPath?

    override init() {
        left = Self.makeField()
        right = Self.makeField()
        super.init()
        left.delegate = self
        right.delegate = self
    }

    private static func makeField() -> NSSearchField {
        // 検索欄の形にして、右端の「×」で空にできるようにする（虫眼鏡は要らないので外す）。
        // 1 行で、はみ出したぶんは横に流れる。
        let field = NSSearchField()
        (field.cell as? NSSearchFieldCell)?.searchButtonCell = nil
        field.placeholderString = S.pathPlaceholder
        field.widthAnchor.constraint(equalToConstant: 420).isActive = true
        return field
    }

    func makeForm() -> NSView {
        func row(_ title: String, field: NSSearchField, chooseAction: Selector) -> NSStackView {
            let label = NSTextField(labelWithString: title)
            label.alignment = .right
            label.widthAnchor.constraint(equalToConstant: 38).isActive = true
            let choose = NSButton(title: S.prefsChooseEditor, target: self, action: chooseAction)
            choose.bezelStyle = .rounded
            choose.setContentHuggingPriority(.required, for: .horizontal)
            choose.setContentCompressionResistancePriority(.required, for: .horizontal)
            let stack = NSStackView(views: [label, field, choose])
            stack.orientation = .horizontal
            stack.alignment = .centerY
            stack.spacing = 8
            return stack
        }
        let form = NSStackView(views: [
            row(S.left, field: left, chooseAction: #selector(chooseLeft(_:))),
            row(S.right, field: right, chooseAction: #selector(chooseRight(_:))),
        ])
        form.orientation = .vertical
        form.alignment = .leading
        form.spacing = 8
        form.layoutSubtreeIfNeeded()
        form.frame = NSRect(origin: .zero, size: form.fittingSize)
        return form
    }

    @objc func chooseLeft(_ sender: Any?) { choose(isLeft: true) }
    @objc func chooseRight(_ sender: Any?) { choose(isLeft: false) }

    func recordPicked(_ url: URL, isLeft: Bool) {
        let field = isLeft ? left : right
        field.abortEditing()
        field.stringValue = url.path
        let picked = OpenSelection.PickedPath(text: url.path, url: url)
        if isLeft { pickedLeft = picked } else { pickedRight = picked }
    }

    private func choose(isLeft: Bool) {
        let field = isLeft ? left : right
        let panel = NSOpenPanel()
        panel.message = isLeft ? S.chooseA : S.chooseB
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.directoryURL = OpenSelection.initialDirectory(for: field.stringValue, picked: isLeft ? pickedLeft : pickedRight)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        recordPicked(url, isLeft: isLeft)
        field.window?.makeFirstResponder(field)
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let control = obj.object as? NSControl else { return }
        if control === left { pickedLeft = nil } else if control === right { pickedRight = nil }
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard let control = obj.object as? NSControl else { return }
        if control === left, control.stringValue != pickedLeft?.text { pickedLeft = nil }
        else if control === right, control.stringValue != pickedRight?.text { pickedRight = nil }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        if control.stringValue.isEmpty {
            NSApp.stopModal(withCode: .alertSecondButtonReturn)
        } else {
            control.stringValue = ""
            textView.string = ""
            if control === left { pickedLeft = nil } else if control === right { pickedRight = nil }
        }
        return true
    }
}
