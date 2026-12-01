import AppKit
import MrDiffCore

/// ⌘V（ペースト）を、テキスト入力欄の編集中を除いて、`MainWindowController.paste` へ回す窓。
@MainActor
private final class ComparisonWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // ⌘V（ペースト）が押されたとき
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           event.charactersIgnoringModifiers == "v" {
            // テキスト入力欄が編集中なら標準のテキストペーストに任せる
            if let responder = firstResponder as? NSTextView, responder.isFieldEditor {
                return super.performKeyEquivalent(with: event)
            }
            if let controller = windowController as? MainWindowController {
                controller.paste(nil)
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// 1 つの窓。左にタブ（開いている比較の一覧）、真ん中より右がいつもの中身
/// （名前と要約・表・違いの一覧）。タブ 1 つが「A と B の組」1 つぶん（`Session`）。
///
/// 種類は**中身で決める**（CLI と同じ規則: UTF-8 で NUL が無ければテキスト）。
/// 両方テキストなら 2 画面テキスト ── 両方が JSON として／YAML の部分集合として読めれば、
/// キーをソートして整形した正規化テキストに直してから同じ表へ（`load` を見る）。
/// それ以外は Hex。片方だけテキストのときも Hex ── CLI は「比べない」と断るが、
/// GUI では見せてしまうほうが役に立つ（バイトは並べられる）。
@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation,
    NSToolbarDelegate, NSToolbarItemValidation {

    private let labelA = NSTextField(labelWithString: S.left)
    private let labelB = NSTextField(labelWithString: S.right)
    private let summary = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: S.dropHint)
    private let hintAlt = NSTextField(labelWithString: S.dropHintAlt)
    private let hintStack = NSStackView()
    /// 直近に比べた組。空の窓を実用で埋める（Beyond Compare の Home View と同じ考え方）。
    private let recentHeader = NSTextField(labelWithString: S.recentHeader)
    private let recentList = NSStackView()
    /// hintStack の下敷き。
    private let hintCard = NSVisualEffectView()
    /// 見出しの地（設定で色を変えられる）。
    private let headerBox = NSView()
    private let spots = SpotList()
    private let paneHost = NSView()
    /// 左のタブ一覧（開いている比較）。
    private let tabs = TabSidebar()
    /// 「N 件を適用」の、残り（違いの番号・書き換える側）。1 件ずつ、読み直しを待って進める。
    private var checkedQueue: [(Int, TextRows.MergeTarget)] = []
    private var checkedSession: Session?
    private var afterReload = false
    /// テキスト比較の下の「N 件を適用」の帯（真ん中の矢印でチェックを入れたとき）。フォルダ比較と同じ作り。
    private let textApplyBar = NSStackView()
    private let textApplyButton = AccentButton()
    private let textClearButton = NSButton(title: "", target: nil, action: nil)
    /// 左のタブ一覧の幅（タブが 1 つ以下のときは 0 ＝隠す）。
    private var tabsWidth: NSLayoutConstraint?
    /// タブが 1 つしか無いとき、左の一覧は、見出しが 1 行あるだけで、情報が無い（幅を取るだけ）。2 つ以上になったら出す。
    static func tabSidebarWidth(tabCount: Int) -> CGFloat { tabCount >= 2 ? 200 : 0 }
    /// 閉じた比較（⌘⇧T で、いちばん新しいものから開き直す）。窓ごと。
    private var closedComparisons = ClosedComparisons()
    /// 買っていない人向けの 1 行（試用中 ── ◯月◯日 ◯:◯◯ まで）。買っていれば空。
    private let accessNote = NSTextField(labelWithString: "")
    private lazy var statusBar = StatusBar(summary: summary, accessNote: accessNote)
    private lazy var pathA = PathBarView(fallback: labelA)
    private lazy var pathB = PathBarView(fallback: labelB)
    private let spotsPopover = NSPopover()
    private let historyPanel = HistoryPanel()
    private let bodySplit = NSSplitView()
    private var historyKey: URL?
    /// 履歴で比べている変更（行の id）と、読んだ版の中身。
    private var selectedHistoryID: String?
    private var historyData: [String: Data] = [:]
    /// プレビュー中の、左右の見出し（A 後 / B 前）。nil なら、現在のファイルの名前。
    private var previewNames: (a: String, b: String)?
    private var historyToken = UUID()
    private static let historyVisibleKey = "MrkDiff.historyVisible"
    private var historyVisible: Bool {
        get { UserDefaults.standard.object(forKey: Self.historyVisibleKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.historyVisibleKey) }
    }
    /// 試用が終わったときに表の代わりに出す板。
    private let lock = LockView()
    private let access: () -> Access
    private let openLicense: () -> Void
    private let purchaseURL: URL?

    /// 1 タブぶんの状態。表の View も持つ ── タブを切り替えても作り直さない
    /// （スクロール位置や選んでいた違いがそのまま残る）。
    private struct MergeRecord {
        let id: Int64?
        let url: URL
        let before: Data
        let after: Data
        /// この適用の前後の、適用した行の目印の全部（戻す・やり直すで、そのまま差し替える）。
        let marksBefore: [TextRows.Mark]
        let marksAfter: [TextRows.Mark]
        /// 適用した違いの添字（戻す・やり直すあとに選んでおく違い）。
        let spot: Int

        init(id: Int64? = nil, url: URL, before: Data, after: Data, marksBefore: [TextRows.Mark], marksAfter: [TextRows.Mark], spot: Int) {
            self.id = id
            self.url = url
            self.before = before
            self.after = after
            self.marksBefore = marksBefore
            self.marksAfter = marksAfter
            self.spot = spot
        }

        init(persisted: TimeMachineStore.PersistedMergeRecord) {
            let decoder = JSONDecoder()
            let marksBefore = (try? decoder.decode([TextRows.Mark].self, from: Data(persisted.marksBeforeJSON.utf8))) ?? []
            let marksAfter = (try? decoder.decode([TextRows.Mark].self, from: Data(persisted.marksAfterJSON.utf8))) ?? []
            self.init(
                id: persisted.id,
                url: persisted.targetURL,
                before: persisted.beforeData,
                after: persisted.afterData,
                marksBefore: marksBefore,
                marksAfter: marksAfter,
                spot: persisted.spotIndex
            )
        }
    }

    private final class Session {
        var urlA: URL?
        var urlB: URL?
        /// ssh 先の側。あれば、その側の `url` は取ってきた手元の写し（フォルダなら空の置き場）で、
        /// 画面に出す名前・書き戻し・エディタで開く、は ssh 先のものとして扱う。
        var remoteA: RemoteSpec?
        var remoteB: RemoteSpec?
        var hasRemote: Bool { remoteA != nil || remoteB != nil }
        /// 取ってきた ssh 先のファイルの置き場。このタブが無くなったら消す。
        var tempRoot: URL?
        /// クリップボードから取ってきた一時ファイルの置き場とフラグ。
        var isClipboardA = false
        var isClipboardB = false
        var clipboardRootA: URL?
        var clipboardRootB: URL?
        deinit {
            if let tempRoot { try? FileManager.default.removeItem(at: tempRoot) }
            if let clipboardRootA { try? FileManager.default.removeItem(at: clipboardRootA) }
            if let clipboardRootB { try? FileManager.default.removeItem(at: clipboardRootB) }
        }
        /// 1 つだけドロップされたとき、もう 1 つを待つ。
        var pendingA: URL?
        var pane: DiffPane?
        var labelAText = S.left
        var labelBText = S.right
        var summaryText = ""
        /// この比較の中身を、履歴に残していないか（Terraform の state / plan）。Time Machine の空の理由を、変えるために持つ。
        var keptOutOfHistory = false
        /// 履歴に残さない理由（Time Machine の空の文言に使う）。残していないときは nil。
        var keptOutReason: String?
        var windowTitle = "MrkDiff"
        var loadError: String?
        /// 「適用」で書いたファイルの、書く前と書いた後の中身（新しい順に積む。⌘Z で 1 つずつ戻す）。
        var mergeHistory: [MergeRecord] = []
        /// 戻したぶん（⌘⇧Z でやり直す）。新しく適用したら捨てる。
        var mergeRedo: [MergeRecord] = []
        /// 適用・戻す・やり直しのあと、読み直した表を先頭の違いへ飛ばさず、この位置に戻す。
        /// `onLeft` は、行番号がどちらのファイルのものか（書き換えなかったほうのファイル）。
        var keepPosition: (line: Int, onLeft: Bool, spot: Int)?
        /// 適用で持ってきた行の目印。同じ 2 つのファイルを開いている間は残して、表を読み直すたびに
        /// 塗る（別の組み合わせを開いたら捨てる）。
        var mergeMarks: [TextRows.Mark] = []
        /// 編集モード（左右をテキストエディタにする）。小さい、生のテキストの比較だけで効く。
        var editMode: Bool = {
            #if DEBUG
            // 動作確認用：編集モードで起動する。配布ビルドには存在しない。
            //   MRKDIFF_EDIT_MODE=1 open -n ".build/MrkDiff Dev.app" …
            return ProcessInfo.processInfo.environment["MRKDIFF_EDIT_MODE"] == "1"
            #else
            return false
            #endif
        }()

        /// タブに出す短い名前。
        var tabTitle: String {
            let nameA = remoteA?.tabName ?? (isClipboardA ? S.clipboard : urlA?.lastPathComponent)
            let nameB = remoteB?.tabName ?? (isClipboardB ? S.clipboard : urlB?.lastPathComponent)
            switch (nameA, nameB) {
            case let (a?, b?): return "\(a) ↔ \(b)"
            case let (a?, nil): return a
            default: return S.newTabTitle
            }
        }
    }

    private var sessions: [Session] = [Session()]
    private var activeIndex = 0
    private var current: Session { sessions[activeIndex] }
    private var previewPane: DiffPane?

    // 既存のメソッドをタブ対応のために書き換えずに済むよう、"今のタブ" への読み書きにする。
    private var pane: DiffPane? {
        get { previewPane ?? current.pane }
        set { current.pane = newValue }
    }
    private var urlA: URL? {
        get { current.urlA }
        set { current.urlA = newValue }
    }
    private var urlB: URL? {
        get { current.urlB }
        set { current.urlB = newValue }
    }
    private var pendingA: URL? {
        get { current.pendingA }
        set { current.pendingA = newValue }
    }
    /// 今のタブの表が Hex（バイナリ）か。エディタで開く先を選ぶときに聞く。
    private var isBinaryPane: Bool { pane is HexTable }
    private let timelineBar = TimeMachineTimelineBar()

    init(access: @escaping () -> Access, openLicense: @escaping () -> Void, purchaseURL: URL?) {
        self.access = access
        self.openLicense = openLicense
        self.purchaseURL = purchaseURL
        let window = ComparisonWindow(contentRect: NSRect(x: 0, y: 0, width: 1300, height: 680),
                                      styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                      backing: .buffered, defer: false)
        window.title = "MrkDiff"
        window.minSize = NSSize(width: 1220, height: 400)
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.nextResponder = self
        window.center()
        buildLayout()
        buildToolbar()
        spots.onSelect = { [weak self] i in self?.pane?.reveal(spot: i) }
        spots.onChange = { [weak self] in
            guard let self else { return }
            self.statusBar.setSpots(index: self.spots.selected, count: self.spots.titles.count)
        }
        timelineBar.onSnapshotSelected = { [weak self] snapshot, url in
            self?.previewSnapshot(snapshot, targetURL: url)
        }
        timelineBar.onRestore = { [weak self] snapshot, url in
            self?.restoreSnapshot(snapshot, targetURL: url)
        }
        timelineBar.onClose = { [weak self] in
            self?.closeTimelineBar()
        }
        timelineBar.onToggleShowAllLines = { [weak self] _ in
            self?.timelineBar.refreshCurrentSnapshot()
        }
        tabs.onSelect = { [weak self] i in self?.activate(i) }
        tabs.onClose = { [weak self] i in self?.closeTab(at: i) }
        reloadTabs()
        refreshRecents(showing: !CaptureMode.isEnabled)
        applyAccess()
        NotificationCenter.default.addObserver(forName: .accessChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyAccess() }
        }
        applyColors()
        NotificationCenter.default.addObserver(forName: .settingsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyColors(); self?.refreshNameLabels() }
        }
        NotificationCenter.default.addObserver(forName: .textOptionsChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadTextOptions() }
        }
    }

    /// 空白無視・強制テキストの拡張子が変わった。塗り直しでは済まない（比較そのものが
    /// 変わる）ので、URL の揃っているタブだけ読み直す ── フォルダ一覧や空タブはそのまま。
    private func reloadTextOptions() {
        for session in sessions {
            guard let a = session.urlA, let b = session.urlB else { continue }
            reload(a: a, b: b, target: session)
        }
    }

    /// 配色（ヘッダー・一覧・窓の明暗）。表と画像は各ペインが自分で見る。
    private func applyColors() {
        let t = Theme.current()
        window?.appearance = t.appearanceName.map { NSAppearance(named: $0) } ?? nil
        headerBox.wantsLayer = true
        headerBox.layer?.backgroundColor = (t.isSystem ? NSColor.clear : t.chromeBackground).cgColor
        window?.backgroundColor = t.isSystem ? .windowBackgroundColor : t.chromeBackground
        for l in [labelA, labelB] { l.textColor = t.chromeText }
        summary.textColor = t.chromeSecondaryText
        accessNote.textColor = t.chromeSecondaryText
        spots.applyColors()
        statusBar.applyColors(t)
        historyPanel.applyColors(t)
        tabs.applyColors()
    }

    // MARK: - 試用・ライセンス

    /// 買っていなければ 1 行出す。試用が終わっていれば表を隠して板を出す。
    private func applyAccess() {
        switch access() {
        case .licensed:
            accessNote.stringValue = ""
            lock.isHidden = true
        case .trial(let until):
            accessNote.stringValue = S.trialUntil(until)
            lock.isHidden = true
        case .expired:
            accessNote.stringValue = S.trialOver
            lock.isHidden = false
            lock.window?.makeFirstResponder(nil)
        }
        accessNote.isHidden = accessNote.stringValue.isEmpty
    }

    /// 試用が終わっていれば何もさせない（ドロップ・開く・メニュー）。
    private var mayUse: Bool { access().allowsUse }

    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    // MARK: - タブ

    /// 新しい比較をタブとして開く。**今のタブがまだ空なら、そこへ入れる**
    /// （空タブを積み上げない）。フォルダ一覧の行を開いたときも、ここを通る。
    func openNewComparison(a: URL, b: URL) {
        guard mayUse else { NSSound.beep(); return }
        closeTimelineBar()
        if current.urlA != nil || current.urlB != nil || current.pendingA != nil || current.hasRemote {
            sessions.append(Session())
            activeIndex = sessions.count - 1
        }
        load(a: a, b: b)
    }

    /// 3-way マージを、新しいタブで開く（自分・共通の元・相手。`output` は、結果を書き出す先）。
    /// 開けたら true。開けなかったら false（`git mergetool` から呼ばれたときは、呼び出し側が、終了コード 1 で終わる）。
    @discardableResult
    func openMerge3(mine: URL, base: URL, theirs: URL, output: URL?, waitForExit: Bool = false) -> Bool {
        guard mayUse else { NSSound.beep(); return false }
        switch Merge3Pane.load(mine: mine, base: base, theirs: theirs, output: output, allowMissingBase: waitForExit) {
        case .failure(let error):
            FileHandle.standardError.write(Data(("MrkDiff: " + error.message + "\n").utf8))
            #if DEBUG
            let silent = ProcessInfo.processInfo.environment["MRKDIFF_MERGE3_AUTO"] != nil   // 自動確認では、止まらない
            #else
            let silent = false
            #endif
            if !silent {
                let alert = NSAlert()
                alert.messageText = S.t("3-way マージを開けません", "Cannot open the 3-way merge")
                alert.informativeText = error.message
                alert.runModal()
            }
            return false
        case .success(let merge):
            closeTimelineBar()
            if current.urlA != nil || current.urlB != nil || current.pendingA != nil || current.hasRemote {
                sessions.append(Session())
                activeIndex = sessions.count - 1
            }
            let session = current
            session.urlA = mine; session.urlB = theirs
            session.labelAText = S.t("自分", "Mine"); session.labelBText = S.t("相手", "Theirs")
            session.summaryText = merge.summary
            session.windowTitle = "\(mine.lastPathComponent) ⇄ \(theirs.lastPathComponent) — MrkDiff"
            session.pane = merge
            if waitForExit { MergeToolRun.pane = merge }
            merge.onDirtyChange = { [weak self] _ in self?.refreshDirtyUI() }
            merge.onChanged = { [weak self, weak merge, weak session] in
                guard let self, let merge, let session, session === self.current else { return }
                self.spots.titles = merge.spotTitles
                self.summary.stringValue = merge.summary
                session.summaryText = merge.summary
            }
            reloadTabs()
            renderActiveSession()
            #if DEBUG
            runAutoMerge(merge)
            #endif
            // 表の大きさが決まってから、最初の競合へ動く。
            DispatchQueue.main.async { [weak self, weak merge] in
                guard let self, let merge, !merge.spotTitles.isEmpty else { return }
                let first = merge.currentSpotForTesting ?? 0
                merge.reveal(spot: first)
                self.spots.select(first)
            }
            return true
        }
    }

    /// 「パスを指定して開く」。両方あれば新しいタブで比べる。片方だけなら、その側だけ差し替える
    /// （「左を選び直す」と同じ扱い）。
    func openPaths(left: URL?, right: URL?) {
        guard mayUse else { NSSound.beep(); return }
        switch (left, right) {
        case let (a?, b?): openNewComparison(a: a, b: b)
        case let (a?, nil): replace(a, forA: true)
        case let (nil, b?): replace(b, forA: false)
        case (nil, nil): break
        }
    }

    // MARK: - ssh 先との比較（`mrdiff --ssh` の GUI 版）

    /// 「パスを指定して開く」の、ssh 先も入りうる版。手元だけなら従来どおり（`openPaths`）。
    /// ssh 先を含むときは、もう片方が要る ── 指定した側と今のタブのもう片方を組にする。
    /// 返り値は、開けなかったときの理由（ダイアログに出す）。
    @discardableResult
    func openEndpoints(left: Endpoint?, right: Endpoint?) -> String? {
        guard mayUse else { NSSound.beep(); return nil }
        if left?.remote == nil, right?.remote == nil {
            openPaths(left: left?.localURL, right: right?.localURL)
            return nil
        }
        switch (left, right) {
        case let (a?, b?):
            openNewEndpoints(a: a, b: b)
        case let (a?, nil):
            guard let b = currentEndpoint(forA: false) else { return S.remoteNeedsBoth }
            replaceEndpoint(a, other: b, forA: true)
        case let (nil, b?):
            guard let a = currentEndpoint(forA: true) else { return S.remoteNeedsBoth }
            replaceEndpoint(b, other: a, forA: false)
        case (nil, nil): break
        }
        return nil
    }

    /// 今のタブの、`forA` 側の比べる先（ssh 先ならその指定、手元なら URL、クリップボードなら clipboard）。無ければ nil。
    private func currentEndpoint(forA: Bool) -> Endpoint? {
        if let remote = forA ? current.remoteA : current.remoteB { return .remote(remote) }
        let isClip = forA ? current.isClipboardA : current.isClipboardB
        let root = forA ? current.clipboardRootA : current.clipboardRootB
        if isClip, let url = forA ? urlA : urlB, let root { return .clipboard(url, tempRoot: root) }
        return (forA ? urlA : urlB).map { .local($0) }
    }

    /// 片方だけ差し替える（ssh 先・クリップボードを含む）。今のタブの中身を入れ替える ── 新しいタブにはしない。
    private func replaceEndpoint(_ endpoint: Endpoint, other: Endpoint, forA: Bool) {
        let epA = forA ? endpoint : other
        let epB = forA ? other : endpoint
        if epA.remote != nil || epB.remote != nil {
            loadEndpoints(a: epA, b: epB, in: current)
        } else {
            loadClipboardEndpoints(left: epA, right: epB, in: current)
        }
    }

    /// 新しい比較をタブとして開く。手元だけなら従来の `openNewComparison`。
    func openNewEndpoints(a: Endpoint, b: Endpoint) {
        if let localA = a.localURL, let localB = b.localURL, !a.isClipboard, !b.isClipboard {
            openNewComparison(a: localA, b: localB)
            return
        }
        guard mayUse else { NSSound.beep(); return }
        let tabInUse = current.urlA != nil || current.urlB != nil || current.pendingA != nil
            || current.hasRemote || current.isClipboardA || current.isClipboardB
        if tabInUse {
            sessions.append(Session())
            activeIndex = sessions.count - 1
        }
        if a.remote != nil || b.remote != nil {
            loadEndpoints(a: a, b: b, in: current)
        } else {
            loadClipboardEndpoints(left: a, right: b, in: current)
        }
    }

    /// クリップボードを含む手元同士の組を、タブに読み込む。
    private func loadClipboardEndpoints(left: Endpoint, right: Endpoint, in session: Session) {
        // 手元の URL が無い組は、読めない。状態（クリップボードの印・置き場）を書き換える前に、断る。
        guard let localA = left.localURL, let localB = right.localURL else { NSSound.beep(); return }
        session.isClipboardA = left.isClipboard
        session.isClipboardB = right.isClipboard
        session.clipboardRootA = left.clipboardTempRoot
        session.clipboardRootB = right.clipboardTempRoot
        session.remoteA = nil
        session.remoteB = nil
        reloadLocal(a: localA, b: localB, target: session)
    }

    /// ssh 先を含む組を、繋いで・取って・比べる。繋ぐ間はタブに「繋いでいます」を出し、裏で進める。
    /// 失敗は、そのタブに理由を出す（ダイアログは閉じたあとなので）。
    private func loadEndpoints(a: Endpoint, b: Endpoint, in session: Session) {
        guard mayUse else { NSSound.beep(); return }
        session.pendingA = nil
        if session.remoteA != a.remote || session.remoteB != b.remote || session.urlA != a.localURL || session.urlB != b.localURL {
            session.mergeMarks = []
        }
        session.remoteA = a.remote
        session.remoteB = b.remote
        session.urlA = a.localURL
        session.urlB = b.localURL
        session.pane = nil
        session.loadError = nil
        session.labelAText = S.left + "  " + a.display
        session.labelBText = S.right + "  " + b.display
        session.summaryText = S.remoteConnecting
        session.windowTitle = "\(a.shortName) ↔ \(b.shortName) — MrkDiff"
        // 前の取得の写しは、このタブでは使わない（取り直す）。
        if let old = session.tempRoot { try? FileManager.default.removeItem(at: old); session.tempRoot = nil }
        let root = RemoteScratch.newRoot()
        session.tempRoot = root
        reloadTabs()
        renderActiveSession()

        Task.detached(priority: .userInitiated) { [weak self] in
            let result: Result<Prepared, RemotePrepareError> = Result {
                do { return try Self.prepare(a, b, root: root) }
                catch let e as RemotePrepareError { throw e }
                catch { throw RemotePrepareError.failed(a.display, "\(error)") }
            }.mapError { ($0 as? RemotePrepareError) ?? .failed(a.display, "\($0)") }   // 想定外の型でも、落とさない
            await MainActor.run { [weak self] in self?.finishRemote(result, a: a, b: b, in: session) }
        }
    }

    /// 開いている ssh 先を含むタブを、取り直して読み直す（設定が変わったとき）。
    private func reloadRemote(_ session: Session) {
        guard let a = session.remoteA.map({ Endpoint.remote($0) }) ?? session.urlA.map({ Endpoint.local($0) }),
              let b = session.remoteB.map({ Endpoint.remote($0) }) ?? session.urlB.map({ Endpoint.local($0) }) else { return }
        loadEndpoints(a: a, b: b, in: session)
    }

    private enum Prepared {
        /// 2 つのファイル（ssh 先は取ってきた手元の写し）。
        case files(URL, URL)
        /// 2 つのフォルダの指紋の比べ（ssh 先の側の URL は空の置き場）。
        case folders(TreeDiff, URL, URL)
    }

    private enum RemotePrepareError: Error {
        case missing(String)
        case mismatch(String, String)
        case failed(String, String)

        var text: String {
            switch self {
            case .missing(let what):         return S.remoteMissing(what)
            case .mismatch(let a, let b):    return S.remoteMismatch(a, b)
            case .failed(let what, let why): return S.remoteFailed(what, why)
            }
        }
    }

    private func finishRemote(_ result: Result<Prepared, RemotePrepareError>, a: Endpoint, b: Endpoint, in session: Session) {
        // 繋いでいる間に、同じタブで別の組が開かれていたら、古い結果は捨てる。
        guard session.remoteA == a.remote, session.remoteB == b.remote else { return }
        switch result {
        case .failure(let error):
            session.loadError = error.text
            session.summaryText = ""
            if session === current { renderActiveSession() }
            reloadTabs()
        case .success(.files(let urlA, let urlB)):
            reloadLocal(a: urlA, b: urlB, target: session)
        case .success(.folders(let diff, let urlA, let urlB)):
            session.urlA = urlA
            session.urlB = urlB
            apply(.list(diff, roots: (a, b), kind: .folder, 0, 0), to: session)
        }
    }

    /// 裏で。種類を調べ、ファイルなら ssh 先のぶんを取り、フォルダなら指紋を取って比べる。
    nonisolated private static func prepare(_ a: Endpoint, _ b: Endpoint, root: URL) throws -> Prepared {
        func kind(_ e: Endpoint) throws -> RemoteAccess.Kind {
            switch e {
            case .local(let url), .clipboard(let url, _):
                var d: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &d) else { return .missing }
                return d.boolValue ? .directory : .file
            case .remote(let s):
                do { return try RemoteAccess.kind(of: s) }
                catch let f as RemoteAccess.Failure { throw RemotePrepareError.failed(s.display, f.message) }
            }
        }
        let ka = try kind(a), kb = try kind(b)
        if ka == .missing { throw RemotePrepareError.missing(a.display) }
        if kb == .missing { throw RemotePrepareError.missing(b.display) }
        guard ka == kb else { throw RemotePrepareError.mismatch(a.display, b.display) }

        func materialized(_ e: Endpoint, side: String) throws -> URL {
            switch e {
            case .local(let url), .clipboard(let url, _): return url
            case .remote(let s):
                let dest = root.appendingPathComponent(side).appendingPathComponent(s.lastPathComponent)
                do { try RemoteAccess.fetch(s, to: dest) }
                catch let f as RemoteAccess.Failure { throw RemotePrepareError.failed(s.display, f.message) }
                return dest
            }
        }
        if ka == .file {
            return .files(try materialized(a, side: "A"), try materialized(b, side: "B"))
        }
        func fingerprints(_ e: Endpoint) throws -> [String: String] {
            switch e {
            case .local(let url), .clipboard(let url, _): return try OpenSelection.localTreeFingerprints(url)
            case .remote(let s):
                do { return try RemoteAccess.fingerprints(s) }
                catch let f as RemoteAccess.Failure { throw RemotePrepareError.failed(s.display, f.message) }
            }
        }
        func placeholder(_ e: Endpoint, side: String) throws -> URL {
            switch e {
            case .local(let url), .clipboard(let url, _): return url
            case .remote(let s):
                let dir = root.appendingPathComponent(side).appendingPathComponent(s.lastPathComponent)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                return dir
            }
        }
        let l = try fingerprints(a), r = try fingerprints(b)
        let diff = TreeDiff.compare(leftPaths: l.keys.sorted(), rightPaths: r.keys.sorted(),
                                    leftHash: { l[$0] }, rightHash: { r[$0] })
        return .folders(diff, try placeholder(a, side: "A"), try placeholder(b, side: "B"))
    }

    /// 一覧を今のディスクの状態に合わせて組み直す。片方だけ待っている（`showing == false`）
    /// ときは出さない ── いま欲しいのは「もう 1 つ」であって、別の組の再選択ではない。
    private func refreshRecents(showing: Bool) {
        recentList.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let entries = showing && !CaptureMode.isEnabled ? RecentComparisons.all() : []
        recentHeader.isHidden = entries.isEmpty
        recentList.isHidden = entries.isEmpty
        for entry in entries {
            let a = URL(fileURLWithPath: entry.pathA)
            let b = URL(fileURLWithPath: entry.pathB)
            let row = RecentRow(title: "\(a.lastPathComponent)  ↔  \(b.lastPathComponent)")
            row.onClick = { [weak self] in self?.openRecent(entry, a: a, b: b) }
            recentList.addArrangedSubview(row)
        }
    }

    private func openRecent(_ entry: RecentComparisons.Entry, a: URL, b: URL) {
        guard FileManager.default.fileExists(atPath: a.path), FileManager.default.fileExists(atPath: b.path) else {
            NSSound.beep()
            RecentComparisons.remove(entry)
            refreshRecents(showing: true)
            return
        }
        openNewComparison(a: a, b: b)
    }

    private func activate(_ i: Int) {
        guard sessions.indices.contains(i), i != activeIndex else { return }
        previewPane = nil
        timelineBar.isHidden = true
        activeIndex = i
        reloadTabs()
        renderActiveSession()
    }

    /// タブを閉じる（ファイル ▸ 比較を消す・⌘⌫・ツールバー「消す」もここ）。
    /// 最後の 1 つを閉じても、窓は閉じない ── 代わりに空のタブへ戻る。
    private func closeTab(at i: Int) {
        guard sessions.indices.contains(i), resolveUnsaved(sessions[i]) else { return }
        // git mergetool から起動されたマージのタブを閉じたら、そこで終わる（終了コードは、終了の直前に返す）。
        if let waiting = MergeToolRun.pane, sessions[i].pane === waiting {
            NSApp.terminate(nil)
            return
        }
        closeTimelineBar()
        // 2 つ揃った比較だけ覚える（片方だけ待っているタブや空のタブは、戻す先が無い）。
        if let a = sessions[i].urlA, let b = sessions[i].urlB, !sessions[i].hasRemote {
            closedComparisons.push(.init(a: a, b: b))
        }
        sessions.remove(at: i)
        if sessions.isEmpty { sessions.append(Session()) }
        activeIndex = min(i, sessions.count - 1)
        reloadTabs()
        renderActiveSession()
    }

    private func reloadTabs() {
        tabs.reload(titles: sessions.map(\.tabTitle), active: activeIndex)
        let width = Self.tabSidebarWidth(tabCount: sessions.count)
        tabsWidth?.constant = width
        tabs.scrollView.isHidden = width == 0
    }

    // MARK: - 読み込み

    func load(a: URL, b: URL) {
        reload(a: a, b: b, target: current)
    }

    /// `load(a:b:)` の中身。設定変更で開いている複数のタブを読み直すときは、
    /// `target` に今のタブ以外も渡す（`Session` は private なので、この口も private）。
    private func reload(a: URL, b: URL, target: Session) {
        guard resolveUnsaved(target) else { return }   // 未保存の編集を、黙って捨てない
        // ssh 先を含む組は、取り直してから読む（手元の写しは、その取り直しの途中で作る）。
        if target.hasRemote { reloadRemote(target); return }
        reloadLocal(a: a, b: b, target: target)
    }

    /// 手元の 2 つ（ssh 先は取ってきた写し）を読んで比べる。
    private func reloadLocal(a: URL, b: URL, target: Session) {
        guard mayUse else { NSSound.beep(); return }
        let session = target
        session.pendingA = nil
        if session.urlA != a || session.urlB != b { session.mergeMarks = [] }
        session.urlA = a
        session.urlB = b
        let nameA = session.remoteA?.tabName ?? (session.isClipboardA ? S.clipboard : a.lastPathComponent)
        let nameB = session.remoteB?.tabName ?? (session.isClipboardB ? S.clipboard : b.lastPathComponent)
        let displayA = session.remoteA?.display ?? (session.isClipboardA ? S.clipboard : a.lastPathComponent)
        let displayB = session.remoteB?.display ?? (session.isClipboardB ? S.clipboard : b.lastPathComponent)
        session.labelAText = S.left + "  " + displayA
        session.labelBText = S.right + "  " + displayB
        session.summaryText = S.working
        session.windowTitle = "\(nameA) ↔ \(nameB) — MrkDiff"
        reloadTabs()
        renderActiveSession()

        // Settings は @MainActor。裏へ渡す前に、ここで読んでおく。
        let ignoreWS = Settings.ignoreWhitespace
        let forceText = Settings.forceTextExtensions
        let mergeMarks = session.mergeMarks
        // 拡張子での強制テキスト扱い。**中身の判定（`detectKind`）への手動上書き**
        // ── 中身がどう判定されても、登録した拡張子なら通す。
        // ローカル関数だと MainActor 隔離を引き継いで裏（Task.detached）から呼べないので、
        // 隔離を持たない `@Sendable` の値として渡す。
        let isText: @Sendable (URL, Data) -> Bool = { url, data in
            detectKind(data) == .text || forceText.contains(url.pathExtension.lowercased())
        }

        // 読むのと比べるのは裏で。1 GB でも窓が固まらない。
        Task.detached(priority: .userInitiated) { [weak self] in
            let loaded: Result<Loaded, Error> = Result {
                // フォルダ同士は一覧（どのファイルが違うか）。行を開けばその 2 本が新しいタブになる。
                if Self.isDirectory(a) && Self.isDirectory(b) {
                    let d = try Self.compareLocalFolders(a, b)
                    return .list(d, roots: (.local(a), .local(b)), kind: .folder, 0, 0)
                }
                // 小さいファイルは、メモリに写さずに読む（写したままだと、別のプログラムがファイルを縮めたとき、
                // 触った所でクラッシュする。編集の保存の基準としても持ち続けるので、実体を持つ）。
                func read(_ url: URL) throws -> Data {
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    return try Data(contentsOf: url, options: size > 8_000_000 ? .mappedIfSafe : [])
                }
                // SQLite は、先頭 16 バイトで見分け、スキーマだけを比べる（行のデータは、読まない）。
                // ファイル全体を、メモリに読み込む前に振り分ける（数 GB の DB でも、固まらない）。
                var sqliteFallbackReason: String?
                switch SQLiteText.decide(a, b) {
                case .schema(let sq):
                    let rows = TextRows(diff: compareText(TextSource(text: sq.left, ignoreWhitespace: false),
                                                          TextSource(text: sq.right, ignoreWhitespace: false)))
                    let size: (URL) -> Int = { ((try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize) ?? 0 }
                    return .sqlite(rows, sq.changed, size(a), size(b))
                case .unreadable(let reason):
                    // 壊れた・ロックされた DB は、これまでどおり 16 進で見られるようにする。理由は、画面に出す。
                    sqliteFallbackReason = reason
                case .ordinary:
                    break
                }
                let da = try read(a)
                let db = try read(b)
                if isText(a, da) && isText(b, db) {
                    // Terraform の state / plan は、秘密を伏せる専用の経路で比べる（普通の JSON の経路に乗せると、
                    // パスワードが画面に平文で出る）。片方だけが Terraform なら、比べずに断る（`MixedError`）。
                    switch CompareEntry.decide(da, db) {
                    case .refused: throw TerraformText.MixedError()
                    case .terraform(let left, let right, let hidden):
                        let rows = TextRows(diff: compareText(TextSource(text: left, ignoreWhitespace: ignoreWS),
                                                              TextSource(text: right, ignoreWhitespace: ignoreWS)))
                        return .terraform(rows, hidden, da.count, db.count)
                    case .ordinary: break
                    }
                    // JSON/YAML として両方読めたら、キーをソートして整形した正規化テキストへ
                    // 直してから、いつもの 2 画面テキスト diff に掛ける。**表は増やさない**
                    // ── 一覧だけの画面は「パスと状態だけでは何が変わったか分からない」で
                    // 突き返した（2026-09-15）。正規化すれば「キーの順だけ違う」は同じ文字列に
                    // なって消え、行内ハイライトと文脈は今までどおり見える。
                    if let (va, _) = parseStructured(da), let (vb, _) = parseStructured(db) {
                        // 整形し直した表示。書き戻すと無関係な書式まで変わるので merge は出さない。
                        let pa = prettyPrintWithPaths(va), pb = prettyPrintWithPaths(vb)
                        let textA = TextSource(text: pa.text, ignoreWhitespace: ignoreWS)
                        let textB = TextSource(text: pb.text, ignoreWhitespace: ignoreWS)
                        let textRows = TextRows(diff: compareText(textA, textB))

                        // 「JSON 正規化を GUI に繋ぐ」── パス単位の構造差分（公開コアの
                        // `StructuredDiff`）を、行 diff の hunk のラベルに変える。hunk の境界
                        // （reveal の対象）はいつもどおり行 diff のまま、ラベルだけ差し替える。
                        let changesByPath = Dictionary(compareStructured(va, vb).changes.map { ($0.path, $0) },
                                                       uniquingKeysWith: { a, _ in a })
                        let structuredLabels = textRows.hunks.map {
                            structuredHunkLabel(hunk: $0, rows: textRows.rows,
                                                linePathsA: pa.linePaths, linePathsB: pb.linePaths,
                                                changesByPath: changesByPath)
                        }
                        return .text(textRows, da.count, db.count, false, structuredLabels)
                    }
                    // 読めなければ CLI と同じく黙って素のテキストへ（`mrdiff` main.swift と同じ判断）。
                    let textA = TextSource(data: da, ignoreWhitespace: ignoreWS)
                    let textB = TextSource(data: db, ignoreWhitespace: ignoreWS)
                    return .text(TextRows(diff: compareText(textA, textB), marks: mergeMarks), da.count, db.count, true, nil)
                }
                // 種類の順は CLI と同じ：PDF は画像より先（ImageIO が PDF を 1 ページ目の画像として読むため）。
                if looksLikePDF(da) && looksLikePDF(db) {
                    let td: TextDiff? = {
                        guard let ta = PDFText.text(in: da), let tb = PDFText.text(in: db) else { return nil }
                        return compareText(TextSource(data: Data(ta.utf8), ignoreWhitespace: ignoreWS),
                                           TextSource(data: Data(tb.utf8), ignoreWhitespace: ignoreWS))
                    }()
                    return .pdf(da, db, try comparePDFs(da, db), td)
                }
                // zip は中身の一覧。両方に Word の本文があれば段落の行 diff。
                if let za = ZipArchive(data: da), let zb = ZipArchive(data: db) {
                    let fa = za.fingerprints, fb = zb.fingerprints
                    let parts = TreeDiff.compare(leftPaths: fa.keys.sorted(), rightPaths: fb.keys.sorted(),
                                                 leftHash: { fa[$0] }, rightHash: { fb[$0] })
                    if let ta = DocxText.text(in: za), let tb = DocxText.text(in: zb) {
                        let others = parts.rows.filter { $0.status != .identical && $0.path != DocxText.bodyPath }.count
                        let d = compareText(TextSource(data: Data(ta.utf8), ignoreWhitespace: ignoreWS),
                                            TextSource(data: Data(tb.utf8), ignoreWhitespace: ignoreWS))
                        return .docx(TextRows(diff: d), others, da.count, db.count)
                    }
                    return .list(parts, roots: nil, kind: .archive, da.count, db.count)
                }
                if looksLikeFont(da) && looksLikeFont(db) {
                    return .font(da, db, try compareFonts(da, db))
                }
                // 両方が画像として読めれば重ね合わせ。片方だけならバイトを並べる（CLI と同じ振り分け）。
                if looksLikeImage(da) && looksLikeImage(db) {
                    return .image(try loadImage(at: a), try loadImage(at: b), da.count, db.count)
                }
                let hexRows = HexRows(a: da, b: db, result: BinaryDiff.compare(da, db))
                // SQLite のスキーマを読めず、16 進へ戻したときは、その理由を、画面に出す（黙って切り替えない）。
                if let sqliteFallbackReason { return .sqliteUnreadable(hexRows, sqliteFallbackReason) }
                return .hex(hexRows)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                switch loaded {
                case .success(let loaded):
                    self.apply(loaded, to: session)
                    self.continueChecked(after: session)
                case .failure(let error):
                    session.loadError = S.cannotOpen(a.path, error.localizedDescription)
                    session.keepPosition = nil
                    self.cancelChecked()
                    if session === self.current { self.renderActiveSession() }
                }
            }
        }
    }

    private enum Loaded {
        case hex(HexRows)
        /// SQLite と見えたが、スキーマを読めなかったので、16 進で並べる。理由は、要約欄に出す。
        /// **中身（rawDatas）を持たせない**: 行のデータが入りうるため、履歴に残さない（SQLite と同じ）。
        case sqliteUnreadable(HexRows, String)
        /// Bool は「表がファイルの生の中身か」（false なら JSON/YAML を整形し直した表示）。
        /// 最後の `[String?]?` は JSON/YAML のときだけ ── hunk ごとの構造差分ラベル
        /// （`structuredHunkLabel`。`rows.hunks` と同じ添字、無ければ nil）。
        case text(TextRows, Int, Int, Bool, [String?]?)
        case image(DecodedImage, DecodedImage, Int, Int)
        case pdf(Data, Data, PDFComparison, TextDiff?)
        case docx(TextRows, Int, Int, Int)
        /// Terraform の state / plan（秘密を伏せた文章）。Int は、伏せた値の数。
        /// **中身（rawDatas）を持たせない**: 履歴（Diff Time Machine）に、秘密を残さないため。
        case terraform(TextRows, Int, Int, Int)
        /// SQLite のスキーマ（文章）。Int は、違いの数。**中身（rawDatas）を持たせない**: 行のデータが入りうるため、履歴に残さない。
        case sqlite(TextRows, Int, Int, Int)
        case list(TreeDiff, roots: (Endpoint, Endpoint)?, kind: ListKind, Int, Int)
        case font(Data, Data, FontComparison)

        /// 履歴に、ファイルの中身を残してはいけない種類（秘密が入りうる）。
        var keepsContentsOutOfHistory: Bool { HistoryPolicy.keepsContentsOutOfHistory(historyKind) }

        /// 別の表示へ戻したときの、理由の 1 行（SQLite を読めず、16 進へ戻したとき）。
        var fallbackNote: String? {
            if case .sqliteUnreadable(_, let reason) = self { return S.sqliteFellBack(reason) }
            return nil
        }

        /// 履歴に残さない理由。
        var keptOutReason: String { if case .sqlite = self { return S.sqliteKept } else { return S.timeMachineNotKept } }

        private var historyKind: HistoryPolicy.Kind {
            switch self {
            case .hex: return .hex
            case .sqliteUnreadable: return .sqlite
            case .text: return .text
            case .image: return .image
            case .pdf: return .pdf
            case .docx: return .docx
            case .terraform: return .terraform
            case .sqlite: return .sqlite
            case .list: return .list
            case .font: return .font
            }
        }

        var rawDatas: (Data?, Data?) {
            switch self {
            case .hex(let rows):
                return (rows.a, rows.b)
            case .text(let rows, _, _, _, _):
                return (rows.diff.left.data, rows.diff.right.data)
            case .pdf(let da, let db, _, _):
                return (da, db)
            case .font(let da, let db, _):
                return (da, db)
            default:
                return (nil, nil)
            }
        }
    }

    /// 手元の 2 つのフォルダを比べる（ルートがシンボリックリンクでも中身を辿る）。
    nonisolated static func compareLocalFolders(_ a: URL, _ b: URL) throws -> TreeDiff {
        let l = try OpenSelection.localTreeFingerprints(a)
        let r = try OpenSelection.localTreeFingerprints(b)
        return TreeDiff.compare(leftPaths: l.keys.sorted(), rightPaths: r.keys.sorted(),
                                leftHash: { l[$0] }, rightHash: { r[$0] })
    }

    nonisolated private static func isDirectory(_ u: URL) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue
    }

    /// 読み込み結果を `session` へ収める。**そのタブがまだ今のタブなら**画面へも映す
    /// （読み込み中にタブを切り替えられても、よそのタブの結果を今の画面へ出さないため）。
    private func apply(_ loaded: Loaded, to session: Session) {
        let pane: DiffPane
        let sizeA: Int, sizeB: Int
        switch loaded {
        case .hex(let rows):
            pane = HexTable(rows: rows)
            sizeA = rows.result.sizeA; sizeB = rows.result.sizeB
        case .sqliteUnreadable(let rows, let reason):
            pane = HexTable(rows: rows)
            sizeA = rows.result.sizeA; sizeB = rows.result.sizeB
            _ = reason   // 理由は、下の要約欄で出す（`Loaded.fallbackNote`）
        case .text(let rows, let a, let b, let raw, let structuredLabels):
            if session.editMode, raw, a + b <= Self.editableByteLimit {
                // 編集モード：折り畳みなしの全行を、編集できる左右の画面に。
                let editor = TextEditPane(
                    rows: TextRows(diff: rows.diff, marks: rows.marks, collapseIdentical: false),
                    left: EditSource.make(url: session.urlA, source: rows.diff.left,
                                          isLocalFile: session.remoteA == nil && !session.isClipboardA),
                    right: EditSource.make(url: session.urlB, source: rows.diff.right,
                                           isLocalFile: session.remoteB == nil && !session.isClipboardB))
                editor.onDirtyChange = { [weak self] _ in self?.refreshDirtyUI() }
                editor.onChecksChanged = { [weak self] _ in self?.refreshTextApplyBar() }
                // 編集で比較が組み直されたら、要約と違いの一覧を取り直す。
                editor.onChanged = { [weak self, weak editor] in
                    guard let self, let editor else { return }
                    self.spots.titles = editor.spotTitles
                    self.summary.stringValue = editor.summary
                }
                pane = editor
                sizeA = a; sizeB = b
                break
            }
            if raw, !session.editMode, let table = Self.tablePane(session: session, rows: rows, bytes: a + b) {
                // CSV/TSV は、セルの表で比べる（⌘E でテキストの編集に切り替わる）。
                // 比べ方（キー列・見出し）を変えたら、要約と違いの一覧を取り直す。
                table.onChanged = { [weak self, weak table] in
                    guard let self, let table else { return }
                    self.spots.titles = table.spotTitles
                    self.summary.stringValue = table.summary
                }
                pane = table
                sizeA = a; sizeB = b
                break
            }
            let t = TextTable(rows: rows)
            t.onLayoutChanged = { [weak self] in self?.refreshNameLabels() }
            t.isMergeable = raw && !session.hasRemote    // ssh 先へは書き戻さない
            t.structuredLabels = structuredLabels
            t.onSpotSelected = { [weak self] i in if let i { self?.spots.select(i) } }
            t.onChecksChanged = { [weak self] _ in self?.refreshTextApplyBar() }
            pane = t
            sizeA = a; sizeB = b
        case .image(let ia, let ib, let a, let b):
            let image = ImagePane(a: ia, b: ib)
            image.onChange = { [weak self, weak image, weak session] in
                guard let self, let image, let session else { return }
                session.summaryText = image.summary
                if session === self.current {
                    self.summary.stringValue = image.summary
                    self.spots.titles = image.spotTitles
                }
            }
            pane = image
            sizeA = a; sizeB = b
        case .pdf(let da, let db, let comparison, let td):
            do {
                let p = try PDFPane(a: da, b: db, comparison: comparison, textDiff: td)
                p.onChange = { [weak self, weak p, weak session] in
                    guard let self, let p, let session else { return }
                    session.summaryText = p.summary
                    if session === self.current { self.summary.stringValue = p.summary }
                }
                pane = p
            } catch {
                session.loadError = S.cannotOpen(session.urlA?.path ?? "", error.localizedDescription)
                if session === current { renderActiveSession() }
                return
            }
            sizeA = da.count; sizeB = db.count
        case .docx(let rows, let others, let a, let b):
            let t = TextTable(rows: rows)
            t.onLayoutChanged = { [weak self] in self?.refreshNameLabels() }
            t.extraSummary = others > 0 ? S.docxOthers(others) : nil
            pane = t
            sizeA = a; sizeB = b
        case .terraform(let rows, let hidden, let a, let b):
            let t = TextTable(rows: rows)
            t.onLayoutChanged = { [weak self] in self?.refreshNameLabels() }
            t.extraSummary = hidden > 0 ? S.terraformHidden(hidden) : nil
            pane = t
            sizeA = a; sizeB = b
        case .sqlite(let rows, let changed, let a, let b):
            let t = TextTable(rows: rows)
            t.onLayoutChanged = { [weak self] in self?.refreshNameLabels() }
            t.extraSummary = S.sqliteSummary(changed)
            pane = t
            sizeA = a; sizeB = b
        case .list(let d, let roots, let kind, let a, let b):
            // コピー・ゴミ箱のあとの作り直しでは、絞り込みと開閉を引き継ぐ。
            let l = ListPane(diff: d, roots: roots, kind: kind, restoring: (session.pane as? ListPane)?.currentState)
            l.onOpenPair = { [weak self] x, y in self?.openNewEndpoints(a: x, b: y) }
            l.onChanged = { [weak self] in
                guard let self, let a = self.urlA, let b = self.urlB else { return }
                self.load(a: a, b: b)
            }
            pane = l
            sizeA = a; sizeB = b
        case .font(let da, let db, let comparison):
            pane = FontPane(a: da, b: db, comparison: comparison)
            sizeA = da.count; sizeB = db.count
        }
        session.pane = pane
        session.keptOutOfHistory = loaded.keepsContentsOutOfHistory
        session.keptOutReason = loaded.keepsContentsOutOfHistory ? loaded.keptOutReason : nil
        session.loadError = nil
        // SQLite を 16 進へ戻したときは、その理由を、要約の頭に添える（黙って切り替えない）。
        session.summaryText = loaded.fallbackNote.map { "⚠️ \($0)  ·  " + pane.summary } ?? pane.summary
        if !CaptureMode.isEnabled, let fileA = session.urlA, let fileB = session.urlB, !session.hasRemote {
            RecentComparisons.record(fileA, fileB)
            let spotCount = pane.spotTitles.count
            let isIdentical = spotCount == 0
            let limit = Settings.timeMachineMaxFileSize
            let (rawA, rawB) = loaded.rawDatas
            let keepOut = loaded.keepsContentsOutOfHistory   // 秘密が入りうる種類は、中身を履歴へ送らない
            Task.detached(priority: .utility) {
                let dataA = HistoryContents.data(raw: rawA, keepOut: keepOut, limit: limit, file: fileA)
                let dataB = HistoryContents.data(raw: rawB, keepOut: keepOut, limit: limit, file: fileB)

                _ = try? TimeMachineStore.shared.recordComparison(
                    sourceA: fileA.path,
                    sourceB: fileB.path,
                    dataA: dataA,
                    dataB: dataB,
                    diffCount: spotCount,
                    identical: isIdentical
                )
            }
        }
        if sizeA > 0 || sizeB > 0 {
            session.labelAText += "  (\(S.fmt(sizeA)) B)"
            session.labelBText += "  (\(S.fmt(sizeB)) B)"
        }
        reloadTabs()
        guard session === current else { return }
        renderActiveSession()
        let keep = session.keepPosition
        session.keepPosition = nil
        if let keep, let table = pane as? TextTable {
            // 適用のあとは、画面をいまの場所にとどめる。
            table.restore(line: keep.line, onLeft: keep.onLeft)
            // 選んでおくのは、適用した違いの「次」（同じ添字 ── 適用した違いは消えている）。
            // 戻すときは、戻った違い自身（同じ添字）。画面は動かさない。
            if let spot = table.selectSpot(keep.spot) { spots.select(spot) }
        } else if !pane.spotTitles.isEmpty {
            pane.reveal(spot: 0)
            spots.select(0)
        }
    }

    /// 編集モードにできる大きさ（左右の合計）。これを超えるものは、軽い表のまま。
    static let editableByteLimit = 4_000_000
    /// 表（CSV/TSV）で見せる上限。これを超えたら、テキストの比較のまま。
    static let tableByteLimit = 8_000_000
    static let tableRowLimit = 400_000

    /// 左右とも CSV か TSV（同じ区切り）のとき、セルの表で比べる画面を作る。
    private static func tablePane(session: Session, rows: TextRows, bytes: Int) -> CSVPane? {
        guard !session.hasRemote, let ua = session.urlA, let ub = session.urlB,
              let delimiter = CSV.tableDelimiter(extA: ua.pathExtension, extB: ub.pathExtension,
                                                 dataA: rows.diff.left.data, dataB: rows.diff.right.data,
                                                 byteLimit: tableByteLimit) else { return nil }
        let left = CSV.parse(rows.diff.left.data, delimiter: delimiter)
        let right = CSV.parse(rows.diff.right.data, delimiter: delimiter)
        guard left.count + right.count <= tableRowLimit else { return nil }
        let info = StatusInfo.combine(left: StatusInfo.describe(rows.diff.left.data), right: StatusInfo.describe(rows.diff.right.data))
        return CSVPane(left: left, right: right, infoText: info, byteCount: bytes)
    }

    #if DEBUG
    /// 動作確認用：`git mergetool` を、人が押さずに端から端まで通す。配布ビルドには存在しない。
    ///   MRKDIFF_MERGE3_AUTO=mine|theirs|both|base → 競合を全部その向きで解決して、保存して、閉じる
    ///   MRKDIFF_MERGE3_AUTO=abort                 → 何もせず、保存せずに閉じる
    private func runAutoMerge(_ merge: Merge3Pane) {
        guard let mode = ProcessInfo.processInfo.environment["MRKDIFF_MERGE3_AUTO"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self, weak merge] in
            guard let self, let merge else { return }
            let resolution: Merge3.Resolution? = ["mine": .mine, "theirs": .theirs, "both": .both, "base": .base][mode]
            if let resolution {
                for chunk in merge.merge.conflictChunks { merge.resolve(chunk: chunk, as: resolution) }
                if let url = merge.outputURL, (try? merge.dataToSave().write(to: url, options: .atomic)) != nil {
                    merge.didSave()   // 書けたときだけ、保存した扱いにする
                }
            } else {
                merge.discardChanges()
            }
            if let i = self.sessions.firstIndex(where: { $0.pane === merge }) { self.closeTab(at: i) }
        }
    }
    #endif

    // MARK: - 保存・未保存

    /// 未保存の印（窓の閉じるボタンの点・ステータスバー）。
    private func refreshDirtyUI() {
        func isDirty(_ p: DiffPane?) -> Bool { (p as? TextEditPane)?.isDirty == true || (p as? Merge3Pane)?.isDirty == true }
        window?.isDocumentEdited = sessions.contains { isDirty($0.pane) }
        statusBar.setDirty(isDirty(pane))
    }

    /// 編集の内容を、ファイルへ書く（⌘S）。書く直前に、ディスクが読み込んだときのままか確かめる。
    @objc func saveEdits(_ sender: Any?) {
        if let merge = pane as? Merge3Pane {
            guard mayUse, merge.isDirty else { NSSound.beep(); return }
            save(merge: merge)
            return
        }
        guard mayUse, let editor = pane as? TextEditPane, editor.isDirty else { NSSound.beep(); return }
        save(editor: editor)
    }

    @discardableResult
    private func save(editor: TextEditPane) -> Bool {
        for w in editor.pendingWrites() {
            if let disk = try? Data(contentsOf: w.url), disk != w.original {
                let alert = NSAlert()
                alert.messageText = S.t("ほかで書き換えられています", "The file was changed elsewhere")
                alert.informativeText = S.t("「\(w.url.lastPathComponent)」は、読み込んだあとに、ほかで書き換えられています。上書きすると、その変更は失われます。",
                                            "“\(w.url.lastPathComponent)” was modified after it was loaded. Saving will discard those changes.")
                alert.alertStyle = .warning
                alert.addButton(withTitle: S.t("上書き", "Overwrite"))
                alert.addButton(withTitle: S.t("やめる", "Cancel"))
                guard alert.runModal() == .alertFirstButtonReturn else { return false }
            }
            do {
                try w.data.write(to: w.url, options: .atomic)
                editor.didSave(left: w.left, data: w.data)
            } catch {
                showWriteError(title: S.mergeWriteFailedTitle, url: w.url, why: error.localizedDescription)
                return false
            }
        }
        refreshDirtyUI()
        return true
    }

    /// 3-way の結果を書く。競合が残っていれば、確かめる。書く先が決まっていなければ、選んでもらう。
    @discardableResult
    private func save(merge: Merge3Pane) -> Bool {
        if merge.outputURL == nil {
            let panel = NSSavePanel()
            panel.message = S.t("マージの結果を保存する場所", "Where to save the merged result")
            panel.nameFieldStringValue = merge.names.mine
            guard panel.runModal() == .OK, let url = panel.url else { return false }
            merge.outputURL = url
        }
        guard let url = merge.outputURL else { return false }
        let left = merge.unresolvedCount
        if left > 0 {
            let alert = NSAlert()
            alert.messageText = S.t("解決していない競合が \(left) 件あります", "\(left) conflict(s) are unresolved")
            alert.informativeText = S.t("このまま保存すると、競合マーカー（<<<<<<< など）が、ファイルに残ります。",
                                        "Saving now leaves conflict markers (<<<<<<< …) in the file.")
            alert.alertStyle = .warning
            alert.addButton(withTitle: S.t("このまま保存", "Save Anyway"))
            alert.addButton(withTitle: S.t("やめる", "Cancel"))
            guard alert.runModal() == .alertFirstButtonReturn else { return false }
        }
        do {
            try merge.dataToSave().write(to: url, options: .atomic)
            merge.didSave()
        } catch {
            showWriteError(title: S.mergeWriteFailedTitle, url: url, why: error.localizedDescription)
            return false
        }
        refreshDirtyUI()
        return true
    }

    /// 未保存の編集があるタブを手放す前の確認。true なら、進んでよい。
    /// `discard` は「保存しない」を選ばれたときの後始末。**すぐ実行せず、呼び出し側に渡す**
    /// （全部のタブの確認が済む前に、別のタブで「やめる」を選ばれたとき、先に捨てた分を、元に戻せないため）。
    private func resolveUnsaved(_ session: Session, discard: (@escaping () -> Void) -> Void = { $0() }) -> Bool {
        if let merge = session.pane as? Merge3Pane {
            guard merge.isDirty else { return true }
            let alert = NSAlert()
            alert.messageText = S.t("マージの結果を保存しますか？", "Do you want to save the merged result?")
            alert.informativeText = merge.unresolvedCount > 0
                ? S.t("解決していない競合が \(merge.unresolvedCount) 件あります。", "\(merge.unresolvedCount) conflict(s) are unresolved.")
                : S.t("結果が、まだ保存されていません。", "The result has not been saved.")
            alert.alertStyle = .warning
            alert.addButton(withTitle: S.t("保存", "Save"))
            alert.addButton(withTitle: S.t("保存しない", "Don't Save"))
            alert.addButton(withTitle: S.t("やめる", "Cancel"))
            switch alert.runModal() {
            case .alertFirstButtonReturn: return save(merge: merge)
            case .alertSecondButtonReturn: discard { merge.discardChanges() }; return true
            default: return false
            }
        }
        guard let editor = session.pane as? TextEditPane else { return true }
        editor.flushPending()
        guard editor.isDirty else { return true }
        let names = editor.pendingWrites().map { $0.url.lastPathComponent }.joined(separator: "、")
        let alert = NSAlert()
        alert.messageText = S.t("変更を保存しますか？", "Do you want to save the changes?")
        alert.informativeText = S.t("「\(names)」に、保存されていない変更があります。", "“\(names)” has unsaved changes.")
        alert.alertStyle = .warning
        alert.addButton(withTitle: S.t("保存", "Save"))
        alert.addButton(withTitle: S.t("保存しない", "Don't Save"))
        alert.addButton(withTitle: S.t("やめる", "Cancel"))
        switch alert.runModal() {
        case .alertFirstButtonReturn: return save(editor: editor)
        case .alertSecondButtonReturn: discard { editor.discardChanges() }; return true
        default: return false
        }
    }

    /// 窓を閉じる・アプリを終わる前に、全タブの未保存を確かめる。
    func confirmCanClose() -> Bool {
        CloseCoordinator.run([self]) { window, discards in window.confirmCanClose(collecting: &discards) }
    }

    /// 確認だけ行い、「保存しない」の後始末は `discards` に溜める（実行は、全部の窓が進んでよいと答えたあと）。
    func confirmCanClose(collecting discards: inout [() -> Void]) -> Bool {
        CloseCoordinator.collect(sessions, into: &discards) { session, mine in
            resolveUnsaved(session) { mine.append($0) }
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { confirmCanClose() }

    /// 編集モードの出入り（⌘E）。比較をやり直して、画面を差し替える。
    @objc func toggleEditMode(_ sender: Any?) {
        guard mayUse, let a = urlA, let b = urlB, pane is TextTable || pane is TextEditPane || pane is CSVPane else { NSSound.beep(); return }
        if current.editMode, !resolveUnsaved(current) { return }   // 抜ける前に、未保存の確認
        if !current.editMode, let csv = pane as? CSVPane, csv.byteCount > Self.editableByteLimit { NSSound.beep(); return }
        if !current.editMode, let table = pane as? TextTable {
            let size = table.rows.diff.left.data.count + table.rows.diff.right.data.count
            guard table.isMergeable, size <= Self.editableByteLimit else {
                NSSound.beep(); return
            }
        }
        current.editMode.toggle()
        load(a: a, b: b)
    }

    /// 適用・戻す・やり直しの前に、いまの位置を控える（`target` ＝ 書き換える側は行番号がずれるので、反対側で）。
    private func rememberPosition(modifyingLeft: Bool, spot: Int) {
        guard let table = pane as? TextTable, let line = table.topLine(onLeft: !modifyingLeft) else { return }
        current.keepPosition = (line, !modifyingLeft, spot)
    }

    /// 今のタブの状態を画面へ映す（タブ切り替え・読み込み完了・消す、共通の出口）。
    private func renderActiveSession() {
        if previewPane == nil { historyPanel.setPreviewing(nil); if selectedHistoryID != nil { clearHistorySelection(); refreshNameLabels() } }
        applyHistoryVisibility()
        defer { refreshHistory() }
        paneHost.subviews.forEach { $0.removeFromSuperview() }
        let session = current
        if let pane = session.pane {
            paneHost.addSubview(pane.view)
            pane.view.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                pane.view.leadingAnchor.constraint(equalTo: paneHost.leadingAnchor),
                pane.view.trailingAnchor.constraint(equalTo: paneHost.trailingAnchor),
                pane.view.topAnchor.constraint(equalTo: paneHost.topAnchor),
                pane.view.bottomAnchor.constraint(equalTo: paneHost.bottomAnchor),
            ])
            hintStack.isHidden = true
            hintCard.isHidden = true
            spots.titles = pane.spotTitles
            focusPaneTable()
        } else {
            let waitingForSecond = session.pendingA != nil
            hint.stringValue = waitingForSecond
                ? S.t("もう 1 つをドロップ または ⌘V（右）", "Drop the other file or ⌘V (right)")
                : S.dropHint
            hintAlt.isHidden = waitingForSecond
            // ssh 先へ繋いでいる間は、「ドロップしてください」を出さない（待っているのは相手ではなく接続）。
            let connecting = session.hasRemote && session.loadError == nil
            hintStack.isHidden = connecting
            hintCard.isHidden = connecting
            refreshRecents(showing: !waitingForSecond && !connecting)
            spots.titles = []
        }
        refreshNameLabels()
        headerBox.isHidden = session.pane is Merge3Pane   // 3 画面は、列の見出しを自分で持つ
        summary.stringValue = session.loadError ?? session.summaryText
        statusBar.setInfo(Self.statusInfo(for: session.pane))
        refreshTextApplyBar()
        refreshDirtyUI()
        statusBar.setSpots(index: nil, count: spots.titles.count)
        window?.title = session.pane != nil ? session.windowTitle : "MrkDiff"
    }

    /// 左右のファイル名。テキストを 1 列（統合表示）で見ているときだけ、行の色と同じ印を頭に付ける
    /// （左 ＝ 赤の −、右 ＝ 緑の +）。言葉の「左／右」は残す ── ツールバーの「左を選び直す」と対応が切れない。
    private func refreshNameLabels() {
        let session = current
        let t = Theme.current()
        let unified = (session.pane as? TextTable)?.isUnifiedLayout ?? false
        // 手元のファイルなら、パスを階層で。ssh 先・クリップボード・空は、これまでどおりの 1 行。
        for (path, text, url, remote, clip, mark, color, badge) in [
            (pathA, session.labelAText, session.urlA, session.remoteA, session.isClipboardA, "−", NSColor.systemRed, S.left),
            (pathB, session.labelBText, session.urlB, session.remoteB, session.isClipboardB, "+", NSColor.systemGreen, S.right)] {
            let hasLocalFile = url != nil && remote == nil && !clip && session.pane != nil
            // 末尾の「(6,492 B)」は、薄い字で別に添える。
            var size: String?
            var name = text
            if let r = text.range(of: #"\s*\([^()]*\)\s*$"#, options: .regularExpression) {
                size = String(text[r]).trimmingCharacters(in: .whitespaces)
                name = String(text[..<r.lowerBound])
            }
            let decorated = unified ? mark + "  " + name : name
            path.chromeText = t.chromeText
            if let names = previewNames {   // 履歴のプレビュー中は、現在のファイルではなく「A 後 / B 前」を見出しに
                path.show(badge: path === pathA ? "A 後" : "B 前", color: path === pathA ? .systemGreen : .systemOrange,
                          url: nil, text: path === pathA ? names.a : names.b, size: nil)
                continue
            }
            path.show(badge: badge, color: unified ? color : .secondaryLabelColor,
                      url: hasLocalFile ? url : nil, text: decorated, size: size)
        }
    }

    /// ステータスバーの「文字コード · 改行」。テキストの比較のときだけ。
    private static func statusInfo(for pane: DiffPane?) -> String {
        if let csv = pane as? CSVPane { return csv.infoText }
        if let m = pane as? Merge3Pane { return m.infoText }
        let rows: TextRows?
        switch pane {
        case let t as TextTable: rows = t.rows
        case let e as TextEditPane: rows = e.rows
        default: rows = nil
        }
        guard let rows else { return "" }
        let base = StatusInfo.combine(left: StatusInfo.describe(rows.diff.left.data), right: StatusInfo.describe(rows.diff.right.data))
        if let note = (pane as? TextEditPane)?.notEditableNote { return base + "  ·  🔒 " + note }
        return base
    }

    // MARK: - 履歴（右サイドバー）

    /// 3-way マージのタブでは、履歴を出さない（押して比べる使い方と合わず、3 画面の横幅も要る）。
    /// 利用者の「履歴を出す／隠す」の設定は変えず、他のタブへ移れば元に戻る。
    /// フォルダ・zip の一覧も、出さない（履歴は、ファイルのもの。一覧では、いつも「履歴を出せるのは、手元のファイルだけです」の
    /// 案内だけが出て、横幅を取る）。開いた行は、新しいタブで、そのタブの履歴が出る。
    private var historyAvailable: Bool { !(current.pane is Merge3Pane) && !(current.pane is ListPane) }
    private var historyShown: Bool { historyVisible && historyAvailable }

    private func applyHistoryVisibility() {
        let shown = historyShown
        guard historyPanel.isHidden == shown else { return }
        historyPanel.isHidden = !shown
    }

    @objc func toggleHistory(_ sender: Any?) {
        guard historyAvailable else { NSSound.beep(); return }
        historyVisible.toggle()
        applyHistoryVisibility()
        if historyVisible { refreshHistory(force: true) }
    }

    /// 選んだ側のファイルの履歴を読み直す（git。手元のファイルだけ）。
    private func refreshHistory(force: Bool = false) {
        guard !historyPanel.isHidden else { return }
        let session = current
        historyPanel.setFiles(left: session.urlA?.lastPathComponent, right: session.urlB?.lastPathComponent,
                              sameFile: session.urlA != nil && session.urlA == session.urlB)
        let left = historyPanel.forLeft   // 同じファイルのときは、どちらでも同じ
        let url = left ? session.urlA : session.urlB
        let remote = left ? session.remoteA : session.remoteB
        let clip = left ? session.isClipboardA : session.isClipboardB
        guard session.pane != nil else {
            historyKey = nil
            historyToken = UUID()   // 読み込み中の古い結果が、あとから、このメッセージを上書きしないように
            historyPanel.show(message: S.t("比べるファイルを開くと、履歴が出ます。", "Open two files to see the history."))
            return
        }
        var isDir: ObjCBool = false
        guard let url, remote == nil, !clip,
              FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), !isDir.boolValue else {
            historyKey = nil
            historyToken = UUID()   // 読み込み中の古い結果が、あとから、このメッセージを上書きしないように
            historyPanel.show(message: S.t("履歴を出せるのは、手元のファイルだけです。", "History is available for local files only."))
            return
        }
        if !force, historyKey == url { return }
        historyKey = url
        historyPanel.show(message: S.t("読み込み中…", "Loading…"))
        let token = UUID()
        historyToken = token
        Task.detached(priority: .utility) { [weak self] in
            let root = GitHistory.repoRoot(for: url)
            let checked: Result<[GitHistory.Entry], GitHistory.Failure> = root == nil ? .success([]) : GitHistory.entriesResult(for: url)
            let entries = (try? checked.get()) ?? []
            var failure: String?
            if case .failure(let f) = checked { failure = f.reason }
            let git = root.map { HistorySources.gitItems(root: $0, entries: entries) } ?? []
            let items = HistorySources.merged([git, HistorySources.mergeItems(for: url, store: .shared),
                                               HistorySources.versionItems(for: url)])
            await self?.finishHistory(token: token, inGit: root != nil, gitFailure: failure, items: items)
        }
    }

    private func finishHistory(token: UUID, inGit: Bool, gitFailure: String? = nil, items: [HistoryItem]) {
        guard historyToken == token else { return }   // 古い読み込みの結果は、捨てる
        if items.isEmpty, let gitFailure {
            // 「履歴が無い」と「読めなかった」を、混ぜない。理由も出す（所有者の検査・時間切れなど）。
            historyPanel.show(message: S.t("git の履歴を読めませんでした: \(gitFailure)", "Could not read the git history: \(gitFailure)"))
            return
        }
        if items.isEmpty, !inGit {
            historyPanel.show(message: S.t("git のリポジトリの外にあり、MrkDiff の記録も版もありません。",
                                           "Not in a git repository, and no MrkDiff records or versions."))
            return
        }
        historyPanel.show(items: items)
        #if DEBUG
        // 動作確認用：起動時に、履歴の n 番目の行を押したことにする。配布ビルドには存在しない。
        //   MRKDIFF_HISTORY_SELECT=1 open -n … 
        if let raw = ProcessInfo.processInfo.environment["MRKDIFF_HISTORY_SELECT"], let i = Int(raw), items.indices.contains(i),
           selectedHistoryID == nil {
            selectHistory(items[i], older: historyPanel.olderItem(at: i))
        }
        #endif
    }

    /// 履歴の行を押した：**その変更の「後」（その版）と「前」（1 つ古い版）を比べる。**
    /// A ＝ 後（左）、B ＝ 前（右）。最初の版には前が無いので、空と比べる。同じ行をもう一度押すと、やめる。
    private func selectHistory(_ item: HistoryItem, older: HistoryItem?) {
        guard mayUse, urlA != nil, urlB != nil else { NSSound.beep(); return }
        if selectedHistoryID == item.id { exitHistoryPreview(); return }
        selectedHistoryID = item.id
        historyPanel.setSelected(item.id)
        let wanted = [item] + (older.map { [$0] } ?? [])
        let missing = wanted.filter { historyData[$0.id] == nil }.map { ($0.id, $0.load) }
        guard !missing.isEmpty else { showHistoryChange(item, older: older); return }
        Task.detached(priority: .userInitiated) { [weak self] in
            let loaded = missing.map { ($0.0, $0.1()) }
            await self?.finishLoad(loaded, item: item, older: older)
        }
    }

    private func finishLoad(_ loaded: [(String, Data?)], item: HistoryItem, older: HistoryItem?) {
        guard selectedHistoryID == item.id else { return }   // 読んでいる間に、別の行へ移った
        for (id, data) in loaded {
            guard let data else {
                summary.stringValue = "⚠️ " + S.t("この版の中身を読めませんでした。", "Could not read this version.")
                exitHistoryPreview()
                return
            }
            historyData[id] = data
        }
        showHistoryChange(item, older: older)
    }

    private func showHistoryChange(_ item: HistoryItem, older: HistoryItem?) {
        guard let after = historyData[item.id] else { return }
        let before = older.flatMap { historyData[$0.id] } ?? Data()
        let beforeName = older?.title ?? S.t("（最初の版より前：空）", "(before the first version: empty)")
        previewNames = (item.title, beforeName)
        showPreview(left: after, right: before,
                    label: S.t("後(A): ", "After (A): ") + item.title + "  /  " + S.t("前(B): ", "Before (B): ") + beforeName)
        refreshNameLabels()
    }

    private func clearHistorySelection() {
        selectedHistoryID = nil; historyData = [:]; previewNames = nil
        historyPanel.setSelected(nil)
    }

    private func exitHistoryPreview() {
        clearHistorySelection()
        previewPane = nil
        historyPanel.setPreviewing(nil)
        renderActiveSession()
    }

    /// 「違い 2 / 3」を押したとき：違いの一覧を、ポップオーバーで。
    private func showSpotsList(from button: NSButton) {
        guard !spots.titles.isEmpty else { return }
        if spotsPopover.isShown { spotsPopover.close(); return }
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 300))
        spots.scrollView.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(spots.scrollView)
        NSLayoutConstraint.activate([
            spots.scrollView.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            spots.scrollView.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            spots.scrollView.topAnchor.constraint(equalTo: host.topAnchor),
            spots.scrollView.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
        let vc = NSViewController()
        vc.view = host
        spotsPopover.contentViewController = vc
        spotsPopover.contentSize = host.frame.size
        spotsPopover.behavior = .transient
        NotificationCenter.default.addObserver(forName: NSPopover.didCloseNotification, object: spotsPopover, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.spots.scrollView.removeFromSuperview() }
        }
        spotsPopover.show(relativeTo: button.bounds, of: button, preferredEdge: .maxY)
        if let i = spots.selected { spots.select(i) }
    }

    /// A だけ、B だけを選び直す（ファイル ▸ 左を選び直す… / 右を選び直す…）。今のタブの中身を差し替える
    /// ── 新しいタブにはしない（別の候補を見せたいだけで、別の比較を始めたいわけではないので）。
    @objc func replaceA(_ sender: Any?) { chooseOne(forA: true) }
    @objc func replaceB(_ sender: Any?) { chooseOne(forA: false) }

    private func chooseOne(forA: Bool) {
        guard let window else { return }
        let panel = NSOpenPanel()
        panel.message = forA ? S.chooseA : S.chooseB
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let url = panel.url else { return }
            self.replace(url, forA: forA)
        }
    }

    /// 片方だけ差し替える。相手がまだ無ければ、これを A（または B）として置いて相手を待つ。
    private func replace(_ url: URL, forA: Bool) {
        let oldRoot = retireClipboard(forA: forA)
        if forA, let b = urlB {
            load(a: url, b: b)
        } else if !forA, let a = urlA {
            load(a: a, b: url)
        } else {
            drop(urls: [url], at: nil)
        }
        discard(oldRoot)
    }

    /// `forA` 側の、クリップボード・ssh の印を外す。**消すのは、呼び出し側**（`discard`）── 新しい側を読み込んだあとに。
    /// ペースト待ちの A がクリップボードだったなら、その待ちも外す（外さないと、消えた一時ファイルと比べてしまう）。
    private func retireClipboard(forA: Bool) -> URL? {
        if forA {
            if current.isClipboardA, current.pendingA != nil, current.pendingA == current.urlA {
                current.pendingA = nil
                current.urlA = nil
            }
            current.remoteA = nil
            current.isClipboardA = false
            defer { current.clipboardRootA = nil }
            return current.clipboardRootA
        }
        current.remoteB = nil
        current.isClipboardB = false
        defer { current.clipboardRootB = nil }
        return current.clipboardRootB
    }

    /// 使い終えた一時置き場を消す。
    private func discard(_ root: URL?) {
        guard let root else { return }
        try? FileManager.default.removeItem(at: root)
    }

    /// ⌘V（ペースト）でクリップボードを取り込む。
    /// 片側待ちの状態なら相手側へ入れ、比較中なら右側を差し替え、空なら左側へ置いて相手を待つ。
    @objc func paste(_ sender: Any?) {
        guard mayUse else { NSSound.beep(); return }
        // 1. 片方（左）がドロップ待ちの状態（スクショの状態）
        if let pending = current.pendingA {
            completeWaitingComparisonWithClipboard(pending: pending)
            return
        }

        // 2. すでに両方開いているなら、右側をクリップボードで差し替え
        if current.urlA != nil && current.urlB != nil {
            replaceWithClipboard(forA: false)
            return
        }

        // 3. 片方だけ開いているなら、もう片方へ
        if current.urlA != nil && current.urlB == nil {
            replaceWithClipboard(forA: false)
            return
        } else if current.urlA == nil && current.urlB != nil {
            replaceWithClipboard(forA: true)
            return
        }

        // 4. 空ウィンドウなら、左側にクリップボードを置いて右側を待つ
        do {
            let (clipURL, tempRoot) = try ClipboardAccess.makeTemporaryFile()
            placeWaitingClipboard(clipURL, tempRoot: tempRoot)
        } catch {
            NSSound.beep()
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    /// クリップボードを左（A）に置いて、右（B）を待つ。
    private func placeWaitingClipboard(_ clipURL: URL, tempRoot: URL) {
        current.isClipboardA = true
        current.clipboardRootA = tempRoot
        current.pendingA = clipURL
        current.urlA = clipURL
        current.labelAText = S.left + "  " + S.clipboard
        current.labelBText = S.right
        renderActiveSession()
    }

    /// クリップボードの内容で左・右を差し替える。
    @objc func replaceLeftWithClipboard(_ sender: Any?) { replaceWithClipboard(forA: true) }
    @objc func replaceRightWithClipboard(_ sender: Any?) { replaceWithClipboard(forA: false) }

    /// 左を待っているタブに、クリップボードを右として入れて、比較にする。
    private func completeWaitingComparisonWithClipboard(pending: URL) {
        do {
            // 失敗したら、待ちはそのまま残す（読めたあとで、`reloadLocal` が外す）。
            let (clipURL, tempRoot) = try ClipboardAccess.makeTemporaryFile()
            let endpointA: Endpoint
            if current.isClipboardA, let rootA = current.clipboardRootA {
                endpointA = .clipboard(pending, tempRoot: rootA)
            } else {
                endpointA = .local(pending)
            }
            // 新しいタブにはしない。待っているこのタブが、そのまま比較になる
            // （別タブにすると、同じ一時置き場を 2 つのタブが持ち、片方を閉じると、もう片方のファイルが消える）。
            loadClipboardEndpoints(left: endpointA, right: .clipboard(clipURL, tempRoot: tempRoot), in: current)
        } catch {
            NSSound.beep()
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    private func replaceWithClipboard(forA: Bool) {
        guard mayUse else { NSSound.beep(); return }
        do {
            let (fileURL, tempRoot) = try ClipboardAccess.makeTemporaryFile()
            // 古い置き場は、新しい側を読み込んだあとに消す（読み込みを始める前に消さない）。
            let oldRoot = retireClipboard(forA: forA)
            if forA, let other = urlB {
                current.isClipboardA = true
                current.clipboardRootA = tempRoot
                reloadLocal(a: fileURL, b: other, target: current)
            } else if !forA, let other = urlA {
                current.isClipboardB = true
                current.clipboardRootB = tempRoot
                reloadLocal(a: other, b: fileURL, target: current)
            } else {
                // 相手がまだ無い。どちらの側を選んでも、左（A）に置いて、相手を待つ（⌘V と同じ）。
                // 右（B）の印だけ付けると、左に載ったファイルが「右がクリップボード」と扱われ、ラベルも食い違う。
                placeWaitingClipboard(fileURL, tempRoot: tempRoot)
            }
            discard(oldRoot)
        } catch {
            NSSound.beep()
            let alert = NSAlert(error: error)
            alert.runModal()
        }
    }

    /// クリップボードと比較…（⌘⇧V）。
    /// 片側だけ開いていれば（ドロップ待ちを含む）、もう片方をクリップボードにして即座に比較。
    /// 空、または両方開いているならファイル選択ダイアログを出して選んだファイル vs クリップボードを比較。
    @objc func compareWithClipboard(_ sender: Any?) {
        guard mayUse else { NSSound.beep(); return }
        switch ClipboardCompareAction.decide(urlA: urlA, urlB: urlB, pendingA: pendingA) {
        case .completeWaiting:
            if let pending = pendingA { completeWaitingComparisonWithClipboard(pending: pending) }
            return
        case .replaceRight:
            replaceWithClipboard(forA: false)
            return
        case .replaceLeft:
            replaceWithClipboard(forA: true)
            return
        case .chooseFile:
            break
        }

        guard let window else { return }
        let panel = NSOpenPanel()
        panel.message = S.chooseA
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let self, let fileURL = panel.url else { return }
            do {
                let (clipURL, tempRoot) = try ClipboardAccess.makeTemporaryFile()
                self.openNewEndpoints(a: .local(fileURL), b: .clipboard(clipURL, tempRoot: tempRoot))
            } catch {
                NSSound.beep()
                let alert = NSAlert(error: error)
                alert.runModal()
            }
        }
    }

    /// メニューの有効・無効。組が無ければ「消す」「次へ／前へ」は押せない。
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(clearComparison(_:)):
            return mayUse && (sessions.count > 1 || pane != nil)
        case #selector(reopenClosedComparison(_:)):
            return mayUse && !closedComparisons.isEmpty
        case #selector(nextSpot(_:)), #selector(previousSpot(_:)):
            return pane != nil && mayUse
        case #selector(toggleHistory(_:)):
            item.state = historyShown ? .on : .off
            if current.pane is Merge3Pane { return false }
            return true
        case #selector(saveEdits(_:)):
            return mayUse && ((pane as? TextEditPane)?.isDirty == true || (pane as? Merge3Pane)?.isDirty == true)
        case #selector(toggleEditMode(_:)):
            item.state = current.editMode && pane is TextEditPane ? .on : .off
            guard mayUse, pane is TextEditPane || pane is TextTable || pane is CSVPane else { return false }
            if let csv = pane as? CSVPane { return csv.byteCount <= Self.editableByteLimit }
            if let table = pane as? TextTable {
                return table.isMergeable && table.rows.diff.left.data.count + table.rows.diff.right.data.count <= Self.editableByteLimit
            }
            return true
        case #selector(scrollToTop(_:)), #selector(scrollToBottom(_:)):
            return mayUse && paneScrollView != nil
        case #selector(replaceA(_:)), #selector(replaceB(_:)),
             #selector(replaceLeftWithClipboard(_:)), #selector(replaceRightWithClipboard(_:)),
             #selector(compareWithClipboard(_:)),
             #selector(paste(_:)):
            return mayUse
        case #selector(openLeftInEditor(_:)):
            return mayUse && urlA != nil && canOpenInEditor && current.remoteA == nil && !current.isClipboardA
        case #selector(openRightInEditor(_:)):
            return mayUse && urlB != nil && canOpenInEditor && current.remoteB == nil && !current.isClipboardB
        case #selector(applyLeftToRight(_:)):
            if let editor = pane as? TextEditPane { return mayUse && editor.selectedHunk != nil && editor.canApply(into: .right) }
            return mayUse && currentMergeHunk != nil && !current.isClipboardB
        case #selector(applyRightToLeft(_:)):
            if let editor = pane as? TextEditPane { return mayUse && editor.selectedHunk != nil && editor.canApply(into: .left) }
            return mayUse && currentMergeHunk != nil && !current.isClipboardA
        case #selector(undoMerge(_:)):
            return canUndoMerge
        case #selector(redoMerge(_:)):
            return canRedoMerge
        case #selector(openTimeMachineSnapshot(_:)):
            return mayUse && (urlA != nil || urlB != nil)
        default:
            return true
        }
    }

    // MARK: - タイムマシン（タイムラインスライダーで過去の状態へ遷移）

    @objc func openTimeMachineSnapshot(_ sender: Any?) {
        guard mayUse, urlA != nil || urlB != nil else { NSSound.beep(); return }
        if timelineBar.isHidden {
            timelineBar.emptyMessage = current.keptOutReason ?? S.timeMachineEmpty
            timelineBar.configure(urlA: urlA, urlB: urlB)
            timelineBar.isHidden = false
        } else {
            closeTimelineBar()
        }
    }

    private func closeTimelineBar() {
        previewPane = nil
        timelineBar.isHidden = true
        renderActiveSession()
    }

    private func previewSnapshot(_ snapshot: TimeMachineStore.SnapshotItem?, targetURL: URL) {
        guard let urlA, let urlB else { return }

        guard let snapshot else {
            previewPane = nil
            renderActiveSession()
            return
        }

        guard let blob = try? TimeMachineStore.shared.fetchBlob(hash: snapshot.hash) else { return }
        let isLeft = targetURL == urlA
        showPreview(blob: blob, isLeft: isLeft,
                    label: "Time Machine [\(isLeft ? S.left : S.right)]: \(snapshot.summary)")
    }

    /// `blob` を、`isLeft` の側の中身として、もう片側の現在のファイルと比べる（読み取り専用のプレビュー）。
    /// タイムマシンの記録が使う。
    private func showPreview(blob: Data, isLeft: Bool, label: String) {
        guard let urlA, let urlB else { return }
        let otherURL = isLeft ? urlB : urlA
        guard let otherData = try? Data(contentsOf: otherURL) else {
            summary.stringValue = "⚠️ " + S.cannotOpen(otherURL.path, S.timeMachineEmpty)
            return
        }
        showPreview(left: isLeft ? blob : otherData, right: isLeft ? otherData : blob, label: label)
    }

    /// 左右の中身を、そのまま比べる（読み取り専用のプレビュー）。履歴の A / B が使う。
    /// すでにプレビュー中なら、スクロール位置を保つ（選び直すたびに、最初の差分へ飛ばさない）。
    private func showPreview(left da: Data, right db: Data, label: String) {
        let keepLine = (previewPane as? TextTable)?.topLine(onLeft: true)

        // 履歴の版も、Time Machine の過去の版も、ここを通る。Terraform の state / plan は、ここでも、秘密を伏せた
        // 文章で比べる（ふつうの JSON として出すと、過去の版に残っている秘密が、そのまま画面に出る）。
        let plan = PreviewPlan.decide(left: da, right: db, isBinary: StatusInfo.previewIsBinary)
        let preview: DiffPane
        switch plan {
        case .refused(let reason):
            // 断るときは、前のプレビューを残さない（断りの文言と、前の版の差分が混ざって見えるため）。
            // 空の左右の表に、断りの理由を 1 行だけ出す。
            let ignoreWS = Settings.ignoreWhitespace
            let rows = TextRows(diff: compareText(TextSource(text: reason, ignoreWhitespace: ignoreWS),
                                                  TextSource(text: "", ignoreWhitespace: ignoreWS)))
            let table = TextTable(rows: rows)
            table.isMergeable = false
            preview = table
        case .terraform(let left, let right, let hidden):
            let ignoreWS = Settings.ignoreWhitespace
            let rows = TextRows(diff: compareText(TextSource(text: left, ignoreWhitespace: ignoreWS),
                                                  TextSource(text: right, ignoreWhitespace: ignoreWS)),
                                collapseIdentical: !timelineBar.showsAllLines)
            let table = TextTable(rows: rows)
            table.onLayoutChanged = { [weak self] in self?.refreshNameLabels() }
            table.onSpotSelected = { [weak self] i in if let i { self?.spots.select(i) } }
            table.isMergeable = false
            table.extraSummary = hidden > 0 ? S.terraformHidden(hidden) : nil
            preview = table
        case .binary:
            let hexRows = HexRows(a: da, b: db, result: BinaryDiff.compare(da, db))
            let hexTable = HexTable(rows: hexRows)
            preview = hexTable
        case .text:
            let ignoreWS = Settings.ignoreWhitespace
            let textA = TextSource(data: da, ignoreWhitespace: ignoreWS)
            let textB = TextSource(data: db, ignoreWhitespace: ignoreWS)
            let textRows = TextRows(diff: compareText(textA, textB), collapseIdentical: !timelineBar.showsAllLines)
            let table = TextTable(rows: textRows)
            table.onLayoutChanged = { [weak self] in self?.refreshNameLabels() }
            table.onSpotSelected = { [weak self] i in if let i { self?.spots.select(i) } }
            table.isMergeable = false
            preview = table
        }
        self.previewPane = preview

        paneHost.subviews.forEach { $0.removeFromSuperview() }
        paneHost.addSubview(preview.view)
        preview.view.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            preview.view.leadingAnchor.constraint(equalTo: paneHost.leadingAnchor),
            preview.view.trailingAnchor.constraint(equalTo: paneHost.trailingAnchor),
            preview.view.topAnchor.constraint(equalTo: paneHost.topAnchor),
            preview.view.bottomAnchor.constraint(equalTo: paneHost.bottomAnchor),
        ])
        spots.titles = preview.spotTitles
        focusPaneTable()
        if let keepLine, let table = preview as? TextTable {
            table.restore(line: keepLine, onLeft: true)
            if !preview.spotTitles.isEmpty { spots.select(0) }
        } else if !preview.spotTitles.isEmpty {
            preview.reveal(spot: 0)
            spots.select(0)
        }
        summary.stringValue = "🕒 \(label) — \(preview.summary)"
        historyPanel.setPreviewing(label)
    }

    private func restoreSnapshot(_ snapshot: TimeMachineStore.SnapshotItem, targetURL: URL) {
        guard let urlA, let urlB else { return }
        guard let blob = try? TimeMachineStore.shared.fetchBlob(hash: snapshot.hash) else { return }
        do {
            try blob.write(to: targetURL, options: .atomic)
            closeTimelineBar()
            load(a: urlA, b: urlB)
        } catch {
            showWriteError(title: S.timeMachineRestore, url: targetURL, why: error.localizedDescription)
        }
    }

    // MARK: - エディタで開く（テキストは設定＋未設定ならそのファイルの既定アプリ。
    // Hex／バイナリは設定でエディタを決めるまでボタンごと押せない ── 適当な既定アプリで
    // 開いても文字化けして見えるだけなので、フォールバックはしない）

    /// 今のタブの中身で、押せる状態か。
    private var canOpenInEditor: Bool { isBinaryPane ? Settings.hexEditorURL != nil : true }

    @objc func openLeftInEditor(_ sender: Any?) { openInEditor(current.remoteA == nil ? urlA : nil) }
    @objc func openRightInEditor(_ sender: Any?) { openInEditor(current.remoteB == nil ? urlB : nil) }

    private func openInEditor(_ url: URL?) {
        guard mayUse, let url, canOpenInEditor else { NSSound.beep(); return }
        let editor = isBinaryPane ? Settings.hexEditorURL : Settings.textEditorURL
        if let editor {
            NSWorkspace.shared.open([url], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - 見出しの「⋯」（左右を選び直す・エディタで開く）

    private let moreA = NSButton()
    private let moreB = NSButton()

    private func nameHead(path: PathBarView, button: NSButton, side: Selector) -> NSStackView {
        button.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: S.t("メニュー", "Menu"))
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = S.t("このファイルの操作", "Actions for this file")
        button.target = self
        button.action = side
        button.setContentHuggingPriority(.required, for: .horizontal)
        path.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let head = NSStackView(views: [path, button])
        head.orientation = .horizontal
        head.spacing = 6
        return head
    }

    @objc private func showMoreA(_ sender: NSButton) { popMore(for: sender, replace: #selector(replaceA(_:)), editor: #selector(openLeftInEditor(_:)), isA: true) }
    @objc private func showMoreB(_ sender: NSButton) { popMore(for: sender, replace: #selector(replaceB(_:)), editor: #selector(openRightInEditor(_:)), isA: false) }

    /// 有効・無効は、メニューバーと同じ `validateMenuItem` が決める（同じ操作に、別の条件を持たない）。
    private func popMore(for button: NSButton, replace: Selector, editor: Selector, isA: Bool) {
        let menu = NSMenu()
        for (title, action) in [(isA ? S.menuReplaceA : S.menuReplaceB, replace),
                                (isA ? S.menuOpenEditorA : S.menuOpenEditorB, editor)] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 2), in: button)
    }

    // MARK: - Merge（片方をもう片方へ適用。3-Way Merge とは別の単純な merge）

    /// いま選ばれている違い。テキスト diff（生の中身のときだけ）でなければ nil。
    private var currentMergeHunk: (rows: TextRows, index: Int)? {
        guard let merge = pane as? TextMergeCapable, merge.isMergeable,
              let index = merge.currentHunkIndex else { return nil }
        return (merge.textRows, index)
    }

    /// 真ん中の矢印（▷ ◁）でチェックを入れた違いを、まとめて適用する（下の「N 件を適用」）。
    /// 後ろの違いから順に、メニューと同じ適用に渡す（前の違いの番号は、後ろを適用してもずれない）。
    /// 1 件ごとに、取り消しの記録が残る（⌘Z で 1 件ずつ戻る）。途中で失敗したら、そこで止める。
    /// クリップボード側へは書かない、というメニューの検査も同じに通す。
    /// 読み直し（裏で行う）が済んでから、次の 1 件を適用する。読み直しが終わる前に次へ進むと、古い表のまま、
    /// 違いの番号がずれる。**読み直しに失敗・タブが替わったときは、残りを捨てる**（取り消せない書き込みを続けない）。
    @objc func applyChecked(_ sender: Any?) {
        // 編集表示は、メモリ上の本文への適用で、その場で終わる（読み直しを待たない）。
        if let editor = pane as? TextEditPane {
            guard mayUse else { NSSound.beep(); return }
            editor.applyChecked()
            refreshTextApplyBar()
            return
        }
        guard mayUse, let table = pane as? TextTable else { NSSound.beep(); return }
        checkedQueue = table.checks.sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
        checkedSession = current
        stepChecked()
    }

    private func stepChecked() {
        guard let session = checkedSession, session === current, !checkedQueue.isEmpty else {
            cancelChecked(); return
        }
        let (index, target) = checkedQueue.removeFirst()
        guard mayUse, let t = pane as? TextTable,
              !(target == .right ? session.isClipboardB : session.isClipboardA),
              let spot = t.selectSpot(index) else { NSSound.beep(); cancelChecked(); return }
        spots.select(spot)
        if checkedQueue.isEmpty { checkedSession = nil } else { afterReload = true }
        if !applyMerge(into: target) { cancelChecked() }
        else if checkedQueue.isEmpty { refreshTextApplyBar() }
    }

    /// 1 件の適用の読み直しが済んだ。続きがあれば、次へ。
    private func continueChecked(after session: Session) {
        guard afterReload else { return }
        afterReload = false
        if session === current, checkedSession === session { stepChecked() } else { cancelChecked() }
    }

    private func cancelChecked() {
        checkedQueue = []; checkedSession = nil; afterReload = false
        refreshTextApplyBar()
    }

    @objc private func clearChecked(_ sender: Any?) {
        (pane as? TextTable)?.clearChecks()
        (pane as? TextEditPane)?.clearChecks()
        refreshTextApplyBar()
    }

    /// 下の適用の帯。チェックが 1 つ以上あるときだけ出す。
    private func refreshTextApplyBar() {
        let n = (pane as? TextTable)?.checks.count ?? (pane as? TextEditPane)?.checks.count ?? 0
        textApplyBar.isHidden = n == 0
        textApplyButton.title = S.t("\(n) 件を適用", "Apply \(n) item(s)")
        textApplyButton.invalidateIntrinsicContentSize()
        textApplyButton.needsDisplay = true
    }

    @objc func applyLeftToRight(_ sender: Any?) { applyMerge(into: .right) }
    @objc func applyRightToLeft(_ sender: Any?) { applyMerge(into: .left) }

    @discardableResult
    private func applyMerge(into target: TextRows.MergeTarget) -> Bool {
        // 編集中は、ファイルでなく、画面の本文へ適用する（保存は ⌘S。⌘Z で戻せる）。
        if let editor = pane as? TextEditPane {
            guard mayUse, let index = editor.selectedHunk else { NSSound.beep(); return false }
            return editor.applyHunk(index, into: target)
        }
        guard mayUse, let (rows, index) = currentMergeHunk,
              let urlA, let urlB,
              let result = rows.mergeResult(hunk: index, into: target) else { NSSound.beep(); return false }
        let data = result.data
        let url = target == .left ? urlA : urlB
        // 書き換える前の中身（いま表に出ているもの）。⌘Z で戻すために取っておく。
        let before = (target == .left ? rows.diff.left : rows.diff.right).data
        // 書く直前に、ディスクが、比べたときのままか確かめる（ほかで書き換えられていたら、上書きしない）。
        guard let onDisk = try? Data(contentsOf: url), onDisk == before else {
            let alert = NSAlert()
            alert.messageText = S.t("ほかで書き換えられています", "The file was changed elsewhere")
            alert.informativeText = S.t("「\(url.lastPathComponent)」は、比べたあとに変わったので、適用しませんでした。読み直します。",
                                        "“\(url.lastPathComponent)” changed after the comparison, so nothing was applied. Reloading.")
            alert.alertStyle = .warning
            alert.runModal()
            load(a: urlA, b: urlB)
            return false
        }
        rememberPosition(modifyingLeft: target == .left, spot: index)
        do {
            try data.write(to: url, options: .atomic)
            // 前の目印は、行が増減したぶんだけずらして残し、今回の行を足す。
            let marksBefore = current.mergeMarks
            var marksAfter = TextRows.shifting(marksBefore, by: result.edit)
            if let m = result.mark { marksAfter.append(m) }

            // 永続化（Diff Time Machine）
            let encoder = JSONEncoder()
            let marksBeforeJSON = (try? String(data: encoder.encode(marksBefore), encoding: .utf8)) ?? "[]"
            let marksAfterJSON = (try? String(data: encoder.encode(marksAfter), encoding: .utf8)) ?? "[]"
            let storeId = try? TimeMachineStore.shared.recordMerge(
                targetURL: url,
                spotIndex: index,
                beforeData: before,
                afterData: data,
                marksBeforeJSON: marksBeforeJSON,
                marksAfterJSON: marksAfterJSON
            )

            current.mergeHistory.append(MergeRecord(id: storeId, url: url, before: before, after: data,
                                                    marksBefore: marksBefore, marksAfter: marksAfter, spot: index))
            current.mergeMarks = marksAfter
            current.mergeRedo.removeAll()
            let otherURL = target == .left ? urlB : urlA
            TimeMachineStore.shared.discardRedo(for: otherURL)
            load(a: urlA, b: urlB)
            refreshHistory(force: true)   // 適用・取り消しの記録が、履歴に増減する
            return true
        } catch {
            showWriteError(title: S.mergeWriteFailedTitle, url: url, why: error.localizedDescription)
            return false
        }
    }

    /// 直前の「適用」を戻す。開いている 2 つのどちらかのファイルの記録だけ（別のファイルに
    /// 切り替えたあとの記録は捨てる）。**書いた後に別の場所で変えられていたら戻さない** ──
    /// 戻すと、その変更を黙って消してしまう。
    @objc func undoMerge(_ sender: Any?) {
        if let merge = pane as? Merge3Pane { guard mayUse else { NSSound.beep(); return }; merge.undo(); return }
        if let editor = pane as? TextEditPane { guard mayUse else { NSSound.beep(); return }; editor.undo(); return }   // 編集中は、編集の取り消し
        guard mayUse, let urlA, let urlB else { NSSound.beep(); return }
        let session = current
        while let last = session.mergeHistory.last, last.url != urlA, last.url != urlB {
            session.mergeHistory.removeLast()
        }

        let record: MergeRecord
        if let last = session.mergeHistory.last {
            record = last
        } else {
            let lastA = try? TimeMachineStore.shared.lastUndoableMerge(for: urlA)
            let lastB = try? TimeMachineStore.shared.lastUndoableMerge(for: urlB)
            let newest: TimeMachineStore.PersistedMergeRecord?
            switch (lastA, lastB) {
            case (.some(let a), .some(let b)): newest = a.appliedAt >= b.appliedAt ? a : b
            case (.some(let a), .none): newest = a
            case (.none, .some(let b)): newest = b
            case (.none, .none): newest = nil
            }
            guard let found = newest else { NSSound.beep(); return }
            record = MergeRecord(persisted: found)
        }

        guard let onDisk = try? Data(contentsOf: record.url), onDisk == record.after else {
            let alert = NSAlert()
            alert.messageText = S.mergeUndoFailedTitle
            alert.informativeText = S.mergeUndoChanged(record.url.path)
            alert.runModal()
            return
        }
        rememberPosition(modifyingLeft: record.url == urlA, spot: record.spot)
        do {
            try record.before.write(to: record.url, options: .atomic)
            if !session.mergeHistory.isEmpty {
                session.mergeHistory.removeLast()
            }
            if let id = record.id {
                try? TimeMachineStore.shared.setUndone(id: id, undone: true)
            }
            session.mergeRedo.append(record)
            session.mergeMarks = record.marksBefore
            load(a: urlA, b: urlB)
            refreshHistory(force: true)   // 適用・取り消しの記録が、履歴に増減する
        } catch {
            showWriteError(title: S.mergeUndoFailedTitle, url: record.url, why: error.localizedDescription)
        }
    }

    /// 戻した適用をやり直す（⌘⇧Z）。戻した直後の中身のままのときだけ ── 戻したあとに
    /// 別の場所で変えられていたら、その変更を消さない。
    @objc func redoMerge(_ sender: Any?) {
        if let merge = pane as? Merge3Pane { guard mayUse else { NSSound.beep(); return }; merge.redo(); return }
        if let editor = pane as? TextEditPane { guard mayUse else { NSSound.beep(); return }; editor.redo(); return }
        guard mayUse, let urlA, let urlB else { NSSound.beep(); return }
        let session = current
        while let last = session.mergeRedo.last, last.url != urlA, last.url != urlB {
            session.mergeRedo.removeLast()
        }

        let record: MergeRecord
        if let last = session.mergeRedo.last {
            record = last
        } else {
            let lastA = try? TimeMachineStore.shared.lastRedoableMerge(for: urlA)
            let lastB = try? TimeMachineStore.shared.lastRedoableMerge(for: urlB)
            let nextRecord: TimeMachineStore.PersistedMergeRecord?
            switch (lastA, lastB) {
            case (.some(let a), .some(let b)): nextRecord = a.appliedAt <= b.appliedAt ? a : b
            case (.some(let a), .none): nextRecord = a
            case (.none, .some(let b)): nextRecord = b
            case (.none, .none): nextRecord = nil
            }
            guard let found = nextRecord else { NSSound.beep(); return }
            record = MergeRecord(persisted: found)
        }

        guard let onDisk = try? Data(contentsOf: record.url), onDisk == record.before else {
            let alert = NSAlert()
            alert.messageText = S.mergeRedoFailedTitle
            alert.informativeText = S.mergeUndoChanged(record.url.path)
            alert.runModal()
            return
        }
        rememberPosition(modifyingLeft: record.url == urlA, spot: record.spot)
        do {
            try record.after.write(to: record.url, options: .atomic)
            if !session.mergeRedo.isEmpty {
                session.mergeRedo.removeLast()
            }
            if let id = record.id {
                try? TimeMachineStore.shared.setUndone(id: id, undone: false)
            }
            session.mergeHistory.append(record)
            session.mergeMarks = record.marksAfter
            load(a: urlA, b: urlB)
            refreshHistory(force: true)   // 適用・取り消しの記録が、履歴に増減する
        } catch {
            showWriteError(title: S.mergeRedoFailedTitle, url: record.url, why: error.localizedDescription)
        }
    }

    private var canUndoMerge: Bool {
        if let merge = pane as? Merge3Pane { return mayUse && merge.canUndo }
        if let editor = pane as? TextEditPane { return mayUse && editor.canUndo }
        guard mayUse, let urlA, let urlB else { return false }
        if current.mergeHistory.contains(where: { $0.url == urlA || $0.url == urlB }) {
            return true
        }
        return TimeMachineStore.shared.hasUndoableMerge(for: urlA) ||
               TimeMachineStore.shared.hasUndoableMerge(for: urlB)
    }

    private var canRedoMerge: Bool {
        if let merge = pane as? Merge3Pane { return mayUse && merge.canRedo }
        if let editor = pane as? TextEditPane { return mayUse && editor.canRedo }
        guard mayUse, let urlA, let urlB else { return false }
        if current.mergeRedo.contains(where: { $0.url == urlA || $0.url == urlB }) {
            return true
        }
        return TimeMachineStore.shared.hasRedoableMerge(for: urlA) ||
               TimeMachineStore.shared.hasRedoableMerge(for: urlB)
    }

    private func showWriteError(title: String, url: URL, why: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = S.mergeWriteFailed(url.path, why)
        alert.runModal()
    }

    /// タブを消す（ファイル ▸ 比較を消す・⌘⌫・ツールバー「消す」）。最後の 1 つなら
    /// 窓は閉じず、空のタブへ戻る。
    @objc func clearComparison(_ sender: Any?) { closeTab(at: activeIndex) }

    /// ファイル ▸ 閉じた比較を開き直す（⌘⇧T）。いちばん新しく閉じた組を新しいタブで開く。
    @objc func reopenClosedComparison(_ sender: Any?) {
        guard mayUse else { NSSound.beep(); return }
        guard let entry = closedComparisons.pop() else { NSSound.beep(); return }
        openNewComparison(a: entry.a, b: entry.b)
    }

    /// ドロップ。2 つなら**新しいタブ**として比べる（今のタブが空ならそこへ入れる）。
    /// 1 つで、組がもうあるなら**落とした側だけ差し替える**（左半分なら A、右半分なら B）。
    /// 組が無ければ、もう 1 つを待つ。
    func drop(urls: [URL], at point: NSPoint?) {
        guard mayUse else { NSSound.beep(); return }
        let files = urls.filter {
            let v = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            return v?.isRegularFile == true || v?.isDirectory == true
        }
        if files.count >= 2 {
            openNewComparison(a: files[0], b: files[1])
        } else if let one = files.first {
            if let a = urlA, let b = urlB, let point, let width = window?.contentView?.bounds.width {
                if point.x < width / 2 { load(a: one, b: b) } else { load(a: a, b: one) }
            } else if let a = pendingA {
                load(a: a, b: one)
            } else {
                pendingA = one
                current.labelAText = S.left + "  " + one.lastPathComponent
                reloadTabs()
                renderActiveSession()
            }
        }
    }

    // MARK: - 先頭／末尾へ（⌘↑ ⌘↓）

    /// 表が入っているスクロールビュー（Hex・テキスト・一覧・フォント）。画像・PDF は自前の見方なので nil。
    private var paneScrollView: NSScrollView? {
        // TextTable は地図との入れ物が view
        (pane as? TextTable)?.scrollView ?? (pane as? TextEditPane)?.scrollView ?? (pane as? CSVPane)?.scrollView
            ?? (pane as? Merge3Pane)?.scrollView ?? (pane as? ListPane)?.scrollView ?? pane?.view as? NSScrollView
    }

    @objc func scrollToTop(_ sender: Any?) { scrollPane(toBottom: false) }
    @objc func scrollToBottom(_ sender: Any?) { scrollPane(toBottom: true) }

    private func scrollPane(toBottom: Bool) {
        guard mayUse, let scroll = paneScrollView, let doc = scroll.documentView else { NSSound.beep(); return }
        let clip = scroll.contentView
        let y = toBottom ? max(0, doc.frame.height - clip.bounds.height) : 0
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    /// 表にキー入力を渡す（fn+↑↓ の PageUp／PageDown、↑↓ の 1 行移動が効くように）。
    /// 渡さないと、ファイルを開いた直後はどのキーも受け手がいない。
    private func focusPaneTable() {
        guard mayUse else { return }
        // 編集表示は、本文にキーを渡す（渡さないと、見出しの `⋯` ボタンが、最初の受け手になり、青い印が出る）。
        if let editor = pane as? TextEditPane { window?.makeFirstResponder(editor.leftTextView); return }
        guard let table = paneScrollView?.documentView as? NSTableView else { return }
        window?.makeFirstResponder(table)
    }

    // MARK: - 次へ／前へ（View メニュー・⌥↓ ⌥↑）

    @objc func nextSpot(_ sender: Any?) {
        guard let i = pane?.revealNextSpot() else { NSSound.beep(); return }
        spots.select(i)
    }

    @objc func previousSpot(_ sender: Any?) {
        guard let i = pane?.revealPreviousSpot() else { NSSound.beep(); return }
        spots.select(i)
    }

    // MARK: - ツールバー

    /// 窓の上のボタン。メニューと同じ命令に絵を付けただけ（中身はメニューの action）。
    /// 初めて開いた人が、ドロップ以外の入口を見つけられるように。
    /// ツールバーに出すのは、この 2 つだけ（前へ／次へは、最下部のステータスバーと ⌥↑ ⌥↓）。ほかの操作（左右を替える・外部エディタで開く・適用・
    /// 元に戻す・閉じる）は、メニューとショートカットにあり、差分の横の小さな操作にも出す。
    /// アイコンを並べない（WinMerge の好きなところは機能で、アイコンの行列ではない）。
    private enum Tool: String, CaseIterable {
        case open, timeMachine
        var id: NSToolbarItem.Identifier { NSToolbarItem.Identifier(rawValue) }
        var label: String {
            switch self {
            case .open:        return S.toolOpen
            case .timeMachine: return S.toolTimeMachine
            }
        }
        var symbol: String {
            switch self {
            case .open:        return "folder"
            case .timeMachine: return "clock.arrow.circlepath"
            }
        }
        var action: Selector {
            switch self {
            case .open:        return #selector(AppDelegate.openTwoFiles(_:))
            case .timeMachine: return #selector(MainWindowController.openTimeMachineSnapshot(_:))
            }
        }
    }

    private func buildToolbar() {
        let toolbar = NSToolbar(identifier: "main")
        toolbar.delegate = self
        toolbar.displayMode = .iconAndLabel
        toolbar.allowsUserCustomization = false
        window?.toolbar = toolbar
        window?.toolbarStyle = .unified
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [Tool.open.id, .flexibleSpace, Tool.timeMachine.id]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        guard let tool = Tool(rawValue: id.rawValue) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = tool.label
        item.toolTip = tool.label
        item.image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.label)
        item.action = tool.action
        // target は nil ＝ responder chain（開く は AppDelegate、あとはこの窓）。
        item.target = nil
        item.isBordered = true
        return item
    }

    /// 組が無いときは「前へ／次へ」を灰色に。「開く」だけは常に。
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool {
        switch Tool(rawValue: item.itemIdentifier.rawValue) {
        case .open, .none: return mayUse
        case .timeMachine: return mayUse && (urlA != nil || urlB != nil)
        }
    }

    // MARK: - 組み立て

    private func buildLayout() {
        guard let window else { return }
        let content = DropView()
        content.onDrop = { [weak self] urls, point in self?.drop(urls: urls, at: point) }
        content.hasPair = { [weak self] in self?.urlA != nil && self?.urlB != nil }
        window.contentView = content

        for l in [labelA, labelB] {
            l.font = .systemFont(ofSize: 13, weight: .semibold)
            l.lineBreakMode = .byTruncatingMiddle
        }
        summary.font = .systemFont(ofSize: 12)
        summary.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = .secondaryLabelColor
        hint.alignment = .center
        hintAlt.font = .systemFont(ofSize: 11)
        hintAlt.textColor = .tertiaryLabelColor
        hintAlt.alignment = .center
        recentHeader.font = .systemFont(ofSize: 11, weight: .semibold)
        recentHeader.textColor = .tertiaryLabelColor
        recentHeader.alignment = .center
        recentList.orientation = .vertical
        recentList.alignment = .centerX
        recentList.spacing = 3
        let recentBlock = NSStackView(views: [recentHeader, recentList])
        recentBlock.orientation = .vertical
        recentBlock.alignment = .centerX
        recentBlock.spacing = 8
        recentBlock.edgeInsets = NSEdgeInsets(top: 18, left: 0, bottom: 0, right: 0)
        hintStack.orientation = .vertical
        hintStack.alignment = .centerX
        hintStack.spacing = 6
        hintStack.addArrangedSubview(hint)
        hintStack.addArrangedSubview(hintAlt)
        hintStack.addArrangedSubview(recentBlock)

        let names = NSStackView(views: [nameHead(path: pathA, button: moreA, side: #selector(showMoreA(_:))),
                                        nameHead(path: pathB, button: moreB, side: #selector(showMoreB(_:)))])
        names.orientation = .horizontal
        names.distribution = .fillEqually

        accessNote.font = .systemFont(ofSize: 11)
        accessNote.textColor = .secondaryLabelColor
        accessNote.alignment = .right
        accessNote.setContentHuggingPriority(.required, for: .horizontal)

        let header = NSStackView(views: [names])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 4
        header.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 8, right: 16)
        header.translatesAutoresizingMaskIntoConstraints = false
        headerBox.addSubview(header)
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: headerBox.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: headerBox.trailingAnchor),
            header.topAnchor.constraint(equalTo: headerBox.topAnchor),
            header.bottomAnchor.constraint(equalTo: headerBox.bottomAnchor),
        ])

        bodySplit.isVertical = true
        bodySplit.dividerStyle = .thin
        bodySplit.addArrangedSubview(paneHost)
        bodySplit.addArrangedSubview(historyPanel)
        bodySplit.setHoldingPriority(.defaultLow, forSubviewAt: 0)
        bodySplit.setHoldingPriority(.defaultHigh, forSubviewAt: 1)
        let minW = historyPanel.widthAnchor.constraint(greaterThanOrEqualToConstant: HistoryPanel.minWidth)
        let maxW = historyPanel.widthAnchor.constraint(lessThanOrEqualToConstant: 380)
        minW.priority = .init(999); maxW.priority = .init(999)
        NSLayoutConstraint.activate([minW, maxW])
        historyPanel.isHidden = !historyShown
        historyPanel.onSideChange = { [weak self] in self?.clearHistorySelection(); self?.refreshHistory(force: true) }
        historyPanel.onSelect = { [weak self] item, older in self?.selectHistory(item, older: older) }
        historyPanel.onExitPreview = { [weak self] in self?.exitHistoryPreview() }
        bodySplit.setContentHuggingPriority(.defaultLow, for: .vertical)
        bodySplit.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        statusBar.onShowList = { [weak self] button in self?.showSpotsList(from: button) }
        statusBar.setContentHuggingPriority(.required, for: .vertical)

        timelineBar.isHidden = true
        textApplyButton.target = self
        textApplyButton.action = #selector(applyChecked(_:))
        textClearButton.title = S.t("チェックを外す", "Clear")
        textClearButton.bezelStyle = .inline
        textClearButton.controlSize = .small
        textClearButton.target = self
        textClearButton.action = #selector(clearChecked(_:))
        let applySpacer = NSView()
        applySpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        for v in [textApplyButton, textClearButton, applySpacer] as [NSView] { textApplyBar.addArrangedSubview(v) }
        textApplyBar.orientation = .horizontal
        textApplyBar.spacing = 12
        textApplyBar.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 6, right: 12)
        textApplyBar.isHidden = true
        let root = NSStackView(views: [headerBox, timelineBar, bodySplit, textApplyBar, statusBar])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 0
        root.translatesAutoresizingMaskIntoConstraints = false
        // 縦に余った幅は、本体（bodySplit）が取る。見出し・ステータスバーなどは、固有の大きさを持たない NSView なので、
        // 「伸びにくさの優先度」（hugging）は効かない。実際に伸びを抑えるのは、見出しの中の制約（優先度 250）。
        // そこで本体に「できるだけ大きくなりたい」という弱い希望（優先度 100）を持たせて、余りが、必ず本体へ行くようにする。
        // （以前は、引き分けのような決まり方で、本体が潰れて、見出しが伸びる画面が出た。）
        let grow = bodySplit.heightAnchor.constraint(equalToConstant: 10_000)
        grow.priority = NSLayoutConstraint.Priority(100)
        grow.isActive = true
        content.addSubview(root)
        timelineBar.widthAnchor.constraint(equalTo: root.widthAnchor).isActive = true
        hintCard.material = .popover
        hintCard.blendingMode = .withinWindow
        hintCard.state = .active
        hintCard.wantsLayer = true
        hintCard.layer?.cornerRadius = 16
        hintCard.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(hintCard)
        content.addSubview(hintStack)
        hintStack.translatesAutoresizingMaskIntoConstraints = false

        // 左のタブ一覧（開いている比較。MRDown / MrEditor と同じ、左サイドバーの形）。
        tabs.scrollView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(tabs.scrollView)
        let tabsWidthConstraint = tabs.scrollView.widthAnchor.constraint(equalToConstant: Self.tabSidebarWidth(tabCount: sessions.count))
        tabsWidth = tabsWidthConstraint
        tabs.scrollView.isHidden = tabsWidthConstraint.constant == 0
        NSLayoutConstraint.activate([
            tabs.scrollView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tabs.scrollView.topAnchor.constraint(equalTo: content.topAnchor),
            tabs.scrollView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            tabsWidthConstraint,
        ])

        // 試用切れの板。表の上に被せる（表そのものは残しておき、鍵を入れたら戻る）。
        lock.onLicense = { [weak self] in self?.openLicense() }
        lock.onBuy = { [weak self] in if let u = self?.purchaseURL { NSWorkspace.shared.open(u) } }
        lock.translatesAutoresizingMaskIntoConstraints = false
        lock.isHidden = true
        content.addSubview(lock)
        NSLayoutConstraint.activate([
            lock.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            lock.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            lock.topAnchor.constraint(equalTo: paneHost.topAnchor),
            lock.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])

        // 見出しを、左右の文字の列の真上へ（TextTable の並び: 行番号 56｜文字｜矢印の列 40｜行番号 56｜文字｜地図 16）。
        names.translatesAutoresizingMaskIntoConstraints = false
        names.spacing = 112
        NSLayoutConstraint.activate([
            names.leadingAnchor.constraint(equalTo: paneHost.leadingAnchor, constant: 62),
            names.trailingAnchor.constraint(equalTo: paneHost.trailingAnchor, constant: -(DiffMapView.width + 6)),
        ])
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: tabs.scrollView.trailingAnchor),
            root.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            root.topAnchor.constraint(equalTo: content.topAnchor),
            root.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            headerBox.widthAnchor.constraint(equalTo: root.widthAnchor),
            bodySplit.widthAnchor.constraint(equalTo: root.widthAnchor),
            statusBar.widthAnchor.constraint(equalTo: root.widthAnchor),
            textApplyBar.widthAnchor.constraint(equalTo: root.widthAnchor),
            textApplyBar.heightAnchor.constraint(equalToConstant: 44),
            hintStack.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            hintStack.centerYAnchor.constraint(equalTo: content.centerYAnchor),
            hintCard.leadingAnchor.constraint(equalTo: hintStack.leadingAnchor, constant: -28),
            hintCard.trailingAnchor.constraint(equalTo: hintStack.trailingAnchor, constant: 28),
            hintCard.topAnchor.constraint(equalTo: hintStack.topAnchor, constant: -18),
            hintCard.bottomAnchor.constraint(equalTo: hintStack.bottomAnchor, constant: 18),
        ])
    }
}

