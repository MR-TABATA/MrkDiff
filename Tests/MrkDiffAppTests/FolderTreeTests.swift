import XCTest
import MrDiffCore
@testable import MrkDiffApp

final class FolderTreeTests: XCTestCase {
    private func tree() -> FolderTree {
        FolderTree(rows: [
            .init(path: "src/main.swift", status: .changed),
            .init(path: "src/util.swift", status: .onlyLeft),
            .init(path: "src/deep/a.txt", status: .identical),
            .init(path: "docs/guide.md", status: .identical),
            .init(path: "docs/more/b.md", status: .identical),
            .init(path: "README.md", status: .onlyRight),
        ])
    }

    func testDirectoriesFirstThenNames() {
        let paths = tree().visibleRows(expanded: tree().defaultExpanded, filter: .all, query: "").map(\.path)
        XCTAssertEqual(paths.first, "docs", "ディレクトリが先、名前順")
        XCTAssertEqual(paths.last, "README.md")
    }

    func testIdenticalOnlyDirectoriesStartCollapsedAndDifferingOnesOpen() {
        let t = tree()
        XCTAssertEqual(t.defaultExpanded, ["src"], "docs は同一だけ、src/deep も同一だけ")
        let rows = t.visibleRows(expanded: t.defaultExpanded, filter: .all, query: "")
        XCTAssertFalse(rows.contains { $0.path == "docs/guide.md" }, "畳まれている配下は出ない")
        XCTAssertTrue(rows.contains { $0.path == "src/main.swift" })
    }

    func testDirectoryStatusAggregates() {
        let rows = tree().visibleRows(expanded: [], filter: .all, query: "")
        XCTAssertEqual(rows.first { $0.path == "src" }?.status, .changed, "混ざれば、違う")
        XCTAssertEqual(rows.first { $0.path == "docs" }?.status, .identical)
        let onlyLeft = FolderTree(rows: [.init(path: "x/a", status: .onlyLeft), .init(path: "x/b", status: .onlyLeft)])
        XCTAssertEqual(onlyLeft.visibleRows(expanded: [], filter: .all, query: "").first?.status, .onlyLeft)
    }

    func testFilterShowsOnlyMatchesAndOpensTheirParents() {
        let t = tree()
        let diff = t.visibleRows(expanded: [], filter: .different, query: "")
        XCTAssertEqual(Set(diff.map(\.path)), ["src", "src/main.swift", "src/util.swift", "README.md"],
                       "同一だけのディレクトリは消え、当たった行の親は開く")
        let left = t.visibleRows(expanded: [], filter: .leftOnly, query: "")
        XCTAssertEqual(left.map(\.path), ["src", "src/util.swift"])
        let same = t.visibleRows(expanded: [], filter: .same, query: "")
        XCTAssertTrue(same.contains { $0.path == "docs/more/b.md" })
        XCTAssertFalse(same.contains { $0.path == "README.md" })
    }

    func testNameQueryIsCaseAndDiacriticInsensitiveOverTheWholePath() {
        let rows = tree().visibleRows(expanded: [], filter: .all, query: " GUIDE ")
        XCTAssertEqual(rows.map(\.path), ["docs", "docs/guide.md"])
        XCTAssertTrue(tree().visibleRows(expanded: [], filter: .all, query: "zzz").isEmpty)
    }

    func testDiffIndexPointsBackToTheOriginalRow() {
        let t = tree()
        let r = t.visibleRows(expanded: [], filter: .leftOnly, query: "").last
        XCTAssertEqual(r?.diffIndex, 1)
        XCTAssertEqual(t.rows[1].path, "src/util.swift")
    }

    func testEmptyAndRootLevelFiles() {
        XCTAssertTrue(FolderTree(rows: []).visibleRows(expanded: [], filter: .all, query: "").isEmpty)
        let r = FolderTree(rows: [.init(path: "a.txt", status: .changed)]).visibleRows(expanded: [], filter: .all, query: "")
        XCTAssertEqual(r.map(\.depth), [0])
    }
}
