import XCTest
import AppKit
@testable import MrkDiffApp

final class ClipboardTargetTests: XCTestCase {

    private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01])
    private let tiff = Data([0x49, 0x49, 0x2A, 0x00, 0x12, 0x34])
    private var boards: [NSPasteboard] = []
    private var dirs: [URL] = []

    override func tearDown() {
        boards.forEach { $0.releaseGlobally() }
        dirs.forEach { try? FileManager.default.removeItem(at: $0) }
        boards = []
        dirs = []
        super.tearDown()
    }

    /// 本物のクリップボード（`.general`）は触らない。テストごとに、名前の違う専用のものを使う。
    private func privateBoard() -> NSPasteboard {
        let board = NSPasteboard(name: NSPasteboard.Name("mrkdiff-test-" + UUID().uuidString))
        board.clearContents()
        boards.append(board)
        return board
    }

    private func scratchDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("clip-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        return dir
    }

    private func scratchRoots(in dir: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasPrefix(ClipboardScratch.prefix) }
    }

    // MARK: - determineExtension

    func testDetermineExtension() {
        XCTAssertEqual(ClipboardAccess.determineExtension(Data("Hello, world!".utf8)), "txt")
        XCTAssertEqual(ClipboardAccess.determineExtension(png), "png")
        XCTAssertEqual(ClipboardAccess.determineExtension(tiff), "tiff")
    }

    func testDetermineExtensionBoundaries() {
        // ビッグエンディアンの TIFF（MM*）
        XCTAssertEqual(ClipboardAccess.determineExtension(Data([0x4D, 0x4D, 0x00, 0x2A, 0x01])), "tiff")
        // シグネチャちょうどの長さ
        let exactPNG = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertEqual(ClipboardAccess.determineExtension(exactPNG), "png")
        XCTAssertEqual(ClipboardAccess.determineExtension(Data([0x49, 0x49, 0x2A, 0x00])), "tiff")
        // シグネチャより短い・空は、テキスト
        XCTAssertEqual(ClipboardAccess.determineExtension(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A])), "txt")
        XCTAssertEqual(ClipboardAccess.determineExtension(Data([0x49, 0x49, 0x2A])), "txt")
        XCTAssertEqual(ClipboardAccess.determineExtension(Data()), "txt")
        // 先頭だけ PNG で、残りが違う
        let fakePNG = Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x00, 0x00, 0x00])
        XCTAssertEqual(ClipboardAccess.determineExtension(fakePNG), "txt")
    }

    // MARK: - readClipboard

    func testReadClipboardReadsText() throws {
        let board = privateBoard()
        board.setString("こんにちは", forType: .string)
        XCTAssertEqual(try ClipboardAccess.readClipboard(from: board), Data("こんにちは".utf8))
    }

    func testReadClipboardReadsPNGAndTIFFWhenThereIsNoText() throws {
        let pngBoard = privateBoard()
        pngBoard.setData(png, forType: .png)
        XCTAssertEqual(try ClipboardAccess.readClipboard(from: pngBoard), png)

        let tiffBoard = privateBoard()
        tiffBoard.setData(tiff, forType: .tiff)
        XCTAssertEqual(try ClipboardAccess.readClipboard(from: tiffBoard), tiff)
    }

    func testReadClipboardPrefersTextOverImage() throws {
        let board = privateBoard()
        board.setString("text", forType: .string)
        board.setData(png, forType: .png)
        XCTAssertEqual(try ClipboardAccess.readClipboard(from: board), Data("text".utf8))
    }

    func testReadClipboardThrowsEmptyOnlyWhenThereIsNothing() {
        XCTAssertThrowsError(try ClipboardAccess.readClipboard(from: privateBoard())) {
            XCTAssertEqual($0 as? ClipboardAccess.Failure, .empty)
        }
        let blank = privateBoard()
        blank.setString("", forType: .string)
        XCTAssertThrowsError(try ClipboardAccess.readClipboard(from: blank)) {
            XCTAssertEqual($0 as? ClipboardAccess.Failure, .empty)
        }
    }

    // MARK: - makeTemporaryFile

    func testMakeTemporaryFileWritesTextAndImageWithMatchingExtensions() throws {
        let dir = try scratchDir()
        let text = privateBoard()
        text.setString("abc", forType: .string)
        let (textURL, textRoot) = try ClipboardAccess.makeTemporaryFile(pasteboard: text, directory: dir)
        XCTAssertEqual(textURL.pathExtension, "txt")
        XCTAssertEqual(try String(contentsOf: textURL, encoding: .utf8), "abc")
        XCTAssertEqual(textURL.deletingLastPathComponent().standardizedFileURL.path, textRoot.standardizedFileURL.path)

        let image = privateBoard()
        image.setData(png, forType: .png)
        let (imageURL, _) = try ClipboardAccess.makeTemporaryFile(pasteboard: image, directory: dir)
        XCTAssertEqual(imageURL.pathExtension, "png")
        XCTAssertEqual(try Data(contentsOf: imageURL), png)
        XCTAssertEqual(scratchRoots(in: dir).count, 2)
    }

    func testMakeTemporaryFileOnEmptyClipboardThrowsEmptyAndCreatesNothing() throws {
        let dir = try scratchDir()
        XCTAssertThrowsError(try ClipboardAccess.makeTemporaryFile(pasteboard: privateBoard(), directory: dir)) {
            XCTAssertEqual($0 as? ClipboardAccess.Failure, .empty)
        }
        XCTAssertEqual(scratchRoots(in: dir), [], "空のときは、置き場を作らない")
    }

    func testMakeTemporaryFileRemovesTheRootWhenWritingFailsAndRethrowsTheOriginalError() throws {
        struct DiskFull: Error, Equatable {}
        let dir = try scratchDir()
        let board = privateBoard()
        board.setString("abc", forType: .string)
        let failingWrite: (Data, URL) throws -> Void = { _, _ in throw DiskFull() }
        XCTAssertThrowsError(
            try ClipboardAccess.makeTemporaryFile(pasteboard: board, directory: dir, write: failingWrite)
        ) {
            XCTAssertEqual($0 as? DiskFull, DiskFull(), "元のエラーのまま。「空」にすり替えない")
        }
        XCTAssertEqual(scratchRoots(in: dir), [], "書き込みに失敗したら、作りかけの置き場を残さない")
    }

    // MARK: - ClipboardScratch

    func testClipboardScratchNewRootAndRemoveAll() throws {
        let tempDir = try scratchDir()
        let root1 = ClipboardScratch.newRoot(in: tempDir)
        let root2 = ClipboardScratch.newRoot(in: tempDir)
        XCTAssertNotEqual(root1, root2)
        XCTAssertEqual(root1.deletingLastPathComponent().standardizedFileURL, tempDir.standardizedFileURL)
        let other = tempDir.appendingPathComponent("other-file.txt")

        try FileManager.default.createDirectory(at: root1, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root2, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: other)

        ClipboardScratch.removeAll(in: tempDir)

        XCTAssertFalse(FileManager.default.fileExists(atPath: root1.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root2.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    func testDiscardRemovesOnlyTheClipboardRootsOfEndpointsThatCouldNotBeOpened() throws {
        let dir = try scratchDir()
        let board = privateBoard()
        board.setString("abc", forType: .string)
        let (fileURL, root) = try ClipboardAccess.makeTemporaryFile(pasteboard: board, directory: dir)
        let local = dir.appendingPathComponent("keep.txt")
        try Data("keep".utf8).write(to: local)

        ClipboardScratch.discard([.clipboard(fileURL, tempRoot: root), .local(local), nil])

        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path), "開けなかった組のクリップボードの置き場は、消す")
        XCTAssertTrue(FileManager.default.fileExists(atPath: local.path), "手元のファイルは、触らない")
    }

    // MARK: - resolveEndpoint

    func testResolveEndpointWithClipboardKeywords() throws {
        let board = privateBoard()
        board.setString("test content for clipboard", forType: .string)

        for keyword in ["clipboard", "CLIPBOARD", "  clip  ", "--clipboard", "pb"] {
            let resolved = try PathInput.resolveEndpoint(keyword, pasteboard: board)
            guard let endpoint = resolved else { return XCTFail("nil は予期しない: \(keyword)") }
            XCTAssertTrue(endpoint.isClipboard)
            XCTAssertEqual(endpoint.display, S.clipboard)
            XCTAssertEqual(endpoint.shortName, S.clipboard)
            let fileURL = try XCTUnwrap(endpoint.localURL)
            XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "test content for clipboard")
            if let root = endpoint.clipboardTempRoot { try? FileManager.default.removeItem(at: root) }
        }
    }

    func testResolveEndpointWithEmptyClipboardThrowsEmpty() {
        XCTAssertThrowsError(try PathInput.resolveEndpoint("clipboard", pasteboard: privateBoard())) {
            XCTAssertEqual($0 as? ClipboardAccess.Failure, .empty)
        }
    }

    // MARK: - 「クリップボードと比較…」の動き

    func testCompareActionDecidesByWhatIsOpen() {
        let file = URL(fileURLWithPath: "/tmp/a.txt")
        let other = URL(fileURLWithPath: "/tmp/b.txt")
        typealias Action = ClipboardCompareAction
        // 1 つだけ開いた直後は、待ち（urlA も urlB も空）。ダイアログではなく、クリップボードと比べる
        XCTAssertEqual(Action.decide(urlA: nil, urlB: nil, pendingA: file), .completeWaiting)
        XCTAssertEqual(Action.decide(urlA: file, urlB: nil, pendingA: file), .completeWaiting, "クリップボードが左で待つときも")
        XCTAssertEqual(Action.decide(urlA: file, urlB: nil, pendingA: nil), .replaceRight)
        XCTAssertEqual(Action.decide(urlA: nil, urlB: file, pendingA: nil), .replaceLeft)
        XCTAssertEqual(Action.decide(urlA: nil, urlB: nil, pendingA: nil), .chooseFile)
        XCTAssertEqual(Action.decide(urlA: file, urlB: other, pendingA: nil), .chooseFile)
    }

    // MARK: - 起動引数

    func testCaptureModeFollowsTheArguments() {
        #if DEBUG
        XCTAssertTrue(CaptureMode.isEnabled(arguments: ["MrkDiff", "--capture"]))
        XCTAssertFalse(CaptureMode.isEnabled(arguments: ["MrkDiff", "a.txt"]))
        XCTAssertTrue(CaptureMode.autoAlignOnLaunch(arguments: ["--capture", "--capture-auto-align"]))
        XCTAssertFalse(CaptureMode.autoAlignOnLaunch(arguments: ["--capture-auto-align"]), "--capture が無ければ、位置合わせもしない")
        #else
        XCTAssertFalse(CaptureMode.isEnabled(arguments: ["--capture"]), "リリースでは、撮影用の引数は効かない")
        #endif
    }

    func testRemoteSingleLaunchArgumentHasNoLocalURL() throws {
        // 起動引数が 1 つで ssh 先のとき、`App` は手元の URL が無いので何も開かない（落ちない）。
        let endpoint = try XCTUnwrap(PathInput.parseRemote("user@host:/tmp/a.txt").map { Endpoint.remote($0) })
        XCTAssertNil(endpoint.localURL)
        XCTAssertFalse(endpoint.isClipboard)
    }
}