/// 右の一覧。項目を選ぶと表がそこへ飛ぶ。中身の種類は知らない（見出しの文字列だけ）。
@MainActor
final class SpotList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let tableView = NSTableView()
    let scrollView = NSScrollView()
    var titles: [String] = [] { didSet { selected = nil; tableView.reloadData(); onChange?() } }
    var onSelect: ((Int) -> Void)?
    /// いま選んでいる違い（ステータスバーの「2 / 3」）と、その変化。
    private(set) var selected: Int?
    var onChange: (() -> Void)?
    private var suppress = false

    override init() {
        super.init()
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("spot"))
        col.title = S.spotsHeader
        tableView.addTableColumn(col)
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = 20
        tableView.headerView = NSTableHeaderView()
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
    }

    func applyColors() {
        let t = Theme.current()
        tableView.backgroundColor = t.isSystem ? .controlBackgroundColor : t.chromeBackground
        tableView.reloadData()
    }

    func select(_ i: Int) {
        guard titles.indices.contains(i) else { return }
        suppress = true
        tableView.selectRowIndexes(IndexSet(integer: i), byExtendingSelection: false)
        tableView.scrollRowToVisible(i)
        suppress = false
        if selected != i { selected = i; onChange?() }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { titles.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeLabelCell(NSUserInterfaceItemIdentifier("spotCell"),
                                           font: .monospacedSystemFont(ofSize: 11, weight: .regular))
        cell.lineBreakMode = .byTruncatingTail
        cell.stringValue = titles[row]
        cell.textColor = Theme.current().chromeText
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !suppress, tableView.selectedRow >= 0 else { return }
        selected = tableView.selectedRow
        onChange?()
        onSelect?(tableView.selectedRow)
    }
}

