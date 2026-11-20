import XCTest
@testable import MrkDiffApp

/// Terraform の state / plan は、**秘密を伏せた**文章で比べる。実機で、パスワードが画面に平文で出ていた
/// ことへの手当て。ここで守るのは「秘密の値が、左右の文章に、どこにも出ない」こと。
final class TerraformTextTests: XCTestCase {

    /// 架空の state（version 4）。`password` は Terraform 自身の印（sensitive_attributes）が付く。
    /// `api_token` は、印が無くても、名前で伏せる（古い state・印の付け忘れ）。
    private func state(password: String, token: String, instanceClass: String, serial: Int = 1,
                       extraBucket: Bool = false) -> Data {
        var resources = """
        {"mode":"managed","type":"aws_db_instance","name":"main","provider":"provider[\\"registry.terraform.io/hashicorp/aws\\"]",
         "instances":[{"schema_version":1,"attributes":{"id":"db-demo-1","engine":"postgres","instance_class":"\(instanceClass)",
          "username":"admin","password":"\(password)","api_token":"\(token)"},
          "sensitive_attributes":[[{"type":"get_attr","value":"password"}]]}]}
        """
        if extraBucket {
            resources += """
            ,{"mode":"managed","type":"aws_s3_bucket","name":"assets","provider":"p",
              "instances":[{"schema_version":0,"attributes":{"id":"demo-assets","acl":"private","secret_key":"FAKE-BUCKET-SECRET"},"sensitive_attributes":[]}]}
            """
        }
        let json = """
        {"version":4,"terraform_version":"1.9.0","serial":\(serial),"lineage":"demo","outputs":{},"resources":[\(resources)]}
        """
        return Data(json.utf8)
    }

    func testSecretsNeverAppearInEitherText() throws {
        let a = state(password: "FAKE-PASSWORD-AAAA", token: "FAKE-TOKEN-AAAA", instanceClass: "db.t3.micro")
        let b = state(password: "FAKE-PASSWORD-BBBB", token: "FAKE-TOKEN-BBBB", instanceClass: "db.t3.small",
                      serial: 2, extraBucket: true)
        let r = try XCTUnwrap(TerraformText.compare(a, b))
        let all = r.left + "\n" + r.right
        for secret in ["FAKE-PASSWORD-AAAA", "FAKE-PASSWORD-BBBB", "FAKE-TOKEN-AAAA", "FAKE-TOKEN-BBBB", "FAKE-BUCKET-SECRET"] {
            XCTAssertFalse(all.contains(secret), "秘密の値が文章に出た: \(secret)")
        }
        // 普通の変更は、出る
        XCTAssertTrue(r.left.contains("db.t3.micro"))
        XCTAssertTrue(r.right.contains("db.t3.small"))
        XCTAssertTrue(r.left.contains("aws_db_instance.main"))
        // 足された資源は、名前だけ（属性を 1 つも出さない）
        XCTAssertTrue(r.right.contains("+ aws_s3_bucket.assets"))
        XCTAssertFalse(r.right.contains("demo-assets"))
        // 伏せた数を、数える（password・api_token）
        XCTAssertGreaterThanOrEqual(r.hidden, 2)
    }

    func testIdenticalStatesGiveEmptyTexts() throws {
        let a = state(password: "FAKE-PASSWORD-AAAA", token: "FAKE-TOKEN-AAAA", instanceClass: "db.t3.micro")
        let r = try XCTUnwrap(TerraformText.compare(a, a))
        XCTAssertEqual(r.left, r.right)
        XCTAssertEqual(r.hidden, 0)
    }

