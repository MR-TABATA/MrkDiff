import Foundation
import SQLite3
import CryptoKit

// C のマクロ `SQLITE_TRANSIENT` と同じ名前にしている（検索しやすいように）。
// swiftlint:disable:next identifier_name
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// 差分タイムマシンの永続化ストレージ（SQLite）。
///
/// - `file_blobs`: SHA-256 による重複排除実体ストレージ（Content-Addressed Storage）。zlib 圧縮して保管。
/// - `comparisons`: 2 つの対象が比較されたセッション履歴。
/// - `merge_journal`: 行・ブロックのマージ適用履歴（再起動後も巻き戻せる永続 Undo / Redo 用）。
public final class TimeMachineStore {
    public struct Config: Equatable {
        public var enabled: Bool
        public var maxFileSize: Int64
        public var maxTotalStorage: Int64
        public var retentionDays: Int
        public var includeBinary: Bool

        public init(
            enabled: Bool = true,
            maxFileSize: Int64 = 10 * 1024 * 1024,
            maxTotalStorage: Int64 = 1024 * 1024 * 1024,
            retentionDays: Int = 30,
            includeBinary: Bool = true
        ) {
            self.enabled = enabled
            self.maxFileSize = maxFileSize
            self.maxTotalStorage = maxTotalStorage
            self.retentionDays = retentionDays
            self.includeBinary = includeBinary
        }

        public static let `default` = Config(
            enabled: true,
            maxFileSize: 10 * 1024 * 1024,      // 10 MB
            maxTotalStorage: 1024 * 1024 * 1024, // 1 GB
            retentionDays: 90,                  // 90 日 (0 で無期限)
            includeBinary: true
        )
    }

    public struct PersistedMergeRecord: Equatable {
        public let id: Int64
        public let comparisonId: Int64?
        public let appliedAt: Date
        public let targetURL: URL
        public let spotIndex: Int
        public let beforeHash: String
        public let afterHash: String
        public let beforeData: Data
        public let afterData: Data
        public let marksBeforeJSON: String
        public let marksAfterJSON: String
        public let undone: Bool
        public let userNote: String?
    }

    public struct PersistedComparison: Equatable {
        public let id: Int64
        public let comparedAt: Date
        public let sourceA: String
        public let sourceB: String
        public let hashA: String?
        public let hashB: String?
        public let diffCount: Int
        public let identical: Bool
    }

    public struct SnapshotItem: Equatable {
        public let timestamp: Date
        public let hash: String
        public let sizeBytes: Int64
        public let summary: String

        public init(timestamp: Date, hash: String, sizeBytes: Int64, summary: String) {
            self.timestamp = timestamp
            self.hash = hash
            self.sizeBytes = sizeBytes
            self.summary = summary
        }
    }

    public enum StoreError: LocalizedError {
        case openFailed(String)
        case executionFailed(String)
        case notFound
        case corruptedData