/// 最近の比較、1 行分。押すとその組を開き直す。
final class RecentRow: NSButton {
    var onClick: (() -> Void)?

    init(title: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: 0, height: 0))
        isBordered = false
        setButtonType(.momentaryChange)
        font = .systemFont(ofSize: 12)
        cell?.lineBreakMode = .byTruncatingMiddle
        setAttributed(title, hovering: false)
        target = self
        action = #selector(tapped)
        let trackingOptions: NSTrackingArea.Options = [.mouseEnteredAndExited, .inVisibleRect, .activeInKeyWindow]
        addTrackingArea(NSTrackingArea(rect: NSRect.zero, options: trackingOptions, owner: self, userInfo: nil))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private func setAttributed(_ title: String, hovering: Bool) {
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: hovering ? NSColor.labelColor : NSColor.secondaryLabelColor,
            .underlineStyle: hovering ? NSUnderlineStyle.single.rawValue : 0,
        ])
    }

    override func mouseEntered(with event: NSEvent) {
        setAttributed(attributedTitle.string, hovering: true)
        NSCursor.pointingHand.set()
    }
    override func mouseExited(with event: NSEvent) {
        setAttributed(attributedTitle.string, hovering: false)
    }

    @objc private func tapped() { onClick?() }
}

/// ファイルのドロップを受ける地。組がもうあるときは、左右どちらの半分に落とすかを示す。
final class DropView: NSView {
    var onDrop: (([URL], NSPoint) -> Void)?
    /// 組があるか（左右の半分に意味があるのはそのときだけ）。
    var hasPair: (() -> Bool)?
    private var hoverLeft: Bool?

