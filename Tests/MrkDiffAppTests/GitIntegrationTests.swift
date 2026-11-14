import XCTest
@testable import MrkDiffApp

final class GitIntegrationTests: XCTestCase {

    // MARK: - GitConfigTool（純関数の部分）

    func testCommandStringQuotesThePath() {
        XCTAssertEqual(
            GitConfigTool.commandString(executablePath: "/Applications/My Tools/MrkDiff.app/Contents/MacOS/MrkDiff"),
            "\"/Applications/My Tools/MrkDiff.app/Contents/MacOS/MrkDiff\" \"$LOCAL\" \"$REMOTE\""
        )
    }

    // MARK: - GitClientDetector

    func testDetectsOnlyAppsThatExist() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Tower.app"), withIntermediateDirectories: true)

        XCTAssertTrue(GitClientDetector.isInstalled(.tower, applicationsDirectory: dir.path))
        XCTAssertFalse(GitClientDetector.isInstalled(.fork, applicationsDirectory: dir.path))
    }

    func testCommandLineDetectedByGitBinaryOnRealMachine() throws {
        // 開発機には大抵 Xcode Command Line Tools か Homebrew の git がある前提のスモークテスト。
        // 無い環境では意味の無い失敗になるので、両方無いときはスキップする。
        guard GitClientDetector.gitCandidatePaths.contains(where: { FileManager.default.fileExists(atPath: $0) }) else {
            throw XCTSkip("この環境に git が見つからない")
        }
        XCTAssertTrue(GitClientDetector.isInstalled(.commandLine))
    }

    // MARK: - TowerCompareTools（マージの純関数）

    func testMergingAppendsWhenNoExistingEntry() {
        let ours = TowerCompareTools.ourEntry(applicationIdentifier: "com.mr-tabata.MrkDiffHex")
        let result = TowerCompareTools.merging(ours, into: [])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0]["Identifier"] as? String, "mrkdiff")
    }

    func testMergingReplacesOnlyOurOwnEntryAndKeepsOthersUntouched() {
        let other: [String: Any] = [
            "ApplicationIdentifier": "com.madebysofa.Kaleidoscope",
            "ApplicationName": "Kaleidoscope",
            "DisplayName": "Kaleidoscope",
            "LaunchScript": "ksdiff.sh",
            "Identifier": "kaleidoscope",
            "SupportsMergeTool": true,
            "SupportsDiffChangeset": true,
        ]
        let staleOurs: [String: Any] = [
            "ApplicationIdentifier": "com.mr-tabata.MrkDiffHex",
            "ApplicationName": "old name",
            "DisplayName": "old name",
            "LaunchScript": "mrkdiff-diff.sh",
            "Identifier": "mrkdiff",
            "SupportsMergeTool": false,
            "SupportsDiffChangeset": false,
        ]
        let ours = TowerCompareTools.ourEntry(applicationIdentifier: "com.mr-tabata.MrkDiffHex")
        let result = TowerCompareTools.merging(ours, into: [other, staleOurs])

        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result[0]["Identifier"] as? String, "kaleidoscope", "他のツールの並び・中身は触らない")
        XCTAssertEqual(result[0]["SupportsMergeTool"] as? Bool, true)
        XCTAssertEqual(result[1]["DisplayName"] as? String, "MrkDiff", "自分のエントリはその場で更新される")
    }

    func testEncodeDecodeRoundTrip() throws {
        let ours = TowerCompareTools.ourEntry(applicationIdentifier: "com.mr-tabata.MrkDiffHex")
        let data = try TowerCompareTools.encode([ours])
        let decoded = try TowerCompareTools.decode(data)
        XCTAssertEqual(decoded.count, 1)
        XCTAssertEqual(decoded[0]["Identifier"] as? String, "mrkdiff")
        XCTAssertEqual(decoded[0]["SupportsMergeTool"] as? Bool, false)
    }

    func testDecodeThrowsWhenTopLevelIsNotAnArray() {
        let data = try! PropertyListSerialization.data(fromPropertyList: ["not": "an array"], format: .xml, options: 0)
        XCTAssertThrowsError(try TowerCompareTools.decode(data))
    }

    // MARK: - TowerRegistrar（実ファイルへの読み書き。一時ディレクトリだけを触る）

    func testRegisterCreatesPlistAndExecutableScript() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let registrar = TowerRegistrar(
            compareToolsDirectory: dir,
            executablePath: "/Applications/My Tools/MrkDiff.app/Contents/MacOS/MrkDiff",
            bundleIdentifier: "com.mr-tabata.MrkDiffHex"
        )
        XCTAssertFalse(registrar.isRegistered)

        try registrar.register()

        XCTAssertTrue(registrar.isRegistered)
        let scriptPath = dir.appendingPathComponent("mrkdiff-diff.sh").path
        XCTAssertTrue(FileManager.default.fileExists(atPath: scriptPath))
        let perms = try FileManager.default.attributesOfItem(atPath: scriptPath)[.posixPermissions] as? Int
        XCTAssertEqual(perms.map { $0 & 0o111 }, 0o111, "実行ビットが立っている")
    }

    func testRegisterPreservesEntriesItDoesNotOwn() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let other: [String: Any] = [
            "ApplicationIdentifier": "com.madebysofa.Kaleidoscope",
            "ApplicationName": "Kaleidoscope",
            "DisplayName": "Kaleidoscope",
            "LaunchScript": "ksdiff.sh",
            "Identifier": "kaleidoscope",
            "SupportsMergeTool": true,
            "SupportsDiffChangeset": true,
        ]
        let existingData = try TowerCompareTools.encode([other])
        try existingData.write(to: dir.appendingPathComponent("CompareTools.plist"))

        let registrar = TowerRegistrar(
            compareToolsDirectory: dir,
            executablePath: "/Applications/My Tools/MrkDiff.app/Contents/MacOS/MrkDiff",
            bundleIdentifier: "com.mr-tabata.MrkDiffHex"
        )
        try registrar.register()

        let entries = try TowerCompareTools.decode(FileManager.default.contents(atPath: dir.appendingPathComponent("CompareTools.plist").path)!)
        XCTAssertEqual(entries.count, 2)
        XCTAssertTrue(entries.contains { $0["Identifier"] as? String == "kaleidoscope" })
        XCTAssertTrue(entries.contains { $0["Identifier"] as? String == "mrkdiff" })
    }

    func testRegisterThrowsOnCorruptExistingPlistInsteadOfOverwriting() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not a plist".utf8).write(to: dir.appendingPathComponent("CompareTools.plist"))

        let registrar = TowerRegistrar(
            compareToolsDirectory: dir,
            executablePath: "/Applications/My Tools/MrkDiff.app/Contents/MacOS/MrkDiff",
            bundleIdentifier: "com.mr-tabata.MrkDiffHex"
        )
        XCTAssertThrowsError(try registrar.register())
    }

    // MARK: - helpers

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
