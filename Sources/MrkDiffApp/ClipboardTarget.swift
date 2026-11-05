import Foundation
import AppKit
import MrDiffCore

/// クリップボードから取ってきた一時ファイルの置き場。
enum ClipboardScratch {
    static let prefix = "MrkDiffHex-clipboard-"

    /// 新しい比較用の一時置き場。`directory` はテスト用に差し替えられる。
    static func newRoot(in directory: URL = FileManager.default.temporaryDirectory) -> URL {
        directory.appendingPathComponent(prefix + UUID().uuidString)
    }

    /// 置き場を全部消す。`directory` はテスト用に差し替えられる。
    static func removeAll(in directory: URL = FileManager.default.temporaryDirectory) {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasPrefix(prefix) {
            try? files.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}

extension ClipboardScratch {
    /// 開けなかった組が持つ、クリップボードの一時置き場を消す（クリップボードでないものは、触らない）。
    static func discard(_ endpoints: [Endpoint?]) {
        for case let root? in endpoints.map({ $0?.clipboardTempRoot }) {
            try? FileManager.default.removeItem(at: root)
        }
    }
}

/// 「クリップボードと比較…」を押したときの動き。
enum ClipboardCompareAction: Equatable {
    /// 左を待っている（1 つだけ開いた直後）。待っているファイルと、クリップボードを比べる。
    case completeWaiting
    case replaceRight
    case replaceLeft
    /// 何も開いていない、または両方開いている。ファイルを選んでもらう。
    case chooseFile

    /// 待ち（`pendingA`）のときは `urlA` も `urlB` も空なので、`pendingA` を先に見る。
    static func decide(urlA: URL?, urlB: URL?, pendingA: URL?) -> ClipboardCompareAction {
        if pendingA != nil { return .completeWaiting }
        if urlA != nil && urlB == nil { return .replaceRight }
        if urlA == nil && urlB != nil { return .replaceLeft }
        return .chooseFile
    }
}

/// クリップボードの内容を読み出し、一時ファイルとして保存する。
enum ClipboardAccess {
    enum Failure: LocalizedError, Equatable {
        /// 文字も画像も入っていない（空、または、他の種類だけ）。
        case empty

        var errorDescription: String? {
            switch self {
            case .empty: return S.emptyClipboard
            }
        }
    }

    /// クリップボードの中身を読む。文字があれば文字、無ければ PNG、無ければ TIFF。
    /// **何も無いときだけ** `Failure.empty`。それ以外の失敗は、原因を変えずに投げる（「空」にすり替えない）。
    static func readClipboard(from pasteboard: NSPasteboard = .general) throws -> Data {
        if let text = pasteboard.string(forType: .string), !text.isEmpty {
            return Data(text.utf8)
        }
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pasteboard.data(forType: type), !data.isEmpty { return data }
        }
        throw Failure.empty
    }

    /// クリップボードからデータを読み取り、一時ファイルに保存してその URL と親ディレクトリを返す。
    /// 書き込みに失敗したら、作りかけの置き場を消してから、元のエラーを投げる（残さない）。
    /// `pasteboard`・`directory`・`write` は、テスト用に差し替えられる。
    static func makeTemporaryFile(
        pasteboard: NSPasteboard = .general,
        directory: URL = FileManager.default.temporaryDirectory,
        write: (Data, URL) throws -> Void = { try $0.write(to: $1) }
    ) throws -> (fileURL: URL, tempRoot: URL) {
        let data = try readClipboard(from: pasteboard)

        let root = ClipboardScratch.newRoot(in: directory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let fileURL = root.appendingPathComponent("Clipboard.\(determineExtension(data))")
        do {
            try write(data, fileURL)
        } catch {
            // 呼び出し側は、まだ置き場を受け取っていない。ここで消さないと、次の起動まで残る。
            try? FileManager.default.removeItem(at: root)
            throw error
        }
        return (fileURL, root)
    }

    private static let pngSignature = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    private static let tiffSignatures = [Data([0x49, 0x49, 0x2A, 0x00]), Data([0x4D, 0x4D, 0x00, 0x2A])]

    /// データの中身から適切な拡張子を決める（PNG、TIFF、またはプレーンテキスト）。
    static func determineExtension(_ data: Data) -> String {
        if data.starts(with: pngSignature) { return "png" }
        if tiffSignatures.contains(where: { data.starts(with: $0) }) { return "tiff" }
        return "txt"
    }
}
