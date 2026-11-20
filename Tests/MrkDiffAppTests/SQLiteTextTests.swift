import XCTest
@testable import MrkDiffApp

/// SQLite のファイルは、**スキーマだけ**を比べる。行のデータ（個人情報などが入りうる）は、読まず、文章に出さない。
final class SQLiteTextTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("mrkdiff-sqlite-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    /// `sqlite3` コマンドで、架空のデータベースを作る。
    private func makeDB(_ name: String, _ sql: String) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        p.arguments = [url.path, sql]
        let err = Pipe(); p.standardError = err
        try p.run(); p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "sqlite3 が失敗した")
        return url
    }

    private func compare(_ a: URL, _ b: URL) throws -> SQLiteText.Result {
        guard case .schema(let r) = SQLiteText.decide(a, b) else { throw XCTSkip("スキーマの比較にならなかった") }
        return r
    }

    // MARK: 入口の振り分け（decide）

    func testBothSQLiteGoToTheSchemaPath() throws {
        let a = try makeDB("a.db", "CREATE TABLE t (id INTEGER);")
        let b = try makeDB("b.db", "CREATE TABLE t (id INTEGER, v TEXT);")
        guard case .schema(let r) = SQLiteText.decide(a, b) else { return XCTFail("両方 SQLite は、スキーマの経路") }
        XCTAssertGreaterThanOrEqual(r.changed, 1)
    }

    func testOneSidedFoldersAndNonSQLiteStayOnTheOrdinaryPath() throws {
        let db = try makeDB("a.db", "CREATE TABLE t (id INTEGER);")
        let text = dir.appendingPathComponent("note.txt"); try Data("hello".utf8).write(to: text)
        guard case .ordinary = SQLiteText.decide(db, text) else { return XCTFail("片方だけ SQLite は、ふつうの経路（16 進）") }
        guard case .ordinary = SQLiteText.decide(text, db) else { return XCTFail() }
        guard case .ordinary = SQLiteText.decide(text, text) else { return XCTFail() }
        let sub = dir.appendingPathComponent("folder"); try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        guard case .ordinary = SQLiteText.decide(sub, sub) else { return XCTFail("フォルダは、SQLite 扱いにしない") }
        guard case .ordinary = SQLiteText.decide(db, sub) else { return XCTFail() }
    }

    func testAnUnreadableHeadFallsBackToTheOrdinaryPathWhichReportsTheFailure() throws {
        let db = try makeDB("a.db", "CREATE TABLE t (id INTEGER);")
        let missing = dir.appendingPathComponent("missing.db")
        XCTAssertNil(SQLiteText.head(of: missing), "読めない先頭は、nil（空のデータにすり替えない）")
        guard case .ordinary = SQLiteText.decide(db, missing) else { return XCTFail("読めないときは、ふつうの経路。そちらの読み込みが、失敗の理由を言う") }
    }

    func testACorruptSQLiteFallsBackToHexWithAReason() throws {
        let bad = dir.appendingPathComponent("bad.db")
        try (Data("SQLite format 3\0".utf8) + Data(repeating: 0xFF, count: 200)).write(to: bad)
        let good = try makeDB("good.db", "CREATE TABLE t (id INTEGER);")
        guard case .unreadable(let reason) = SQLiteText.decide(bad, good) else { return XCTFail("壊れた DB は、unreadable") }
        XCTAssertFalse(reason.isEmpty, "理由を言う")
        XCTAssertFalse(reason.contains("FAKE"), "理由に、中身を入れない")
        // 画面に出る 1 文は、同じ言葉を繰り返さない（「SQLite のスキーマを読め…」が入れ子で 2 回出ていた）
        let line = S.sqliteFellBack(reason)
        XCTAssertEqual(line.components(separatedBy: "SQLite").count - 1, 1, "「SQLite」は 1 回だけ: \(line)")
        XCTAssertTrue(line.contains("file is not a database"), "核の理由は、そのまま出る: \(line)")
    }

    // MARK: 出力

    func testSchemaDifferencesAreShownAndRowDataNever() throws {
        let a = try makeDB("a.db", """
            CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL, email TEXT);
            INSERT INTO users VALUES (1, 'FAKE-ROW-NAME-A', 'FAKE-ROW-EMAIL-A@example.invalid');
            CREATE TABLE legacy (x INTEGER);
            """)
        let b = try makeDB("b.db", """
            CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL, email TEXT, phone TEXT);
            INSERT INTO users VALUES (1, 'FAKE-ROW-NAME-B', 'FAKE-ROW-EMAIL-B@example.invalid', 'FAKE-ROW-PHONE-B');
            CREATE TABLE orders (id INTEGER PRIMARY KEY, total REAL);
            CREATE INDEX idx_users_email ON users(email);
            """)
        let r = try compare(a, b)
        let all = r.left + "\n" + r.right
        XCTAssertFalse(all.contains("FAKE-ROW"), "行のデータが、文章に出た")
        XCTAssertTrue(all.contains("phone"), "足された列は出る")
        XCTAssertTrue(r.right.contains("orders") && r.left.contains("legacy"), "足されたテーブルは右、消えたテーブルは左")
        XCTAssertTrue(all.contains("idx_users_email"), "索引の追加は出る")
        XCTAssertGreaterThanOrEqual(r.changed, 4)
        XCTAssertTrue(r.left.contains(S.sqliteRowsNotCompared) && r.right.contains(S.sqliteRowsNotCompared),
                      "最後に、必ず、行は比べていないと言う")
    }

    func testViewsTriggersAndColumnTypeChangesAreAllShownAndCounted() throws {
        let a = try makeDB("a.db", """
            CREATE TABLE t (id INTEGER PRIMARY KEY, price TEXT);
            CREATE TABLE log (msg TEXT);
            CREATE VIEW v_old AS SELECT id FROM t;
            CREATE TRIGGER trg_old AFTER INSERT ON t BEGIN INSERT INTO log VALUES ('x'); END;
            """)
        let b = try makeDB("b.db", """
            CREATE TABLE t (id INTEGER PRIMARY KEY, price INTEGER);
            CREATE TABLE log (msg TEXT);
            CREATE VIEW v_new AS SELECT id FROM t;
            CREATE TRIGGER trg_new AFTER INSERT ON t BEGIN INSERT INTO log VALUES ('y'); END;
            """)
        let r = try compare(a, b)
        let all = r.left + "\n" + r.right
        XCTAssertTrue(r.left.contains("v_old") && r.right.contains("v_new"), "ビューの削除（左）と追加（右）")
        XCTAssertTrue(r.left.contains("trg_old") && r.right.contains("trg_new"), "トリガの削除（左）と追加（右）")
        XCTAssertTrue(all.contains("price"), "列の型の変更")
        XCTAssertTrue(r.right.contains("TEXT → INTEGER") || r.right.contains("INTEGER"), "新しい型が右に出る")
        XCTAssertEqual(r.changed, 5, "変更されたテーブル 1・ビュー 2（削除と追加）・トリガ 2（削除と追加）")
    }

    func testAChangedViewAndTriggerAreMarkedOnBothSides() throws {
        let a = try makeDB("a.db", """
            CREATE TABLE t (id INTEGER); CREATE TABLE log (m TEXT);
            CREATE VIEW v AS SELECT id FROM t;
            CREATE TRIGGER trg AFTER INSERT ON t BEGIN INSERT INTO log VALUES ('x'); END;
            """)
        let b = try makeDB("b.db", """
            CREATE TABLE t (id INTEGER); CREATE TABLE log (m TEXT);
            CREATE VIEW v AS SELECT id + 1 AS id FROM t;
            CREATE TRIGGER trg AFTER INSERT ON t BEGIN INSERT INTO log VALUES ('y'); END;
            """)
        let r = try compare(a, b)
        XCTAssertTrue(r.left.contains("~ ") && r.right.contains("~ "))
        XCTAssertTrue(r.left.contains("v") && r.right.contains("trg"))
        XCTAssertEqual(r.changed, 2, "変わったビュー 1・変わったトリガ 1")
        XCTAssertFalse((r.left + r.right).contains("SELECT"), "ビューの SQL の文そのものは、出さない")
    }

    func testADefinitionOnlyChangeLooksDifferentOnTheTwoSides() throws {
        // 列は同じで、制約（外部キー）だけが違う
        let a = try makeDB("a.db", "CREATE TABLE p (id INTEGER PRIMARY KEY); CREATE TABLE c (id INTEGER, pid INTEGER);")
        let b = try makeDB("b.db", "CREATE TABLE p (id INTEGER PRIMARY KEY); CREATE TABLE c (id INTEGER, pid INTEGER REFERENCES p(id));")
        let r = try compare(a, b)
        XCTAssertGreaterThanOrEqual(r.changed, 1)
        XCTAssertNotEqual(r.left, r.right, "定義だけの変更が、左右の文章で、同じに見えない（画面が『違いなし』に見えない）")
        XCTAssertTrue(r.left.contains(S.sqliteDefinitionBefore) && r.right.contains(S.sqliteDefinitionAfter))
        XCTAssertFalse((r.left + r.right).contains("REFERENCES"), "CREATE TABLE の文そのものは、出さない")
    }

    func testSameSchemaDifferentRowsIsNoDifference() throws {
        let a = try makeDB("a.db", "CREATE TABLE t (id INTEGER, v TEXT); INSERT INTO t VALUES (1,'FAKE-ROW-1');")
        let b = try makeDB("b.db", "CREATE TABLE t (id INTEGER, v TEXT); INSERT INTO t VALUES (2,'FAKE-ROW-2'),(3,'FAKE-ROW-3');")
        let r = try compare(a, b)
        XCTAssertEqual(r.changed, 0, "行だけが違うなら、スキーマの違いは無い")
        XCTAssertFalse((r.left + r.right).contains("FAKE-ROW"))
    }

    func testDoesNotLeaveSidecarFilesNextToTheDatabase() throws {
        let a = try makeDB("a.db", "CREATE TABLE t (id INTEGER);")
        let b = try makeDB("b.db", "CREATE TABLE t (id INTEGER, v TEXT);")
        _ = SQLiteText.decide(a, b)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        XCTAssertEqual(names, ["a.db", "b.db"], "-wal / -shm / -journal を、相手のフォルダに作らない: \(names)")
    }

    func testTheHeadIsReadFromTheFirst16BytesOnly() throws {
        let db = try makeDB("a.db", "CREATE TABLE t (id INTEGER);")
        XCTAssertEqual(SQLiteText.head(of: db)?.count, 16)
        XCTAssertNotNil(SQLiteText.head(of: db))
    }

    // MARK: 履歴の理由

    func testTheHistoryReasonDiffersBetweenSQLiteAndTerraform() {
        XCTAssertNotEqual(S.sqliteKept, S.timeMachineNotKept, "SQLite と Terraform で、履歴に残さない理由の文言が違う")
        XCTAssertFalse(S.sqliteKept.isEmpty)
        XCTAssertTrue(S.sqliteFellBack("why").contains("why"))
    }

    // MARK: 履歴

    func testHistoryKeepsContentsOutForSQLiteAndTerraformOnly() {
        let all: [HistoryPolicy.Kind] = [.hex, .text, .image, .pdf, .docx, .terraform, .sqlite, .list, .font]
        for kind in all {
            XCTAssertEqual(HistoryPolicy.keepsContentsOutOfHistory(kind), kind == .terraform || kind == .sqlite, "\(kind)")
        }
    }
}
