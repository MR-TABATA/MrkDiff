import Foundation

/// インストール済みクライアントの検出。**`/Applications` 配下の存在チェックのみ**
/// （bundle ID を当てにいく方法は、外れても実害は無いが確認の手段が無いため使わない。
/// 存在チェックなら外れても「未検出」になるだけで、書き込み側の安全性には影響しない）。
enum GitClientDetector {
    /// 通常の git バイナリの置き場所（Xcode Command Line Tools と Homebrew の 2 通り）。
    static let gitCandidatePaths = ["/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"]

    static func isInstalled(
        _ client: GitClient,
        fileManager: FileManager = .default,
        applicationsDirectory: String = "/Applications"
    ) -> Bool {
        switch client {
        case .commandLine:
            return gitCandidatePaths.contains { fileManager.fileExists(atPath: $0) }
        default:
            guard let name = client.appBundleName else { return false }
            return fileManager.fileExists(atPath: "\(applicationsDirectory)/\(name)")
        }
    }

    /// 検出できたクライアントだけを、`GitClient.allCases` の順で返す。
    static func installedClients(
        fileManager: FileManager = .default,
        applicationsDirectory: String = "/Applications"
    ) -> [GitClient] {
        GitClient.allCases.filter { isInstalled($0, fileManager: fileManager, applicationsDirectory: applicationsDirectory) }
    }
}
