import Foundation

/// 対応する git クライアント。**サポートレベルは実機検証済みの事実だけに基づく**──
/// 公式ドキュメントか、独立した複数ソースが一致するものだけを `autoGitConfig` /
/// `autoProprietary` にする。保存先や書式が非公開のものを憶測で書きにいかない
/// （壊すと直せないのはこちらのファイルではなく相手のアプリの設定）。
enum GitClient: CaseIterable {
    case commandLine
    case tower
    case gitfox
    case gitkraken
    case fork
    case sourcetree
    case githubDesktop
    case sublimeMerge

    /// 検出に使う `/Applications` 内の名前。コマンドラインは別ロジックで検出する。
    var appBundleName: String? {
        switch self {
        case .commandLine:   return nil
        case .tower:         return "Tower.app"
        case .gitfox:        return "Gitfox.app"
        case .gitkraken:     return "GitKraken.app"
        case .fork:          return "Fork.app"
        case .sourcetree:    return "Sourcetree.app"
        case .githubDesktop: return "GitHub Desktop.app"
        case .sublimeMerge:  return "Sublime Merge.app"
        }
    }

    var displayName: String {
        switch self {
        case .commandLine:   return S.t("git（コマンドライン）", "git (command line)")
        case .tower:         return "Tower"
        case .gitfox:        return "Gitfox"
        case .gitkraken:     return "GitKraken"
        case .fork:          return "Fork"
        case .sourcetree:    return "Sourcetree"
        case .githubDesktop: return "GitHub Desktop"
        case .sublimeMerge:  return "Sublime Merge"
        }
    }

    enum SupportLevel {
        /// `git config --global` を書くだけで完結する。
        case autoGitConfig
        /// アプリ独自の設定ファイルへ直接書き込める（構造を裏取り済み）。
        case autoProprietary
        /// git 設定は書けるが、アプリ側で「Automatic」等を選ぶ一手だけ手動が要る。
        case gitConfigPlusManualToggle
        /// 独自の Custom 欄はあるが保存先が非公開。コマンドを見せて手で貼ってもらう。
        case instructionsOnly
        /// 外部 diff ツールの仕組み自体が存在しない。
        case unsupported
    }

    var supportLevel: SupportLevel {
        switch self {
        case .commandLine:            return .autoGitConfig
        case .tower:                  return .autoProprietary
        case .gitfox, .gitkraken:     return .gitConfigPlusManualToggle
        case .fork, .sourcetree:      return .instructionsOnly
        case .githubDesktop, .sublimeMerge: return .unsupported
        }
    }

    /// `gitConfigPlusManualToggle` のとき、gitconfig を書いた後に見せる一言。
    var postRegisterNote: String? {
        switch self {
        case .gitfox:
            return S.t("Gitfox の環境設定 > Integration で、Diff Tool を「Automatic」にしてください。",
                       "In Gitfox's Settings > Integration, set Diff Tool to “Automatic”.")
        case .gitkraken:
            return S.t("GitKraken の環境設定で、Diff Tool を「Git Config Default」にしてください。",
                       "In GitKraken's Preferences, set the Diff Tool to “Git Config Default”.")
        default:
            return nil
        }
    }
}
