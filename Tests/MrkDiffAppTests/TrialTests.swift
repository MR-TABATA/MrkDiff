import CryptoKit
import XCTest
import MrLicense
@testable import MrkDiffApp

/// 試用の数え方と、始まりの記録の縛り。
final class TrialTests: XCTestCase {

    private let secret = SymmetricKey(size: .bits256)

    /// 1 月 1 日 10:00 に始めたら、1 月 15 日 10:00 まで。その瞬間は終わり。
    func testFourteenTimes24Hours() {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        let start = c.date(from: DateComponents(year: 2026, month: 1, day: 1, hour: 10))!
        let end = c.date(from: DateComponents(year: 2026, month: 1, day: 15, hour: 10))!
        let t = Trial(start: start)
        XCTAssertEqual(t.end, end)
        XCTAssertEqual(t.state(now: end.addingTimeInterval(-1)), .active(until: end))
        XCTAssertEqual(t.state(now: end), .expired(since: end))
    }

    /// 初めて聞かれたときに刻み、2 回目からは同じ始まりを返す。
    func testStartIsRecordedOnce() {
        let store = InMemorySecretStore()
        let ts = TrialStore(store: store, secret: secret)
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(ts.trial(now: first).start, first)
        XCTAssertEqual(ts.trial(now: first.addingTimeInterval(99_999)).start, first)
    }

    /// 手で書き換えた記録は無かったことにして、刻み直す。
    func testTamperedRecordIsIgnored() {
        let store = InMemorySecretStore()
        let ts = TrialStore(store: store, secret: secret)
        let first = Date(timeIntervalSince1970: 1_700_000_000)
        _ = ts.trial(now: first)
        var data = store.data(for: "trial-start")!
        data[0] ^= 0xFF   // 時刻を 1 ビット変える
        store.set(data, for: "trial-start")
        let later = first.addingTimeInterval(3600)
        XCTAssertEqual(ts.trial(now: later).start, later)
    }

    /// 別の鍵で署名した記録も通らない（アプリを変えて書いた値を持ち込めない）。
    func testRecordSignedWithOtherSecretIsIgnored() {
        let store = InMemorySecretStore()
        store.set(TrialStore.sign(Date(timeIntervalSince1970: 0), secret: SymmetricKey(size: .bits256)), for: "trial-start")
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(TrialStore(store: store, secret: secret).trial(now: now).start, now)
    }

    func testAccess() {
        XCTAssertTrue(Access.licensed.allowsUse)
        XCTAssertTrue(Access.trial(until: Date()).allowsUse)
        XCTAssertFalse(Access.expired(since: Date()).allowsUse)
    }
}