        public var errorDescription: String? {
            switch self {
            case .openFailed(let msg): return "SQLite open failed: \(msg)"
            case .executionFailed(let msg): return "SQLite error: \(msg)"
            case .notFound: return "Record not found"
            case .corruptedData: return "Corrupted data or decompression failure"
            }
        }
    }

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "com.aaedit.MrkDiff.TimeMachineStore")
    public var config: Config
    public let databasePath: String

    /// デフォルトの保存場所: ~/Library/Application Support/MrkDiff/history.db
    public static var defaultDatabaseURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("MrkDiff", isDirectory: true)
        return dir.appendingPathComponent("history.db")
    }

    public static let shared: TimeMachineStore = {
        let store = try? TimeMachineStore(path: defaultDatabaseURL.path)
        // ファイルの DB が開けなかったときの退避先（メモリ上の DB。ここが開けないのは、SQLite 自体が使えないとき＝続けられない）。
        // swiftlint:disable:next force_try
        return store ?? (try! TimeMachineStore(path: ":memory:"))
    }()

    public init(path: String, config: Config = .default) throws {
        self.config = config
        self.databasePath = path

        if path != ":memory:" {
            let dir = (path as NSString).deletingLastPathComponent
            try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        }

        var dbPointer: OpaquePointer?
        if sqlite3_open_v2(path, &dbPointer, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            let msg = dbPointer.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw StoreError.openFailed(msg)
        }
        self.db = dbPointer

        try execute("PRAGMA journal_mode = WAL;")
        try execute("PRAGMA foreign_keys = ON;")
        try createTables()
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    private func execute(_ sql: String) throws {
        guard let db else { return }
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let msg = errMsg.flatMap { String(cString: $0) } ?? "unknown"
            sqlite3_free(errMsg)
            throw StoreError.executionFailed(msg)
        }
    }

    private func createTables() throws {
        let ddl = """
        CREATE TABLE IF NOT EXISTS file_blobs (
            hash TEXT PRIMARY KEY,
            size_bytes INTEGER NOT NULL,
            compressed INTEGER NOT NULL,
            mime_type TEXT,
            data BLOB NOT NULL,
            created_at REAL NOT NULL,
            ref_count INTEGER DEFAULT 1
        );

        CREATE TABLE IF NOT EXISTS comparisons (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            compared_at REAL NOT NULL,
            source_a TEXT NOT NULL,
            source_b TEXT NOT NULL,
            hash_a TEXT REFERENCES file_blobs(hash),
            hash_b TEXT REFERENCES file_blobs(hash),
            diff_count INTEGER NOT NULL,
            identical INTEGER NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_comparisons_sources
        ON comparisons(source_a, source_b, compared_at DESC);

        CREATE TABLE IF NOT EXISTS merge_journal (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            comparison_id INTEGER REFERENCES comparisons(id) ON DELETE CASCADE,
            applied_at REAL NOT NULL,
            target_url TEXT NOT NULL,
            spot_index INTEGER NOT NULL,
            before_hash TEXT REFERENCES file_blobs(hash),
            after_hash TEXT REFERENCES file_blobs(hash),
            marks_before TEXT,
            marks_after TEXT,
            undone INTEGER DEFAULT 0,
            user_note TEXT
        );

        CREATE INDEX IF NOT EXISTS idx_merge_journal_url
        ON merge_journal(target_url, applied_at DESC);
        """
        try execute(ddl)
    }

    // MARK: - SHA-256 & Blob Storage (CAS)

    /// データを SHA-256 ハッシュで保存する。すでに存在すれば ref_count を増やす。
    @discardableResult
    public func storeBlob(_ data: Data, mimeType: String? = nil) throws -> String {
        return try queue.sync {
            try _storeBlob(data, mimeType: mimeType)
        }
    }

    private func _storeBlob(_ data: Data, mimeType: String? = nil) throws -> String {
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()

        // 既存チェック
        var checkStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT ref_count FROM file_blobs WHERE hash = ?;", -1, &checkStmt, nil) == SQLITE_OK {
            sqlite3_bind_text(checkStmt, 1, hash, -1, SQLITE_TRANSIENT)
            if sqlite3_step(checkStmt) == SQLITE_ROW {
                sqlite3_finalize(checkStmt)
                // ref_count インクリメント
                var updateStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "UPDATE file_blobs SET ref_count = ref_count + 1 WHERE hash = ?;", -1, &updateStmt, nil) == SQLITE_OK {
                    sqlite3_bind_text(updateStmt, 1, hash, -1, SQLITE_TRANSIENT)
                    sqlite3_step(updateStmt)
                    sqlite3_finalize(updateStmt)
                }
                return hash
            }
            sqlite3_finalize(checkStmt)
        }

        // zlib 圧縮を試みる
        var blobData = data
        var compressed = 0
        if let compressedData = try? (data as NSData).compressed(using: .zlib) as Data,
           compressedData.count < data.count {
            blobData = compressedData
            compressed = 1
        }

        var insertStmt: OpaquePointer?
        let sql = "INSERT INTO file_blobs (hash, size_bytes, compressed, mime_type, data, created_at, ref_count) VALUES (?, ?, ?, ?, ?, ?, 1);"
        guard sqlite3_prepare_v2(db, sql, -1, &insertStmt, nil) == SQLITE_OK else {
            throw StoreError.executionFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(insertStmt) }

        sqlite3_bind_text(insertStmt, 1, hash, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(insertStmt, 2, Int64(data.count))
        sqlite3_bind_int(insertStmt, 3, Int32(compressed))
        if let mimeType {
            sqlite3_bind_text(insertStmt, 4, mimeType, -1, SQLITE_TRANSIENT)
        } else {
            sqlite3_bind_null(insertStmt, 4)
        }
        if blobData.isEmpty {
            sqlite3_bind_zeroblob(insertStmt, 5, 0)
        } else {
            _ = blobData.withUnsafeBytes { ptr in
                sqlite3_bind_blob(insertStmt, 5, ptr.baseAddress, Int32(ptr.count), SQLITE_TRANSIENT)
            }
        }
        sqlite3_bind_double(insertStmt, 6, Date().timeIntervalSince1970)

        guard sqlite3_step(insertStmt) == SQLITE_DONE else {
            throw StoreError.executionFailed(String(cString: sqlite3_errmsg(db)))
        }
        return hash
    }

    /// ハッシュを指定してファイル実体を取得する（圧縮されていれば解凍する）。
    public func fetchBlob(hash: String) throws -> Data? {
        return try queue.sync {
            try _fetchBlob(hash: hash)
        }
    }

    private func _fetchBlob(hash: String) throws -> Data? {
        var stmt: OpaquePointer?
        let sql = "SELECT compressed, data FROM file_blobs WHERE hash = ?;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw StoreError.executionFailed(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }

        sqlite3_bind_text(stmt, 1, hash, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

        let compressed = sqlite3_column_int(stmt, 0) == 1
        guard let blobPtr = sqlite3_column_blob(stmt, 1) else { return Data() }
        let blobBytes = sqlite3_column_bytes(stmt, 1)
        let rawData = Data(bytes: blobPtr, count: Int(blobBytes))

        if compressed {
            guard let decompressed = try? (rawData as NSData).decompressed(using: .zlib) as Data else {
                throw StoreError.corruptedData
            }
            return decompressed
        }
        return rawData
    }

    // MARK: - Merge Journal (Persistent Undo / Redo)

    /// マージの適用を記録する。
    @discardableResult
    public func recordMerge(
        comparisonId: Int64? = nil,
        targetURL: URL,
        spotIndex: Int,
        beforeData: Data,
        afterData: Data,
        marksBeforeJSON: String = "[]",
        marksAfterJSON: String = "[]",
        note: String? = nil
    ) throws -> Int64 {
        guard config.enabled else { return 0 }

        return try queue.sync {
            // 新しく適用したら、その対象の放棄された Redo 枝（undone = 1）は破棄する
            var delStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM merge_journal WHERE target_url = ? AND undone = 1;", -1, &delStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(delStmt, 1, targetURL.path, -1, SQLITE_TRANSIENT)
                sqlite3_step(delStmt)
                sqlite3_finalize(delStmt)
            }

            let beforeHash = try _storeBlob(beforeData)
            let afterHash = try _storeBlob(afterData)

            var stmt: OpaquePointer?
            let sql = """
            INSERT INTO merge_journal
                (comparison_id, applied_at, target_url, spot_index, before_hash, after_hash, marks_before, marks_after, undone, user_note)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?);
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw StoreError.executionFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }

            if let comparisonId {
                sqlite3_bind_int64(stmt, 1, comparisonId)
            } else {
                sqlite3_bind_null(stmt, 1)
            }
            sqlite3_bind_double(stmt, 2, Date().timeIntervalSince1970)
            sqlite3_bind_text(stmt, 3, targetURL.path, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int(stmt, 4, Int32(spotIndex))
            sqlite3_bind_text(stmt, 5, beforeHash, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 6, afterHash, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 7, marksBeforeJSON, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 8, marksAfterJSON, -1, SQLITE_TRANSIENT)
            if let note {
                sqlite3_bind_text(stmt, 9, note, -1, SQLITE_TRANSIENT)
            } else {
                sqlite3_bind_null(stmt, 9)
            }

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw StoreError.executionFailed(String(cString: sqlite3_errmsg(db)))
            }
            return sqlite3_last_insert_rowid(db)
        }
    }

    /// 履歴の一覧用：このファイルへの適用の記録（新しい順）。中身（ブロブ）は読まない。
    public struct MergeEntry: Equatable {
        public let id: Int64
        public let appliedAt: Date
        public let spotIndex: Int
        public let beforeHash: String
        public let afterHash: String
        public let undone: Bool
    }

    public func mergeEntries(for targetURL: URL) -> [MergeEntry] {
        queue.sync {
            var stmt: OpaquePointer?
            let sql = """
            SELECT id, applied_at, spot_index, before_hash, after_hash, undone
            FROM merge_journal WHERE target_url = ? ORDER BY applied_at DESC, id DESC;
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, targetURL.path, -1, SQLITE_TRANSIENT)
            var out: [MergeEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let b = sqlite3_column_text(stmt, 3), let a = sqlite3_column_text(stmt, 4) else { continue }
                out.append(MergeEntry(id: sqlite3_column_int64(stmt, 0),
                                      appliedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                                      spotIndex: Int(sqlite3_column_int(stmt, 2)),
                                      beforeHash: String(cString: b), afterHash: String(cString: a),
                                      undone: sqlite3_column_int(stmt, 5) == 1))
            }
            return out
        }
    }

    /// 対象 URL の放棄された Redo 枝（undone = 1）を破棄する。
    public func discardRedo(for targetURL: URL) {
        queue.sync {
            var delStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "DELETE FROM merge_journal WHERE target_url = ? AND undone = 1;", -1, &delStmt, nil) == SQLITE_OK {
                sqlite3_bind_text(delStmt, 1, targetURL.path, -1, SQLITE_TRANSIENT)
                sqlite3_step(delStmt)
                sqlite3_finalize(delStmt)
            }
        }
    }

    /// 直近の Undo 可能なマージ記録を取得する。
    public func lastUndoableMerge(for targetURL: URL) throws -> PersistedMergeRecord? {
        return try queue.sync {
            var stmt: OpaquePointer?
            let sql = """
            SELECT id, comparison_id, applied_at, target_url, spot_index, before_hash, after_hash, marks_before, marks_after, undone, user_note
            FROM merge_journal
            WHERE target_url = ? AND undone = 0
            ORDER BY applied_at DESC, id DESC
            LIMIT 1;
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw StoreError.executionFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, targetURL.path, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

            return try parseMergeRecord(stmt)
        }
    }

    /// 直近の Redo 可能なマージ記録を取得する。
    public func lastRedoableMerge(for targetURL: URL) throws -> PersistedMergeRecord? {
        return try queue.sync {
            var stmt: OpaquePointer?
            let sql = """
            SELECT id, comparison_id, applied_at, target_url, spot_index, before_hash, after_hash, marks_before, marks_after, undone, user_note
            FROM merge_journal
            WHERE target_url = ? AND undone = 1
            ORDER BY applied_at ASC, id ASC
            LIMIT 1;
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw StoreError.executionFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, targetURL.path, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

            return try parseMergeRecord(stmt)
        }
    }

    /// 対象 URL に Undo 可能な記録があるかを軽量に判定する（blob 解凍を行わない）。
    public func hasUndoableMerge(for targetURL: URL) -> Bool {
        return hasMerge(for: targetURL, undone: 0)
    }

    /// 対象 URL に Redo 可能な記録があるかを軽量に判定する（blob 解凍を行わない）。
    public func hasRedoableMerge(for targetURL: URL) -> Bool {
        return hasMerge(for: targetURL, undone: 1)
    }

    private func hasMerge(for targetURL: URL, undone: Int32) -> Bool {
        return queue.sync {
            var stmt: OpaquePointer?
            let sql = "SELECT 1 FROM merge_journal WHERE target_url = ? AND undone = ? LIMIT 1;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, targetURL.path, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int(stmt, 2, undone)
            return sqlite3_step(stmt) == SQLITE_ROW
        }
    }

    /// マージレコードの undone 状態を更新する。
    public func setUndone(id: Int64, undone: Bool) throws {
        try queue.sync {
            var stmt: OpaquePointer?
            let sql = "UPDATE merge_journal SET undone = ? WHERE id = ?;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw StoreError.executionFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int(stmt, 1, undone ? 1 : 0)
            sqlite3_bind_int64(stmt, 2, id)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw StoreError.executionFailed(String(cString: sqlite3_errmsg(db)))
            }
        }
    }

    private func parseMergeRecord(_ stmt: OpaquePointer?) throws -> PersistedMergeRecord {
        guard let stmt else { throw StoreError.notFound }
        let id = sqlite3_column_int64(stmt, 0)
        let comparisonId = sqlite3_column_type(stmt, 1) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, 1)
        let appliedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2))
        let targetPath = String(cString: sqlite3_column_text(stmt, 3))
        let spotIndex = Int(sqlite3_column_int(stmt, 4))
        let beforeHash = String(cString: sqlite3_column_text(stmt, 5))
        let afterHash = String(cString: sqlite3_column_text(stmt, 6))
        let marksBefore = sqlite3_column_text(stmt, 7).flatMap { String(cString: $0) } ?? "[]"
        let marksAfter = sqlite3_column_text(stmt, 8).flatMap { String(cString: $0) } ?? "[]"
        let undone = sqlite3_column_int(stmt, 9) == 1
        let userNote = sqlite3_column_text(stmt, 10).flatMap { String(cString: $0) }

        guard let beforeData = try _fetchBlob(hash: beforeHash),
              let afterData = try _fetchBlob(hash: afterHash) else {
            throw StoreError.notFound
        }

        return PersistedMergeRecord(
            id: id,
            comparisonId: comparisonId,
            appliedAt: appliedAt,
            targetURL: URL(fileURLWithPath: targetPath),
            spotIndex: spotIndex,
            beforeHash: beforeHash,
            afterHash: afterHash,
            beforeData: beforeData,
            afterData: afterData,
            marksBeforeJSON: marksBefore,
            marksAfterJSON: marksAfter,
            undone: undone,
            userNote: userNote
        )
    }

    // MARK: - Comparisons (Sessions)

    /// 比較イベントを記録する。
    @discardableResult
    public func recordComparison(
        sourceA: String,
        sourceB: String,
        dataA: Data? = nil,
        dataB: Data? = nil,
        diffCount: Int,
        identical: Bool
    ) throws -> Int64 {
        guard config.enabled else { return 0 }

        return try queue.sync {
            var hashA: String?
            var hashB: String?

            if let dataA, Int64(dataA.count) <= config.maxFileSize {
                hashA = try? _storeBlob(dataA)
            }
            if let dataB, Int64(dataB.count) <= config.maxFileSize {
                hashB = try? _storeBlob(dataB)
            }

            var stmt: OpaquePointer?
            let sql = """
            INSERT INTO comparisons (compared_at, source_a, source_b, hash_a, hash_b, diff_count, identical)
            VALUES (?, ?, ?, ?, ?, ?, ?);
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw StoreError.executionFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
            sqlite3_bind_text(stmt, 2, sourceA, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 3, sourceB, -1, SQLITE_TRANSIENT)
            if let hashA { sqlite3_bind_text(stmt, 4, hashA, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 4) }
            if let hashB { sqlite3_bind_text(stmt, 5, hashB, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 5) }
            sqlite3_bind_int(stmt, 6, Int32(diffCount))
            sqlite3_bind_int(stmt, 7, identical ? 1 : 0)

            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw StoreError.executionFailed(String(cString: sqlite3_errmsg(db)))
            }
            return sqlite3_last_insert_rowid(db)
        }
    }

    /// 直近の比較履歴一覧を取得する。
    public func recentComparisons(limit: Int = 20) throws -> [PersistedComparison] {
        return try queue.sync {
            var stmt: OpaquePointer?
            let sql = """
            SELECT id, compared_at, source_a, source_b, hash_a, hash_b, diff_count, identical
            FROM comparisons
            ORDER BY compared_at DESC
            LIMIT ?;
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw StoreError.executionFailed(String(cString: sqlite3_errmsg(db)))
            }
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_int(stmt, 1, Int32(limit))

            var results: [PersistedComparison] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = sqlite3_column_int64(stmt, 0)
                let comparedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1))
                let sourceA = String(cString: sqlite3_column_text(stmt, 2))
                let sourceB = String(cString: sqlite3_column_text(stmt, 3))
                let hashA = sqlite3_column_text(stmt, 4).flatMap { String(cString: $0) }
                let hashB = sqlite3_column_text(stmt, 5).flatMap { String(cString: $0) }
                let diffCount = Int(sqlite3_column_int(stmt, 6))
                let identical = sqlite3_column_int(stmt, 7) == 1

                results.append(PersistedComparison(
                    id: id,
                    comparedAt: comparedAt,
                    sourceA: sourceA,
                    sourceB: sourceB,
                    hashA: hashA,
                    hashB: hashB,
                    diffCount: diffCount,
                    identical: identical
                ))
            }
            return results
        }
    }

    /// 指定されたファイル URL に関連する過去のスナップショット一覧を取得する（最新順・内容重複は集約）。
    public func snapshots(for targetURL: URL) -> [SnapshotItem] {
        return queue.sync {
            var items: [SnapshotItem] = []
            let path = targetURL.path

            // 1. merge_journal から時系列昇順（ASC）で取得
            let mergeSql = """
            SELECT m.applied_at, m.before_hash, b1.size_bytes, m.spot_index, m.after_hash, b2.size_bytes
            FROM merge_journal m
            LEFT JOIN file_blobs b1 ON m.before_hash = b1.hash
            LEFT JOIN file_blobs b2 ON m.after_hash = b2.hash
            WHERE m.target_url = ?
            ORDER BY m.applied_at ASC;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, mergeSql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, path, -1, SQLITE_TRANSIENT)
                var mergeStep = 1
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let appliedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))

                    if let bHash = sqlite3_column_text(stmt, 1) {
                        let hashStr = String(cString: bHash)
                        let size = sqlite3_column_int64(stmt, 2)
                        items.append(SnapshotItem(
                            timestamp: appliedAt,
                            hash: hashStr,
                            sizeBytes: size,
                            summary: S.t("マージ前 (初期状態)", "Before merge (initial)")
                        ))
                    }
                    if let aHash = sqlite3_column_text(stmt, 4) {
                        let hashStr = String(cString: aHash)
                        let size = sqlite3_column_int64(stmt, 5)
                        items.append(SnapshotItem(
                            timestamp: appliedAt.addingTimeInterval(0.001),
                            hash: hashStr,
                            sizeBytes: size,
                            summary: S.t("マージ適用 #\(mergeStep)", "After merge #\(mergeStep)")
                        ))
                    }
                    mergeStep += 1
                }
                sqlite3_finalize(stmt)
            }

            // 2. comparisons から取得
            let compSql = """
            SELECT c.compared_at, c.hash_a, b1.size_bytes, c.hash_b, b2.size_bytes, c.source_a, c.source_b
            FROM comparisons c
            LEFT JOIN file_blobs b1 ON c.hash_a = b1.hash
            LEFT JOIN file_blobs b2 ON c.hash_b = b2.hash
            WHERE c.source_a = ? OR c.source_b = ?
            ORDER BY c.compared_at DESC;
            """
            if sqlite3_prepare_v2(db, compSql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt, 1, path, -1, SQLITE_TRANSIENT)
                sqlite3_bind_text(stmt, 2, path, -1, SQLITE_TRANSIENT)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let comparedAt = Date(timeIntervalSince1970: sqlite3_column_double(stmt, 0))
                    let sourceA = String(cString: sqlite3_column_text(stmt, 5))
                    let isA = sourceA == path

                    let hashCol = isA ? 1 : 3
                    let sizeCol = isA ? 2 : 4
                    if let h = sqlite3_column_text(stmt, Int32(hashCol)) {
                        let hashStr = String(cString: h)
                        let size = sqlite3_column_int64(stmt, Int32(sizeCol))
                        items.append(SnapshotItem(
                            timestamp: comparedAt,
                            hash: hashStr,
                            sizeBytes: size,
                            summary: S.t("比較実行時", "Comparison session")
                        ))
                    }
                }
                sqlite3_finalize(stmt)
            }

            // 3. 時系列昇順（ASC）で集約し、各状態が生まれた瞬間（初期状態、または各マージ適用後）のラベルを残す
            items.sort { $0.timestamp < $1.timestamp }

            var uniqueAsc: [SnapshotItem] = []
            var seenHashes = Set<String>()
            for item in items where !seenHashes.contains(item.hash) {
                seenHashes.insert(item.hash)
                uniqueAsc.append(item)
            }

            // 返却は仕様通り最新順（DESC）にする
            return uniqueAsc.reversed()
        }
    }

    // MARK: - Auto-Purge & Maintenance

    /// 設定を動的に更新する。
    public func updateConfig(_ newConfig: Config) {
        queue.sync {
            self.config = newConfig
        }
    }

    /// データベースファイル（本体および WAL ファイル）のディスク使用量（バイト）。
    public func databaseSizeBytes() -> Int64 {
        guard databasePath != ":memory:" else { return 0 }
        let attrs = try? FileManager.default.attributesOfItem(atPath: databasePath)
        let mainSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        let walAttrs = try? FileManager.default.attributesOfItem(atPath: databasePath + "-wal")
        let walSize = (walAttrs?[.size] as? NSNumber)?.int64Value ?? 0
        return mainSize + walSize
    }

    /// 期限切れレコードと容量上限を超えたレコードをパージする。
    public func purge() throws {
        try queue.sync {
            // 1. 日数によるパージ
            if config.retentionDays > 0 {
                let cutoff = Date().addingTimeInterval(-Double(config.retentionDays) * 86400).timeIntervalSince1970
                var stmtComp: OpaquePointer?
                if sqlite3_prepare_v2(db, "DELETE FROM comparisons WHERE compared_at < ?;", -1, &stmtComp, nil) == SQLITE_OK {
                    sqlite3_bind_double(stmtComp, 1, cutoff)
                    sqlite3_step(stmtComp)
                    sqlite3_finalize(stmtComp)
                }
                var stmtMerge: OpaquePointer?
                if sqlite3_prepare_v2(db, "DELETE FROM merge_journal WHERE applied_at < ?;", -1, &stmtMerge, nil) == SQLITE_OK {
                    sqlite3_bind_double(stmtMerge, 1, cutoff)
                    sqlite3_step(stmtMerge)
                    sqlite3_finalize(stmtMerge)
                }
            }

            // 2. 容量上限（maxTotalStorage）によるパージ
            if config.maxTotalStorage > 0 {
                let currentSize = databaseSizeBytes()
                if currentSize > config.maxTotalStorage {
                    // 古い比較履歴から順次削除
                    try execute("DELETE FROM comparisons WHERE id IN (SELECT id FROM comparisons ORDER BY compared_at ASC LIMIT 100);")
                    try execute("DELETE FROM merge_journal WHERE id IN (SELECT id FROM merge_journal ORDER BY applied_at ASC LIMIT 100);")
                }
            }

            // 3. 参照されなくなった孤立 blob の整理
            let cleanOrphanSql = """
            DELETE FROM file_blobs
            WHERE hash NOT IN (SELECT hash_a FROM comparisons WHERE hash_a IS NOT NULL)
              AND hash NOT IN (SELECT hash_b FROM comparisons WHERE hash_b IS NOT NULL)
              AND hash NOT IN (SELECT before_hash FROM merge_journal WHERE before_hash IS NOT NULL)
              AND hash NOT IN (SELECT after_hash FROM merge_journal WHERE after_hash IS NOT NULL);
            """
            try execute(cleanOrphanSql)

            // 4. 領域回収 (WAL truncate & VACUUM)
            try execute("PRAGMA wal_checkpoint(TRUNCATE);")
            try execute("VACUUM;")
        }
    }

    /// すべての比較履歴・マージ記録・保存されたファイル実体を完全に消去し、DB領域を回収する。
    public func clearAll() throws {
        try queue.sync {
            try execute("DELETE FROM merge_journal;")
            try execute("DELETE FROM comparisons;")
            try execute("DELETE FROM file_blobs;")
            try execute("PRAGMA wal_checkpoint(TRUNCATE);")
            try execute("VACUUM;")
        }
    }
}
