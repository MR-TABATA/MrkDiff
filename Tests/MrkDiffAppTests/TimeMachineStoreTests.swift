import XCTest
@testable import MrkDiffApp

final class TimeMachineStoreTests: XCTestCase {
    var store: TimeMachineStore!

    override func setUpWithError() throws {
        // メモリ内 DB で隔離テスト
        store = try TimeMachineStore(path: ":memory:")
    }

    override func tearDownWithError() throws {
        store = nil
    }

    func testStoreAndFetchBlob() throws {
        let text = "Hello Diff Time Machine! " + String(repeating: "abc12345 ", count: 100)
        let data = text.data(using: .utf8)!

        let hash = try store.storeBlob(data, mimeType: "text/plain")
        XCTAssertFalse(hash.isEmpty)
        XCTAssertEqual(hash.count, 64) // SHA-256

        // 同じデータを再度保存しても同じハッシュ
        let hash2 = try store.storeBlob(data)
        XCTAssertEqual(hash, hash2)

        // 取得して元データと一致することを確認
        let fetched = try store.fetchBlob(hash: hash)
        XCTAssertNotNil(fetched)
        XCTAssertEqual(fetched, data)
        XCTAssertEqual(String(data: fetched!, encoding: .utf8), text)

        // 空データ (0バイト) の保存と取得テスト
        let emptyData = Data()
        let emptyHash = try store.storeBlob(emptyData)
        XCTAssertFalse(emptyHash.isEmpty)
        let fetchedEmpty = try store.fetchBlob(hash: emptyHash)
        XCTAssertNotNil(fetchedEmpty)
        XCTAssertEqual(fetchedEmpty, emptyData)
    }

    func testRecordMergeAndUndoCycle() throws {
        let fileURL = URL(fileURLWithPath: "/path/to/test.txt")
        let beforeData = "line 1\nold line\nline 3\n".data(using: .utf8)!
        let afterData = "line 1\nnew line\nline 3\n".data(using: .utf8)!

        // マージを記録
        let mergeId = try store.recordMerge(
            targetURL: fileURL,
            spotIndex: 1,
            beforeData: beforeData,
            afterData: afterData,
            marksBeforeJSON: "[{\"line\":1}]",
            marksAfterJSON: "[{\"line\":2}]",
            note: "manual edit"
        )
        XCTAssertGreaterThan(mergeId, 0)

        // 直近の Undo 可能なマージを取得
        let undoRecord = try store.lastUndoableMerge(for: fileURL)
        XCTAssertNotNil(undoRecord)
        XCTAssertEqual(undoRecord?.id, mergeId)
        XCTAssertEqual(undoRecord?.spotIndex, 1)
        XCTAssertEqual(undoRecord?.beforeData, beforeData)
        XCTAssertEqual(undoRecord?.afterData, afterData)
        XCTAssertEqual(undoRecord?.undone, false)

        // 別のファイルには Undo はない
        let otherUndo = try store.lastUndoableMerge(for: URL(fileURLWithPath: "/other/file.txt"))
        XCTAssertNil(otherUndo)

        // Undo を実行（undone = true）
        try store.setUndone(id: mergeId, undone: true)

        // Undo 対象が無くなり、Redo 対象になる
        XCTAssertNil(try store.lastUndoableMerge(for: fileURL))
        let redoRecord = try store.lastRedoableMerge(for: fileURL)
        XCTAssertNotNil(redoRecord)
        XCTAssertEqual(redoRecord?.id, mergeId)
        XCTAssertEqual(redoRecord?.undone, true)

        // Redo を実行（undone = false）
        try store.setUndone(id: mergeId, undone: false)
        XCTAssertNotNil(try store.lastUndoableMerge(for: fileURL))
        XCTAssertNil(try store.lastRedoableMerge(for: fileURL))
    }