    func testOneSidedTerraformIsRefused() {
        let tf = state(password: "FAKE-PASSWORD-AAAA", token: "FAKE-TOKEN-AAAA", instanceClass: "db.t3.micro")
        let plainJSON = Data(#"{"password":"FAKE-PASSWORD-ZZZZ","name":"x"}"#.utf8)
        // 片方だけ Terraform: 普通の JSON の経路に落とすと、Terraform 側の秘密が出る。比べずに断る。
        XCTAssertThrowsError(try TerraformText.compare(tf, plainJSON)) { XCTAssertTrue($0 is TerraformText.MixedError) }
        XCTAssertThrowsError(try TerraformText.compare(plainJSON, tf)) { XCTAssertTrue($0 is TerraformText.MixedError) }
        // 断るときの文言にも、秘密は含まれない
        XCTAssertFalse(TerraformText.MixedError().localizedDescription.contains("FAKE"))
    }

    func testPlainJSONIsNotTerraform() throws {
        let a = Data(#"{"password":"x","name":"a"}"#.utf8)
        let b = Data(#"{"password":"y","name":"b"}"#.utf8)
        XCTAssertNil(try TerraformText.compare(a, b), "普通の JSON は、これまでの経路へ（nil）")
    }

    func testStateAndPlanMixIsRefused() {
        let st = state(password: "FAKE-PASSWORD-AAAA", token: "FAKE-TOKEN-AAAA", instanceClass: "db.t3.micro")
        let plan = Data("""
        {"format_version":"1.2","terraform_version":"1.9.0","resource_changes":[
          {"address":"aws_db_instance.main","type":"aws_db_instance","change":{"actions":["update"],
           "before":{"instance_class":"db.t3.micro"},"after":{"instance_class":"db.t3.small"},
           "before_sensitive":{},"after_sensitive":{}}}]}
        """.utf8)
        XCTAssertThrowsError(try TerraformText.compare(st, plan))
    }

    func testPlanShowsActionsAndHidesAfterSensitive() throws {
        func plan(_ pw: String, actions: String) -> Data {
            Data("""
            {"format_version":"1.2","terraform_version":"1.9.0","resource_changes":[
              {"address":"aws_db_instance.main","type":"aws_db_instance","change":{"actions":\(actions),
               "before":{"instance_class":"db.t3.micro","password":"\(pw)"},
               "after":{"instance_class":"db.t3.small","password":"\(pw)-NEW"},
               "before_sensitive":{"password":true},"after_sensitive":{"password":true}}}]}
            """.utf8)
        }
        let r = try XCTUnwrap(TerraformText.compare(plan("FAKE-PLANPW", actions: #"["no-op"]"#),
                                                    plan("FAKE-PLANPW", actions: #"["update"]"#)))
        let all = r.left + "\n" + r.right
        XCTAssertFalse(all.contains("FAKE-PLANPW"))
        XCTAssertTrue(r.left.contains("no-op"))
        XCTAssertTrue(r.right.contains("update"))
    }

    // MARK: - 履歴のプレビュー（空の版と比べる）

    func testHistoryPreviewAgainstEmptyShowsNamesOnlyAndNoSecrets() throws {
        let tf = state(password: "FAKE-PASSWORD-AAAA", token: "FAKE-TOKEN-AAAA", instanceClass: "db.t3.micro")
        // 最初の版（A）と、「最初の版より前：空」（B）
        let r = try XCTUnwrap(TerraformText.compare(tf, Data(), emptyMeansNone: true))
        let all = r.left + "\n" + r.right
        XCTAssertFalse(all.contains("FAKE-PASSWORD"))
        XCTAssertFalse(all.contains("FAKE-TOKEN"))
        XCTAssertFalse(all.contains("db.t3.micro"), "資源ごと現れた・消えたときは、属性を 1 つも出さない")
        XCTAssertTrue(r.left.contains("- aws_db_instance.main"), "A にだけある（空に対して、消える側として出る）")
        // 向きを逆にしても、同じ（B が Terraform、A が空）
        let r2 = try XCTUnwrap(TerraformText.compare(Data(), tf, emptyMeansNone: true))
        XCTAssertTrue(r2.right.contains("+ aws_db_instance.main"))
        XCTAssertFalse((r2.left + r2.right).contains("FAKE-PASSWORD"))
    }

    func testEmptyIsStillRefusedWhenNotInPreviewMode() {
        let tf = state(password: "FAKE-PASSWORD-AAAA", token: "FAKE-TOKEN-AAAA", instanceClass: "db.t3.micro")
        XCTAssertThrowsError(try TerraformText.compare(tf, Data()), "ふつうの比較では、空と Terraform の取り合わせは、断る")
    }

    func testPreviewModeStillRefusesATerraformAgainstOtherContent() {
        let tf = state(password: "FAKE-PASSWORD-AAAA", token: "FAKE-TOKEN-AAAA", instanceClass: "db.t3.micro")
        let other = Data(#"{"password":"FAKE-OTHER"}"#.utf8)
        XCTAssertThrowsError(try TerraformText.compare(tf, other, emptyMeansNone: true))
        XCTAssertNil(try TerraformText.compare(Data(), other, emptyMeansNone: true), "空と普通の JSON は、Terraform ではない")
    }

    // MARK: - 入れ子・配列の中・output（印の無い場所にも、名前で伏せる）

    private func nestedState(_ tag: String) -> Data {
        Data("""
        {"version":4,"terraform_version":"1.9.0","serial":1,"lineage":"d",
         "outputs":{"db_url":{"value":"postgres://u:FAKE-OUT-\(tag)@h/db","type":"string","sensitive":true},
                    "region":{"value":"ap-northeast-1","type":"string"}},
         "resources":[{"mode":"managed","type":"aws_db_instance","name":"main","provider":"p",
          "instances":[{"schema_version":1,"attributes":{"id":"db-1","engine":"postgres",
            "settings":{"db":{"password":"FAKE-NESTED-\(tag)"}},
            "extra":[{"name":"a","token":"FAKE-ARRAY-\(tag)"}],
            "tags":{"owner":"x","note":"note-\(tag)"}},
           "sensitive_attributes":[]}]}]}
        """.utf8)
    }

    func testNestedArrayAndOutputSecretsAreHiddenButOrdinaryChangesShow() throws {
        let r = try XCTUnwrap(TerraformText.compare(nestedState("ONE"), nestedState("TWO")))
        let all = r.left + "\n" + r.right
        for secret in ["FAKE-NESTED-ONE", "FAKE-NESTED-TWO", "FAKE-ARRAY-ONE", "FAKE-ARRAY-TWO", "FAKE-OUT-ONE", "FAKE-OUT-TWO"] {
            XCTAssertFalse(all.contains(secret), "秘密の値が出た: \(secret)")
        }
        XCTAssertGreaterThanOrEqual(r.hidden, 3, "入れ子の password・配列の中の token・sensitive な output")
        XCTAssertTrue(all.contains("note-ONE") && all.contains("note-TWO"), "普通の属性の変更は、出る")
        XCTAssertTrue(all.contains("output.db_url"), "output の名前は出る（値は出ない）")
        XCTAssertFalse(all.contains("ap-northeast-1"), "変わっていない値は出ない")
    }

    func testResourceAddedWholesaleShowsNoAttributesAtAll() throws {
        // 入れ子の秘密を持つ資源が、まるごと足された
        let empty = Data(#"{"version":4,"terraform_version":"1.9.0","resources":[]}"#.utf8)
        let r = try XCTUnwrap(TerraformText.compare(empty, nestedState("ONE")))
        let all = r.left + "\n" + r.right
        XCTAssertTrue(r.right.contains("+ aws_db_instance.main"))
        for secret in ["FAKE-NESTED-ONE", "FAKE-ARRAY-ONE", "FAKE-OUT-ONE", "postgres"] {
            XCTAssertFalse(all.contains(secret), secret)
        }
    }

    func testPlanWithNestedBeforeSensitiveHidesTheNestedValue() throws {
        func plan(_ tag: String) -> Data {
            Data("""
            {"format_version":"1.2","terraform_version":"1.9.0","resource_changes":[
              {"address":"aws_db_instance.main","type":"aws_db_instance","change":{"actions":["update"],
               "before":{"settings":{"db":{"secret":"FAKE-PLAN-\(tag)"}},"size":"a"},
               "after":{"settings":{"db":{"secret":"FAKE-PLAN-\(tag)-NEW"}},"size":"size-\(tag)"},
               "before_sensitive":{"settings":{"db":{"secret":true}}},
               "after_sensitive":{"settings":{"db":{"secret":true}}}}}]}
            """.utf8)
        }
        let r = try XCTUnwrap(TerraformText.compare(plan("ONE"), plan("TWO")))
        XCTAssertFalse((r.left + r.right).contains("FAKE-PLAN"))
        // plan は、各 plan の after どうしを比べる。変わった普通の属性（size）は出る。
        XCTAssertTrue((r.left + r.right).contains("size-ONE") && (r.left + r.right).contains("size-TWO"))
    }
}
