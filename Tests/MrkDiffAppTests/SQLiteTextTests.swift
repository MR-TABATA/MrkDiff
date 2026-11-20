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

    private func head(_ url: URL) throws -> Data { try Data(contentsOf: url).prefix(16) }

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
        let r = try XCTUnwrap(SQLiteText.compare(a, b, headA: try head(a), headB: try head(b)))
        let all = r.left + "\n" + r.right
        XCTAssertFalse(all.contains("FAKE-ROW"), "行のデータが、文章に出た")
        XCTAssertTrue(all.contains("phone"), "足された列は出る")
        XCTAssertTrue(r.right.contains("orders") && r.left.contains("legacy"), "足されたテーブルは右、消えたテーブルは左")
        XCTAssertTrue(all.contains("idx_users_email"), "索引の追加は出る")
        XCTAssertGreaterThanOrEqual(r.changed, 4)
        XCTAssertTrue(r.left.contains(S.sqliteRowsNotCompared) && r.right.contains(S.sqliteRowsNotCompared),
                      "最後に、必ず、行は比べていないと言う")
    }

    func testSameSchemaDifferentRowsIsNoDifference() throws {
        let a = try makeDB("a.db", "CREATE TABLE t (id INTEGER, v TEXT); INSERT INTO t VALUES (1,'FAKE-ROW-1');")
        let b = try makeDB("b.db", "CREATE TABLE t (id INTEGER, v TEXT); INSERT INTO t VALUES (2,'FAKE-ROW-2'),(3,'FAKE-ROW-3');")
        let r = try XCTUnwrap(SQLiteText.compare(a, b, headA: try head(a), headB: try head(b)))
        XCTAssertEqual(r.changed, 0, "行だけが違うなら、スキーマの違いは無い")
        XCTAssertFalse((r.left + r.right).contains("FAKE-ROW"))
    }

    func testDoesNotLeaveSidecarFilesNextToTheDatabase() throws {
        let a = try makeDB("a.db", "CREATE TABLE t (id INTEGER);")
        let b = try makeDB("b.db", "CREATE TABLE t (id INTEGER, v TEXT);")
        _ = try SQLiteText.compare(a, b, headA: try head(a), headB: try head(b))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        XCTAssertEqual(names, ["a.db", "b.db"], "-wal / -shm / -journal を、相手のフォルダに作らない: \(names)")
    }

    func testNonSQLiteAndOneSidedFallBackToTheOrdinaryPath() throws {
        let db = try makeDB("a.db", "CREATE TABLE t (id INTEGER);")
        let text = dir.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: text)
        XCTAssertNil(try SQLiteText.compare(db, text, headA: try head(db), headB: Data("hello".utf8)),
                     "片方だけ SQLite なら、これまでの経路（バイナリ）へ。断らない")
        XCTAssertNil(try SQLiteText.compare(text, text, headA: Data("hello".utf8), headB: Data("hello".utf8)))
    }

    func testACorruptSQLiteSaysItCannotBeRead() throws {
        let bad = dir.appendingPathComponent("bad.db")
        try (Data("SQLite format 3\0".utf8) + Data(repeating: 0xFF, count: 200)).write(to: bad)
        let good = try makeDB("good.db", "CREATE TABLE t (id INTEGER);")
        XCTAssertThrowsError(try SQLiteText.compare(bad, good, headA: try head(bad), headB: try head(good))) {
            XCTAssertTrue($0 is SQLiteText.ReadError)
        }
    }

    func testIsSQLiteFileReadsOnlyTheHead() throws {
        let db = try makeDB("a.db", "CREATE TABLE t (id INTEGER);")
        let text = dir.appendingPathComponent("n.txt"); try Data("x".utf8).write(to: text)
        XCTAssertTrue(SQLiteText.isSQLiteFile(db))
        XCTAssertFalse(SQLiteText.isSQLiteFile(text))
        XCTAssertFalse(SQLiteText.isSQLiteFile(dir.appendingPathComponent("missing.db")))
    }

    // MARK: 履歴

    func testHistoryKeepsContentsOutForSQLiteAndTerraformOnly() {
        let all: [HistoryPolicy.Kind] = [.hex, .text, .image, .pdf, .docx, .terraform, .sqlite, .list, .font]
        for kind in all {
            XCTAssertEqual(HistoryPolicy.keepsContentsOutOfHistory(kind), kind == .terraform || kind == .sqlite, "\(kind)")
        }
    }
}