    func testSequentialMultiMergeUndoRedo() throws {
        let fileURL = URL(fileURLWithPath: "/path/to/doc.txt")
        let v0 = "version 0\n".data(using: .utf8)!
        let v1 = "version 1\n".data(using: .utf8)!
        let v2 = "version 2\n".data(using: .utf8)!

        // 1回目のマージ (v0 -> v1)
        let id1 = try store.recordMerge(
            targetURL: fileURL,
            spotIndex: 0,
            beforeData: v0,
            afterData: v1
        )

        // 2回目のマージ (v1 -> v2)
        let id2 = try store.recordMerge(
            targetURL: fileURL,
            spotIndex: 1,
            beforeData: v1,
            afterData: v2
        )

        // 直近の Undo は 2回目 (id2)
        let u2 = try store.lastUndoableMerge(for: fileURL)
        XCTAssertEqual(u2?.id, id2)
        XCTAssertEqual(u2?.beforeData, v1)
        XCTAssertEqual(u2?.afterData, v2)

        // 2回目を Undo
        try store.setUndone(id: id2, undone: true)

        // 次の Undo は 1回目 (id1)
        let u1 = try store.lastUndoableMerge(for: fileURL)
        XCTAssertEqual(u1?.id, id1)
        XCTAssertEqual(u1?.beforeData, v0)
        XCTAssertEqual(u1?.afterData, v1)

        // 1回目を Undo
        try store.setUndone(id: id1, undone: true)

        // これ以上 Undo はない
        XCTAssertNil(try store.lastUndoableMerge(for: fileURL))

        // Redo は 1回目 (id1) からではなく、直前に Undo した 1回目 (id1) が直近
        let r1 = try store.lastRedoableMerge(for: fileURL)
        XCTAssertEqual(r1?.id, id1)

        // 1回目を Redo
        try store.setUndone(id: id1, undone: false)

        // 次の Redo は 2回目 (id2)
        let r2 = try store.lastRedoableMerge(for: fileURL)
        XCTAssertEqual(r2?.id, id2)

        // 2回目を Redo
        try store.setUndone(id: id2, undone: false)

        // Redo は完了し、Undo 可能にすべて戻る
        XCTAssertNil(try store.lastRedoableMerge(for: fileURL))
        XCTAssertEqual(try store.lastUndoableMerge(for: fileURL)?.id, id2)
    }

    func testRecordComparisonAndRecentList() throws {
        let dataA = "content of A".data(using: .utf8)!
        let dataB = "content of B".data(using: .utf8)!

        let compId = try store.recordComparison(
            sourceA: "/path/a.txt",
            sourceB: "/path/b.txt",
            dataA: dataA,
            dataB: dataB,
            diffCount: 2,
            identical: false
        )
        XCTAssertGreaterThan(compId, 0)

        let list = try store.recentComparisons(limit: 10)
        XCTAssertEqual(list.count, 1)
        let item = list[0]
        XCTAssertEqual(item.sourceA, "/path/a.txt")
        XCTAssertEqual(item.sourceB, "/path/b.txt")
        XCTAssertEqual(item.diffCount, 2)
        XCTAssertFalse(item.identical)

        // 保存されたハッシュからデータが復元できること
        XCTAssertNotNil(item.hashA)
        let recoveredA = try store.fetchBlob(hash: item.hashA!)
        XCTAssertEqual(recoveredA, dataA)
    }

    func testPurgeRemovesOrphanBlobs() throws {
        let dummyData = "dummy content".data(using: .utf8)!
        let hash = try store.storeBlob(dummyData)
        XCTAssertNotNil(try store.fetchBlob(hash: hash))

        // comparisons や merge_journal に紐づいていない孤立 blob は purge で消える
        try store.purge()
        XCTAssertNil(try store.fetchBlob(hash: hash))
    }

    func testConfigUpdateAndFileSizeLimit() throws {
        // 100 バイト上限に設定変更
        store.updateConfig(TimeMachineStore.Config(enabled: true, maxFileSize: 100))

        let smallData = "small text".data(using: .utf8)!
        let largeData = String(repeating: "Large content exceeds limit! ", count: 20).data(using: .utf8)!

        let compId = try store.recordComparison(
            sourceA: "/a.txt",
            sourceB: "/b.txt",
            dataA: smallData,
            dataB: largeData,
            diffCount: 1,
            identical: false
        )
        XCTAssertGreaterThan(compId, 0)

        let comparisons = try store.recentComparisons(limit: 1)
        XCTAssertEqual(comparisons.count, 1)
        // smallData は保存されている
        XCTAssertNotNil(comparisons[0].hashA)
        // largeData は上限超過のため hashB が nil になっている
        XCTAssertNil(comparisons[0].hashB)
    }

    func testConfigDisabledStopsRecording() throws {
        // 無効化に設定
        store.updateConfig(TimeMachineStore.Config(enabled: false))

        let data = "test data".data(using: .utf8)!
        let mergeId = try store.recordMerge(
            targetURL: URL(fileURLWithPath: "/file.txt"),
            spotIndex: 0,
            beforeData: data,
            afterData: data
        )
        XCTAssertEqual(mergeId, 0)

        let compId = try store.recordComparison(
            sourceA: "/a",
            sourceB: "/b",
            diffCount: 0,
            identical: true
        )
        XCTAssertEqual(compId, 0)
    }

