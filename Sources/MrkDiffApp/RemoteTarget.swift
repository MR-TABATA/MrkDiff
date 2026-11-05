import Foundation
import AppKit
import MrDiffCore

/// ssh 先（`host:/path` / `user@host:path`）。**認証は OS の ssh に任せる**（パスワードや鍵を
/// このアプリが受け取らない）── CLI（`mrdiff --ssh`）と同じ線。
struct RemoteSpec: Equatable, Hashable {
    let host: String
    let path: String

    /// 画面に出す名前（`host:/path`）。
    var display: String { "\(host):\(path)" }
    var lastPathComponent: String { (path as NSString).lastPathComponent }
    /// タブに出す短い名前（`host:ファイル名`）。
    var tabName: String { "\(host):\(lastPathComponent)" }

    /// 配下の相対パス（フォルダ比較の行を開くとき）。末尾の `/` が重ならないようにする。
    func appending(_ relative: String) -> RemoteSpec {
        let base = path.hasSuffix("/") ? String(path.dropLast()) : path
        return RemoteSpec(host: host, path: base + "/" + relative)
    }
}

/// 比べる側の 1 つ。手元のファイル／フォルダか、ssh 先か、クリップボードか。
enum Endpoint: Equatable {
    case local(URL)
    case remote(RemoteSpec)
    case clipboard(URL, tempRoot: URL)

    var remote: RemoteSpec? { if case .remote(let s) = self { return s } else { return nil } }
    var localURL: URL? {
        switch self {
        case .local(let url): return url
        case .remote: return nil
        case .clipboard(let url, _): return url
        }
    }
    var isClipboard: Bool { if case .clipboard = self { return true } else { return false } }
    var clipboardTempRoot: URL? { if case .clipboard(_, let root) = self { return root } else { return nil } }

    /// 左右の見出しに出す名前（手元はファイル名、ssh 先は `host:/path`、クリップボードは固定名）。
    var display: String {
        switch self {
        case .local(let u):  return u.lastPathComponent
        case .remote(let s): return s.display
        case .clipboard:     return S.clipboard
        }
    }
    /// タブ・ウィンドウのタイトルに出す短い名前。
    var shortName: String {
        switch self {
        case .local(let u):  return u.lastPathComponent
        case .remote(let s): return s.tabName
        case .clipboard:     return S.clipboard
        }
    }

    func appending(_ relative: String) -> Endpoint {
        switch self {
        case .local(let u):  return .local(u.appendingPathComponent(relative))
        case .remote(let s): return .remote(s.appending(relative))
        case .clipboard(let url, let root): return .clipboard(url.appendingPathComponent(relative), tempRoot: root)
        }
    }
}

extension PathInput {
    /// 入力欄の文字列を、比べる側にする。ssh 先（`host:/path`）なら存在は見ない（ここでは繋がない）。
    /// "clipboard" などが入力された場合はクリップボードから一時ファイルを生成して解決する。
    /// 空なら nil。手元のパスは従来どおり（絶対パス・`~/`・存在する）。
    /// `pasteboard` は、テスト用に差し替えられる（既定は、本物のクリップボード）。
    static func resolveEndpoint(_ raw: String, pasteboard: NSPasteboard = .general) throws -> Endpoint? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed == "clipboard" || trimmed == "--clipboard" || trimmed == "clip" || trimmed == "pb" {
            let (fileURL, tempRoot) = try ClipboardAccess.makeTemporaryFile(pasteboard: pasteboard)
            return .clipboard(fileURL, tempRoot: tempRoot)
        }
        if let remote = parseRemote(raw) { return .remote(remote) }
        guard let url = try resolve(raw) else { return nil }
        return .local(url)
    }

    /// ssh 先と読めるときだけ `RemoteSpec` にする。判定は CLI（`Input.parse`）と同じ。
    /// **ホスト名の先頭が `-` のものは断る**（`ssh` に渡すと、ホストでなくオプションとして読まれる）。
    static func parseRemote(_ raw: String) -> RemoteSpec? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.count >= 2, let first = s.first, let last = s.last, first == last, first == "'" || first == "\"" {
            s = String(s.dropFirst().dropLast())
        }
        guard !s.isEmpty, case .ssh(let host, let path) = Input.parse(s), !host.hasPrefix("-") else { return nil }
        return RemoteSpec(host: host, path: unescapeShell(path))
    }
}

/// ssh 先の中身を取る。**ssh と scp を呼ぶだけ**（`BatchMode`＝パスワードを聞かない。鍵が無ければ即失敗）。
enum RemoteAccess {
    enum Kind: Equatable { case file, directory, missing }

    struct Failure: Error, Equatable {
        let message: String
    }

    /// ssh 先が、ファイルか・フォルダか・無いか。**1 回の ssh で調べる**。
    static func kind(of spec: RemoteSpec) throws -> Kind {
        let quoted = "'" + spec.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        let script = "if [ -d \(quoted) ]; then echo directory; elif [ -f \(quoted) ]; then echo file; else echo missing; fi"
        let out = try runSSH(host: spec.host, script: script)
        switch out.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "directory": return .directory
        case "file":      return .file
        case "missing":   return .missing
        default:          throw Failure(message: out.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// ssh 先のファイルを 1 つ、手元の `url` へ取る（scp）。
    static func fetch(_ spec: RemoteSpec, to url: URL) throws {
        do {
            let data = try scpFetch(host: spec.host, path: spec.path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        } catch let error as Failure {
            throw error
        } catch {
            throw Failure(message: "\(error)")
        }
    }

    /// ssh 先のフォルダの中身の指紋（相対パス → MD5）。リモートで find と md5 を走らせ、1 往復。
    static func fingerprints(_ spec: RemoteSpec) throws -> [String: String] {
        do { return try RemoteTree.ssh(host: spec.host, path: spec.path) }
        catch { throw Failure(message: "\(error)") }
    }

    private static func runSSH(host: String, script: String) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", host, script]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { throw Failure(message: "ssh not found") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errText = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw Failure(message: errText.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// ssh 先から取ってきたファイルの置き場。タブごとに 1 つ作り、タブを閉じれば消す。
/// 閉じずに終わった分（アプリを終了した・落ちた）は、終了時と次の起動時に、まとめて掃除する。
enum RemoteScratch {
    static let prefix = "MrkDiffHex-remote-"

    /// 新しいタブ用の置き場の場所（作るのは、取るとき）。
    static func newRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString)
    }

    /// 置き場を全部消す。`directory` はテスト用に差し替えられる。
    static func removeAll(in directory: URL = FileManager.default.temporaryDirectory) {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasPrefix(prefix) {
            try? fm.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}
