import XCTest
@testable import MrkDiffApp

/// 履歴・Time Machine の過去の版（`PreviewPlan`）と、比べる入口（`CompareEntry`）の振り分け。
/// 守るのは、「Terraform を、バイナリ・普通の JSON・テキストより先に見分ける」「片方だけなら断る」「秘密が文章に出ない」。
final class PreviewPlanTests: XCTestCase {

    /// `tag` を、秘密のすべての場所（password・入れ子・配列の中・output）に入れる。2 つの state で `tag` を変えれば、
    /// どの場所も「変わった」ことになり、伏せる処理が、実際に働く。
    private func tfstate(_ tag: String, cls: String = "db.t3.micro") -> Data {
        Data("""
        {"version":4,"terraform_version":"1.9.0","serial":1,"lineage":"d",
         "outputs":{"db_url":{"value":"postgres://u:FAKE-OUTPUT-\(tag)@h/db","type":"string","sensitive":true}},
         "resources":[{"mode":"managed","type":"aws_db_instance","name":"main","provider":"p",
          "instances":[{"schema_version":1,"attributes":{"id":"db-1","instance_class":"\(cls)","password":"FAKE-PASSWORD-\(tag)",
            "settings":{"db":{"password":"FAKE-NESTED-\(tag)"}},"extra":[{"name":"a","token":"FAKE-IN-ARRAY-\(tag)"}]},
           "sensitive_attributes":[[{"type":"get_attr","value":"password"}]]}]}]}
        """.utf8)
    }
    /// 秘密のすべての場所の値（`tfstate(tag)` が入れるもの）。
    private func secrets(_ tag: String) -> [String] {
        ["FAKE-PASSWORD-\(tag)", "FAKE-NESTED-\(tag)", "FAKE-IN-ARRAY-\(tag)", "FAKE-OUTPUT-\(tag)"]
    }
    private let plainJSON = Data(#"{"password":"FAKE-PLAIN","name":"x"}"#.utf8)
    private func never(_ a: Data, _ b: Data) -> Bool { false }

    private func allText(_ plan: PreviewPlan) -> String {
        switch plan {
        case .terraform(let l, let r, _): return l + "\n" + r
        case .refused(let reason): return reason
        default: return ""
        }
    }

    // MARK: 履歴のプレビュー

    func testPreviewAgainstEmptyIsTerraformAndShowsNoSecret() {
        let plan = PreviewPlan.decide(left: tfstate("ONE"), right: Data(), isBinary: never)
        guard case .terraform = plan else { return XCTFail("空と Terraform は、Terraform として比べる: \(plan)") }
        for secret in secrets("ONE") { XCTAssertFalse(allText(plan).contains(secret), secret) }
        XCTAssertFalse(allText(plan).contains("db.t3.micro"), "資源ごと消える側は、属性を出さない")
        // 向きを逆にしても
        let rev = PreviewPlan.decide(left: Data(), right: tfstate("ONE"), isBinary: never)
        guard case .terraform = rev else { return XCTFail("\(rev)") }
        for secret in secrets("ONE") { XCTAssertFalse(allText(rev).contains(secret), secret) }
    }

    func testTerraformIsDecidedBeforeBinaryAndText() {
        // 「バイナリだ」と答える判定器を渡しても、Terraform が先
        let plan = PreviewPlan.decide(left: tfstate("ONE"), right: tfstate("TWO"), isBinary: { _, _ in true })
        guard case .terraform = plan else { return XCTFail("Terraform が、バイナリより先: \(plan)") }
    }

    func testPreviewRefusesAMixAndNeverFallsToPlainJSON() {
        let plan = PreviewPlan.decide(left: tfstate("ONE"), right: plainJSON, isBinary: never)
        guard case .refused(let reason) = plan else { return XCTFail("片方だけ Terraform は、断る: \(plan)") }
        XCTAssertFalse(reason.contains("FAKE"), "断りの文言に、中身を入れない")
    }

    func testPreviewOfOrdinaryContentsIsUnchanged() {
        XCTAssertEqual(PreviewPlan.decide(left: plainJSON, right: Data(#"{"a":1}"#.utf8), isBinary: never), .text)
        XCTAssertEqual(PreviewPlan.decide(left: Data([0, 1, 2]), right: Data([0, 1, 3]), isBinary: { _, _ in true }), .binary)
        XCTAssertEqual(PreviewPlan.decide(left: Data(), right: plainJSON, isBinary: never), .text, "空と普通の JSON は、普通のテキスト")
    }

    // MARK: 比べる入口

    func testEntryPutsTerraformBeforeTheJSONPath() {
        let entry = CompareEntry.decide(tfstate("ONE"), tfstate("TWO", cls: "db.t3.small"))
        guard case .terraform(let l, let r, let hidden) = entry else { return XCTFail("\(entry)") }
        XCTAssertGreaterThanOrEqual(hidden, 4, "password・入れ子・配列の中・output の 4 か所が、変わって、伏せられた")
        for secret in secrets("ONE") + secrets("TWO") { XCTAssertFalse((l + r).contains(secret), secret) }
        XCTAssertTrue((l + r).contains("db.t3.small"), "普通の属性は出る")
    }

    func testEntryRefusesAOneSidedTerraformAndLeavesOrdinaryFilesAlone() {
        guard case .refused = CompareEntry.decide(tfstate("ONE"), plainJSON) else { return XCTFail() }
        guard case .refused = CompareEntry.decide(plainJSON, tfstate("ONE")) else { return XCTFail() }
        XCTAssertEqual(CompareEntry.decide(plainJSON, Data(#"{"a":1}"#.utf8)), .ordinary)
        XCTAssertEqual(CompareEntry.decide(Data("plain text".utf8), Data("other".utf8)), .ordinary)
    }

    func testEntryDoesNotTreatEmptyAsTerraformOutsideThePreview() {
        guard case .refused = CompareEntry.decide(tfstate("ONE"), Data()) else { return XCTFail("ふつうの比較では、空は断る") }
    }

    // MARK: 安い判定（性能）

    func testCheapCandidateCheckSkipsOrdinaryFiles() {
        XCTAssertTrue(TerraformText.looksLikeTerraform(tfstate("ONE")))
        XCTAssertTrue(TerraformText.looksLikeTerraform(Data("\n  ".utf8) + tfstate("ONE")), "先頭の空白は飛ばす")
        XCTAssertFalse(TerraformText.looksLikeTerraform(plainJSON))
        XCTAssertFalse(TerraformText.looksLikeTerraform(Data("terraform_version".utf8)), "{ で始まらない")
        XCTAssertFalse(TerraformText.looksLikeTerraform(Data()))
        // 大きな普通の JSON でも、判定は先頭と検索だけで済む（全体を JSON として読まない）
        let big = Data(("{\"items\":[" + (0..<200_000).map { "{\"n\":\($0)}" }.joined(separator: ",") + "]}").utf8)
        XCTAssertFalse(TerraformText.looksLikeTerraform(big))
    }
}
