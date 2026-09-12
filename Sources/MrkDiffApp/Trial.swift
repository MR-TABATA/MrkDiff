import CryptoKit
import Foundation
import MrLicense

/// 14 日の試用。**初回起動の時刻 ＋ 14 × 24 時間**で、その瞬間を過ぎたら終わり。
///
/// 暦の日で数えない ── 「14 日目を含むか」で 1 日ずれるし、夏時間のある国では 1 時間ずれる。
/// 時刻で数えれば境目が 1 つの時刻に決まり、画面に「◯月◯日 ◯:◯◯ まで」とそのまま書ける。
///
/// 初回起動の時刻は Keychain に置く（アプリを消しても戻らない）。値には署名を付け、
/// 手で書き換えたら無かったことにする。**止めているのはそこまで**で、時計を戻す人や
/// Keychain を消す人を追いかけるコードは書かない（MrLicense の「正直な限界」と同じ線）。
public struct Trial: Equatable, Sendable {
    public static let length: TimeInterval = 14 * 24 * 60 * 60

    public enum State: Equatable, Sendable {
        case active(until: Date)
        case expired(since: Date)
    }

    public let start: Date

    public init(start: Date) { self.start = start }

    public var end: Date { start.addingTimeInterval(Self.length) }

    public func state(now: Date) -> State {
        now < end ? .active(until: end) : .expired(since: end)
    }
}

/// 試用の始まりを覚える場所。**初めて聞かれたときに刻む**（＝初回起動）。
public final class TrialStore {
    private let store: SecretStore
    private let secret: SymmetricKey
    private let key = "trial-start"

    public init(store: SecretStore, secret: SymmetricKey) {
        self.store = store
        self.secret = secret
    }

    /// 刻んである始まり。無ければ `now` で刻んで返す。署名が合わなければ無かったことにして刻み直す。
    public func trial(now: Date = Date()) -> Trial {
        if let data = store.data(for: key), let start = Self.verify(data, secret: secret) {
            return Trial(start: start)
        }
        let t = Trial(start: now)
        store.set(Self.sign(t.start, secret: secret), for: key)
        return t
    }

    // 8 バイトの時刻 ＋ 32 バイトの HMAC。
    static func sign(_ date: Date, secret: SymmetricKey) -> Data {
        var payload = withUnsafeBytes(of: date.timeIntervalSince1970.bitPattern.littleEndian) { Data($0) }
        let mac = HMAC<SHA256>.authenticationCode(for: payload, using: secret)
        payload.append(contentsOf: mac)
        return payload
    }

    static func verify(_ data: Data, secret: SymmetricKey) -> Date? {
        guard data.count == 8 + 32 else { return nil }
        let payload = data.prefix(8)
        let mac = data.suffix(32)
        guard HMAC<SHA256>.isValidAuthenticationCode(mac, authenticating: payload, using: secret) else { return nil }
        let bits = payload.withUnsafeBytes { $0.load(as: UInt64.self) }
        return Date(timeIntervalSince1970: Double(bitPattern: UInt64(littleEndian: bits)))
    }
}

/// いま、この app で比較してよいか。買っていれば常に。買っていなければ試用の間だけ。
public enum Access: Equatable, Sendable {
    case licensed
    case trial(until: Date)
    case expired(since: Date)

    public var allowsUse: Bool {
        if case .expired = self { return false }
        return true
    }
}
