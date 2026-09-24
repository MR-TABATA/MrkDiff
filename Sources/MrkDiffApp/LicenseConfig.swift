import CryptoKit
import Foundation
import MrLicense

/// 販売とライセンス保管の設定。**製品ごとに違う値はここだけ**（MrkEditor の `ProConfig` と同じ形）。
public struct LicenseConfig: Sendable {

    /// Polar の Organization ID。customer-portal のエンドポイントは認証不要なので**秘密ではない**。
    public var polarOrganizationId: String
    public var polarEnvironment: PolarLicenseServer.Environment
    /// 「購入…」で開くページ。
    public var purchaseURL: URL?
    /// Keychain のサービス名。MrkEditor とは別。
    public var keychainService: String
    /// 保存する記録に署名する鍵。**アプリの中にある**＝本気の解析は止まらない。
    /// 止めているのは「保存を手で書き換える」「他機へコピーする」まで（MrLicense README）。
    public var recordSecret: SymmetricKey

    /// 出荷時の設定。
    ///
    /// 2026-09-17、MrkDiff Hex の商品作成に伴い Organization ID を設定（Polar dashboard の
    /// Identifier）。Product ID（`b79459f4-f76e-457c-abf2-fe8fa57072b8`、秘密ではないがここでは
    /// 未使用）とは別物。`purchaseURL` は MrkDiff Hex 専用の Checkout Link（同日、Products >
    /// Checkout Links で作成）。
    ///
    /// 動作確認は環境変数で差し替えられる:
    ///   `MRKDIFF_POLAR_ORG=<uuid> MRKDIFF_POLAR_ENV=sandbox open -a "MrkDiff Hex"`
    public static var shipping: LicenseConfig {
        let env = ProcessInfo.processInfo.environment
        return LicenseConfig(
            polarOrganizationId: env["MRKDIFF_POLAR_ORG"] ?? "a9b883b2-ed88-4734-adf2-71e02acb99d6",
            polarEnvironment: env["MRKDIFF_POLAR_ENV"] == "sandbox" ? .sandbox : .production,
            purchaseURL: URL(string: "https://buy.polar.sh/polar_cl_d6KBxOv3nFDqlc4iAShXcvyKOuoYhbFmG0kqY18zYj3"),
            keychainService: "com.aaedit.MrkDiff.license",
            recordSecret: SymmetricKey(data: Data(base64Encoded: Self.secretBase64)!)
        )
    }

    /// 32 バイト。**変えると既存の購入者の記録が全部読めなくなる**（全員がキーを入れ直す）。
    /// MrkEditor とは別の値。
    private static let secretBase64 = "rS1lkZ2m1hXn9y2kJb6pQ4xwAe8vTz3c5KfHdU7oMgE="

    /// 販売設定が済んでいるか。済むまでキー入力を受け付けない。
    public var isSellable: Bool { !polarOrganizationId.isEmpty }

    public func makeManager() -> LicenseManager {
        LicenseManager(
            server: PolarLicenseServer(environment: polarEnvironment, organizationId: polarOrganizationId),
            store: KeychainSecretStore(service: keychainService),
            secret: recordSecret
        )
    }
}