    func testSnapshotsRetrieval() throws {
        let fileURL = URL(fileURLWithPath: "/work/main.swift")
        let v1 = "print(1)".data(using: .utf8)!
        let v2 = "print(2)".data(using: .utf8)!
        let v3 = "print(3)".data(using: .utf8)!

        // 比較記録
        try store.recordComparison(
            sourceA: fileURL.path,
            sourceB: "/work/other.swift",
            dataA: v1,
            dataB: v1,
            diffCount: 0,
            identical: true
        )

        // マージ記録
        try store.recordMerge(
            targetURL: fileURL,
            spotIndex: 0,
            beforeData: v1,
            afterData: v2
        )
        try store.recordMerge(
            targetURL: fileURL,
            spotIndex: 1,
            beforeData: v2,
            afterData: v3
        )

        let snapshots = store.snapshots(for: fileURL)
        // v3, v2, v1 の3つの版がユニークに取得される
        XCTAssertEqual(snapshots.count, 3)

        // 最新順にソートされていること
        XCTAssertTrue(snapshots[0].timestamp >= snapshots[1].timestamp)
        XCTAssertTrue(snapshots[1].timestamp >= snapshots[2].timestamp)

        // それぞれ blob として復元可能
        let data0 = try store.fetchBlob(hash: snapshots[0].hash)
        XCTAssertEqual(data0, v3)
        let data1 = try store.fetchBlob(hash: snapshots[1].hash)
        XCTAssertEqual(data1, v2)
        let data2 = try store.fetchBlob(hash: snapshots[2].hash)
        XCTAssertEqual(data2, v1)
    }

    func testHasUndoableAndRedoableMerge() throws {
        let fileURL = URL(fileURLWithPath: "/test/doc.txt")
        XCTAssertFalse(store.hasUndoableMerge(for: fileURL))
        XCTAssertFalse(store.hasRedoableMerge(for: fileURL))

        let id = try store.recordMerge(
            targetURL: fileURL,
            spotIndex: 0,
            beforeData: "A".data(using: .utf8)!,
            afterData: "B".data(using: .utf8)!
        )
        XCTAssertTrue(store.hasUndoableMerge(for: fileURL))
        XCTAssertFalse(store.hasRedoableMerge(for: fileURL))

        try store.setUndone(id: id, undone: true)
        XCTAssertFalse(store.hasUndoableMerge(for: fileURL))
        XCTAssertTrue(store.hasRedoableMerge(for: fileURL))
    }

    func testNewMergeDiscardsRedoBranch() throws {
        let fileURL = URL(fileURLWithPath: "/test/branch.txt")
        let v0 = "v0".data(using: .utf8)!
        let v1 = "v1".data(using: .utf8)!
        let v2 = "v2".data(using: .utf8)!
        let v3 = "v3".data(using: .utf8)!

        // v0 -> v1, v1 -> v2
        _ = try store.recordMerge(targetURL: fileURL, spotIndex: 0, beforeData: v0, afterData: v1)
        let id2 = try store.recordMerge(targetURL: fileURL, spotIndex: 1, beforeData: v1, afterData: v2)

        // Undo v2
        try store.setUndone(id: id2, undone: true)
        XCTAssertTrue(store.hasRedoableMerge(for: fileURL))

        // 新しいマージ v1 -> v3 を記録
        _ = try store.recordMerge(targetURL: fileURL, spotIndex: 1, beforeData: v1, afterData: v3)

        // 過去の Redo 枝 (id2) は破棄されていること
        XCTAssertFalse(store.hasRedoableMerge(for: fileURL))
        XCTAssertNil(try store.lastRedoableMerge(for: fileURL))
    }

    func testClearAllDeletesEverything() throws {
        let fileURL = URL(fileURLWithPath: "/test/all.txt")
        let data = "hello".data(using: .utf8)!

        _ = try store.recordComparison(
            sourceA: fileURL.path,
            sourceB: "/test/b.txt",
            dataA: data,
            diffCount: 1,
            identical: false
        )
        _ = try store.recordMerge(
            targetURL: fileURL,
            spotIndex: 0,
            beforeData: data,
            afterData: "world".data(using: .utf8)!
        )

        XCTAssertTrue(store.hasUndoableMerge(for: fileURL))
        XCTAssertEqual(try store.recentComparisons().count, 1)

        // 全履歴消去
        try store.clearAll()

        XCTAssertFalse(store.hasUndoableMerge(for: fileURL))
        XCTAssertEqual(try store.recentComparisons().count, 0)
        XCTAssertEqual(store.snapshots(for: fileURL).count, 0)
    }
}
