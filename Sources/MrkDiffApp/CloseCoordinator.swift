import Foundation

/// 窓・タブを手放す前の、未保存の確認の進め方（2 段階）。
///
/// 1. 全部の確認を済ませる。「保存しない」と答えられた分の**後始末は、まだ実行せず**、溜めておく。
/// 2. **全部が「進んでよい」のときだけ**、溜めた後始末を実行する。途中で 1 つでも「やめる」なら、何も捨てない。
///
/// 1 段階で捨てると、先の窓で「保存しない」と答えたあと、次の窓で「やめる」を選んでも、先の窓の編集は
/// 捨てた扱い（未保存の印も消える）のままになり、次の終了では確認も出ず、編集が失われる。
enum CloseCoordinator {

    /// 確認だけ行う。全部が進んでよければ true を返し、後始末を `discards` に足す（false のときは、足さない）。
    static func collect<S: Sequence>(_ items: S, into discards: inout [() -> Void],
                                     confirm: (S.Element, inout [() -> Void]) -> Bool) -> Bool {
        var mine: [() -> Void] = []
        for item in items {
            guard confirm(item, &mine) else { return false }
        }
        discards += mine
        return true
    }

    /// 確認して、全部が進んでよければ、後始末を実行する。
    static func run<S: Sequence>(_ items: S, confirm: (S.Element, inout [() -> Void]) -> Bool) -> Bool {
        var discards: [() -> Void] = []
        guard collect(items, into: &discards, confirm: confirm) else { return false }
        discards.forEach { $0() }
        return true
    }
}