    override init(frame: NSRect) {
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    private func fileCount(_ sender: NSDraggingInfo) -> Int {
        (sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                options: [.urlReadingFileURLsOnly: true]) as? [URL])?.count ?? 0
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateHover(sender)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        updateHover(sender)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        hoverLeft = nil
        needsDisplay = true
    }

    private func updateHover(_ sender: NSDraggingInfo) {
        // 1 つだけ、かつ組があるときだけ半分を示す。
        guard fileCount(sender) == 1, hasPair?() == true else { hoverLeft = nil; needsDisplay = true; return }
        let p = convert(sender.draggingLocation, from: nil)
        hoverLeft = p.x < bounds.midX
        needsDisplay = true
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        hoverLeft = nil
        needsDisplay = true
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                          options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        guard !urls.isEmpty else { return false }
        onDrop?(urls, convert(sender.draggingLocation, from: nil))
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let hoverLeft else { return }
        let half = NSRect(x: hoverLeft ? 0 : bounds.midX, y: 0, width: bounds.midX, height: bounds.height)
        NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
        half.fill()
        let label = hoverLeft ? S.replaceAHint : S.replaceBHint
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
            .foregroundColor: NSColor.controlAccentColor,
        ]
        let size = label.size(withAttributes: attrs)
        label.draw(at: NSPoint(x: half.midX - size.width / 2, y: half.midY - size.height / 2), withAttributes: attrs)
    }
}

