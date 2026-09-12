# MrkDiff Hex — the paid build

MrDiff（無料 CLI・MIT）の有償 GUI。**fork ではなく依存**で、公開コア `MrDiffCore` を
SwiftPM 依存として引く。MrkEditor（MrEditor の有償版）と同じ形。

## 掟

**この repo のコードを公開リポジトリ（MR-TABATA/MrDiff）へ入れてはいけない。一度も。**
公開リポジトリに入った版はその瞬間に MIT で公開されており、次のコミットで消しても
意味がない。`.githooks/pre-push` が公開リポ宛の push を URL で拒否する。
clone し直したら `sh scripts/setup.sh` を 1 度走らせること。

判定（BinaryDiff / PixelDiff / ImageLoading）は公開コアのもの。**判定側の修正は
必ず `~/Git/MrDiff` で書く**（path 依存なのでここへは即反映される）。見せる側だけがここ。

## 構造

```
MrDiffCore (public / MIT, ../MrDiff)  ──┐
MrLicense  (private,      ../MrLicense) ──┴─→ MrkDiffApp (library) ─→ MrkDiff (executable)
```

| ファイル | 役割 |
|---|---|
| `Sources/MrkDiff/main.swift` | 実行ファイル。1 行 |
| `Sources/MrkDiffApp/HexRows.swift` | 行の組み立て（純関数・テスト対象）。A と B を同じ行に並べる |
| `Sources/MrkDiffApp/HexTable.swift` | 16 進の表（NSTableView・見えている行しか組まない） |
| `Sources/MrkDiffApp/TextRows.swift` | 2 画面テキストの行（純関数・テスト対象）。DiffOp を左右の行に開く |
| `Sources/MrkDiffApp/TextTable.swift` | 2 画面テキストの表。行内の変わった範囲だけ濃く塗る |
| `Sources/MrkDiffApp/ImagePane.swift` | 画像の重ね合わせ。A の上に B を透かし、違う画素に金の印。倍率つき |
| `Sources/MrkDiffApp/DiffPane.swift` | 窓と表のあいだの約束（要約・違いの一覧・次へ／前へ）。枠だけの選択行 |
| `Sources/MrkDiffApp/MainWindowController.swift` | 窓。要約・表・違いの一覧・ドロップ |
| `Sources/MrkDiffApp/App.swift` | 入口・メニュー・ライセンスの状態 |
| `Sources/MrkDiffApp/LicenseConfig.swift` | Polar の設定（組織 ID はまだ空 ＝「販売の準備中」） |
| `Sources/MrkDiffApp/LicenseWindowController.swift` | キー入力 UI（MrkEditor の写し） |
| `scripts/make_app.sh` | `MrkDiff Hex.app` を包む |

## 動かす

```sh
swift build && sh scripts/make_app.sh debug
open -n ".build/MrkDiff Hex.app" --args a.bin b.bin
swift test
```

バンドル ID は `com.aaedit.MrkDiff`。Keychain のサービス名は `com.aaedit.MrkDiff.license`。

## 種類の決め方

中身で決める（CLI と同じ: UTF-8 で NUL が無ければテキスト）。両方テキストなら 2 画面
テキスト、両方が画像として読めれば重ね合わせ、それ以外は Hex。片方だけテキストのときも Hex ── CLI は「比べない」と断るが、
GUI では見せてしまうほうが役に立つ。MrEditorCore の DiffViewer は使わない（internal で、
10 GB 用の機構が 4,800 行付いてくる。ここで比べるテキストにそれは要らない）。

## 設定（⌘,）

置き場は UserDefaults（`com.aaedit.MrkDiff`）、読み口は `Settings.swift` の 1 か所。
配色（MrEditor と同じプリセット: システム / Solarized / Monokai / Dracula / Nord / Grass / Red Sands / カスタム。
カスタムは文字と背景の 2 色で、ヘッダーと一覧はその混色。`Theme.swift`）、表の文字の大きさ、
Hex の 1 行のバイト数（8 / 16 / 32）、画像を開いたときの見方、画像のしきい値の初期値、
違う画素に印。変えたら `.settingsChanged` で開いている表が組み直す（比べ直さない）。

## 試用

**14 日**。初回起動の時刻 ＋ 14 × 24 時間で、その瞬間を過ぎたら比較できなくなる
（開く・ドロップ・メニューが止まり、表の代わりに「試用が終わりました」の板）。
鍵を入れれば戻る。始まりの時刻は Keychain に署名付きで置く（`Trial.swift`）。
試用切れの画面は `MRKDIFF_TRIAL_DAYS_AGO=20 open -a "MrkDiff Hex"`（debug ビルドのみ）。

## 未決

- 大容量（1 GB 級）。NSTableView の行数の限界を越えるので、行を自前で描く段が要る
- 画像の「違いの塊」の一覧（いまは最初の 1 点だけ。塊にまとめるのは判定側の仕事で、まだ無い）
- 画像の `--tolerance` 相当（いまは完全一致だけ）
- 売値（直前に決める）・EULA・公証
