import XCTest
import MrDiffCore
@testable import MrkDiffApp

/// `StructuredDiff` を `ListPane` が読む `TreeDiff.Row` へ写すところだけを縛る。
/// 構造の判定そのもの（`compareStructured`）は公開コアのテストが持つ。
final class StructuredRowsTests: XCTestCase {

    private func json(_ s: String) -> StructuredValue {
        parseStructured(Data(s.utf8))!.0
    }

    func testChangedAddedRemovedMapToTreeDiffStatuses() {
        let a = json(#"{"keep":1,"gone":2,"same":3}"#)
        let b = json(#"{"keep":9,"new":4,"same":3}"#)
        let d = structuredRows(compareStructured(a, b))
        XCTAssertEqual(Set(d.changed.map(\.path)), ["keep"])
        // 左だけ＝削除（A にあって B に無い）。右だけ＝追加（B にあって A に無い）。
        XCTAssertEqual(Set(d.onlyLeft.map(\.path)), ["gone"])
        XCTAssertEqual(Set(d.onlyRight.map(\.path)), ["new"])
        XCTAssertTrue(d.identical.isEmpty, "identical な行は作らない ── ListPane の shown が全部出す前提")
    }

    func testNoChangesIsAllIdentical() {
        let a = json(#"{"a":1}"#)
        let d = structuredRows(compareStructured(a, a))
        XCTAssertTrue(d.allIdentical)
        XCTAssertTrue(d.rows.isEmpty)
    }

    /// ルートの種類が変わった（配列 → オブジェクト）ときは空パス。表示側の言い替えはここでは見ない。
    func testRootChangeIsEmptyPath() {
        let a = json("[1,2,3]")
        let b = json(#"{"a":1}"#)
        let d = structuredRows(compareStructured(a, b))
        XCTAssertEqual(d.rows, [TreeDiff.Row(path: "", status: .changed)])
    }
}