/// 試用が終わったあとの板。理由と、次にできること（買う・鍵を入れる）だけを言う。
final class LockView: NSView {
    var onLicense: (() -> Void)?
    var onBuy: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        let title = NSTextField(labelWithString: S.trialOverTitle)
        title.font = .systemFont(ofSize: 20, weight: .semibold)
        title.alignment = .center
        let body = NSTextField(wrappingLabelWithString: S.trialOverBody)
        body.alignment = .center
        body.textColor = .secondaryLabelColor
        body.preferredMaxLayoutWidth = 420
        let buy = NSButton(title: S.purchase, target: self, action: #selector(buyTapped))
        buy.keyEquivalent = "\r"
        let lic = NSButton(title: S.menuLicense, target: self, action: #selector(licenseTapped))
        let buttons = NSStackView(views: [lic, buy])
        buttons.orientation = .horizontal
        buttons.spacing = 12
        let stack = NSStackView(views: [title, body, buttons])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) は使わない") }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
    }

    /// 下の表へクリックやドロップを通さない。
    override func mouseDown(with event: NSEvent) {}
    override func hitTest(_ point: NSPoint) -> NSView? { isHidden ? nil : (super.hitTest(point) ?? self) }

    @objc private func buyTapped() { onBuy?() }
    @objc private func licenseTapped() { onLicense?() }
}
