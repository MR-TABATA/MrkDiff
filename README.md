# MrkDiff — the paid build (formerly MrkDiff Hex)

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
| `Sources/MrkDiffApp/MainWindowController.swift` | 窓。左のタブ（開いている比較）・要約・表・違いの一覧・ドロップ |
| `Sources/MrkDiffApp/TabSidebar.swift` | 左のタブ一覧（MRDown / MrEditor と同じ形） |
| `Sources/MrkDiffApp/Merge.swift` | Merge（選んだ違いを左右どちらかへ適用）の判定。`DiffOp` からバイト範囲を出すだけで、コアは変えない |
| `Sources/MrkDiffApp/App.swift` | 入口・メニュー・ライセンスの状態 |
| `Sources/MrkDiffApp/LicenseConfig.swift` | Polar の設定 |
| `Sources/MrkDiffApp/LicenseWindowController.swift` | キー入力 UI（MrkEditor の写し） |
| `scripts/make_app.sh` | `MrkDiff.app` を包む（`debug` / `release`） |
| `scripts/make_dmg.sh` | release ビルド → `.app` → 配布用 `.dmg`。既定は ad-hoc 署名 |
| `scripts/release.sh` | `../MrkAppRelease` の全製品共通リリースエンジンを呼ぶ入口 |
| `CHANGELOG.md` | 版ごとの記録（非公開・自分たち用） |

## 動かす

```sh
swift build && sh scripts/make_app.sh debug
open -n ".build/MrkDiff.app" --args a.bin b.bin
swift test
```

配布用（universal・.dmg）は `sh scripts/make_dmg.sh`。正式配布は有効期限が長い方の
Developer ID 証明書を SHA-1 ハッシュで指定し、`NOTARY_PROFILE=mrkdiff` で公証する。
公開先は `MR-TABATA/MrkAppRelease`、タグは `mrkdiff-v<version>`（1.5.1 までは `mrkdiff-hex-v<version>`）、
成果物名は `MrkDiff-<version>.dmg`（同じく `MrkDiff-Hex-<version>.dmg`）。1.0.0 は app・DMG とも公証・staple・Gatekeeper 検証済み。

### リリース

版番号は `VERSION` が唯一の正本。公開LP側・配布側をcleanな`main`にして実行する。
アプリ側の未コミット変更はテスト成功後に自動コミットし、前回tag以降のソース変更から
CHANGELOGとGitHub Release notesを自動生成する。GitHubの認証が切れていればブラウザ認証も開く。

```sh
sh scripts/release.sh 1.0.1
```

事前検査は任意で、何も変更しない。本番実行の中でも同じ検査を行う。最初の一度だけPolarのOrganization Access Tokenを
一度だけKeychainへ保存する（`products:read`、`benefits:read/write`、`files:write` が必要）。

```sh
security add-generic-password -U -a "$USER" -s "com.aaedit.MrkDiff.polar-access-token" -w
sh scripts/release.sh 1.0.1 --publish
```

上の1回でテスト、universal build、Developer ID署名、公証、DMG公開、Polarの購入者用
ファイル差し替え、日英LP・各README更新、コミット、source tag、3 repoのpush、公開URL検証
まで行う。Polar側を意図的に触らない版だけは末尾に`--skip-polar`を付ける。外へ公開せず
URL等の変更内容だけ先に確認する場合は`--prepare`を使う。

バンドル ID は `com.aaedit.MrkDiff`。Keychain のサービス名は `com.aaedit.MrkDiff.license`。

## 種類の決め方

中身で決める（CLI と同じ: UTF-8 で NUL が無ければテキスト）。両方テキストなら 2 画面
テキスト、両方が画像として読めれば重ね合わせ、それ以外は Hex。片方だけテキストのときも Hex ── CLI は「比べない」と断るが、
GUI では見せてしまうほうが役に立つ。MrEditorCore の DiffViewer は使わない（internal で、
10 GB 用の機構が 4,800 行付いてくる。ここで比べるテキストにそれは要らない）。

## Merge・エディタで開く・タブ

**Merge** は 2 種類ある。
- **2 つの比較の Merge:** 差分を見ながら、違いの真ん中の矢印（▷ ◁）を押して、その向きで適用する対象に入れる
  （押した向きだけ、塗りつぶしになる。もう一度押すと外れる）。下の「N 件を適用」で、まとめて、後ろの違いから順に
  書き込む（`Merge.swift`、`DiffOp` からバイト範囲を出して書き戻す。1 件ごとに、取り消しの記録が残り、⌘Z で戻せる）。
  Word・JSON/YAML の整形し直した表示では出さない（`TextTable.isMergeable` が false のとき）。
  編集モード（⌘E）では、保存せず画面の本文へ適用する。書き込みの前に、ディスクが比べたときのままかを確かめる。
- **3-Way Merge**（`Merge3.swift`・`Merge3Pane.swift`）: 自分・共通の元・相手から結果を作る。
  上に 3 画面（塊ごとに行をそろえる）、下に編集できる結果。片方だけの変更・同じ変更は自動で取り込み、
  競合だけを [自分][相手][両方][元] で解く（解くまでは標準の競合マーカーで出す）。
  塊分けは最小の差分（`MinimalDiff.swift`、Myers 法）で行う ── `LineDiff` は速さ優先で最小でなく、
  使うと本当は競合しない所まで競合する。`git merge-file` との照合テストあり。
  開き方: ファイル ▸「3 つのファイルでマージ…」／`MrkDiff --merge3 自分 元 相手 [結果の先]`。
  **`git mergetool`**: 設定 ▸ Git連携で登録（`merge.tool` と `mergetool.mrkdiff.cmd`、`trustExitCode`）。
  `--wait` 付きで起動されたときは、タブを閉じるまで終わらず、競合を残さず保存できていれば終了コード 0、
  そうでなければ 1 を返す（`MergeToolRun`）。DEBUG ビルドは `MRKDIFF_MERGE3_AUTO=mine|theirs|both|base|abort`
  で、人が押さずに通せる。

## フォルダ・表（CSV/TSV）・違いの地図

**フォルダの比較**（`ListPane.swift`）は、左右に分けた表（名前・更新日時・サイズ）。違うファイルの新しい側は、日時とサイズを
青で示す。真ん中の矢印が、そのままチェックボックス（手元のフォルダ同士のときだけ）。向きは、新しいほうから古いほうへ
（`FolderPlan.swift`。日時が 1 秒以内か不明なら、機械が決めず、押せない薄い `⇆`）。「N 件を適用」で、確認の一覧
（上書きの件数つき）を出してから書く。書き込みは `FolderSync.swift` を通り、根の外・symlink・ディレクトリの上書きを拒み、
一時ファイル経由で置き換える。絞り込み（すべて／違いあり／左のみ／右のみ／同じ）と、名前の検索がある（5 万ファイルで、絞り込みが 0.1 秒未満。`FolderTreeSpeedTests` が確かめている）。

**表の比較**（`CSVPane.swift`・`CSVTable.swift`）は、CSV/TSV をセルで比べる（RFC 4180。BOM・CRLF・引用符の中の改行）。
行の順で比べるか、**キー列**で突き合わせる（並べ替えられていても同じ行は同じ）。「見出しで列を合わせる」で、列の順が違うファイルも比べられる。
書き込みは、まだ無い（読み取りだけ。⌘E でテキストの編集に切り替わる）。

**違いの地図**（`DiffMapView.swift`）は、右端の細い縦の帯。違いの位置を色（赤・緑・橙）で示し、いま見えている範囲を薄い印で示す。
**帯を押すと、押した帯の中心の高さに、本文のその違いの中心が来る**（押したままドラッグで追従）。縦のスクロールバーは出さない。

画面の作りは、縞（奇数行の薄い青）・上下の色の線なし・暗い外観に対応、で、フォルダ・テキスト・編集・CSV・3-way をそろえてある。
`HunkEdges.isEnabled` を `true` にすると、上下の色の線が戻る。

**エディタで開く** はテキストと Hex／バイナリで別のエディタを設定できる
（`Settings.textEditorURL` / `Settings.hexEditorURL`）。テキストは未設定ならシステムの
既定アプリへ、Hex は未設定だとボタンごと押せない（文字化けして見えるだけの既定アプリへは逃がさない）。

**左のタブ** は 1 ウインドウの中で複数の比較を切り替える（`MainWindowController.Session`）。タブが 1 つのときは、一覧を隠す（2 つ以上で出る）。
「開く」は今のタブが空ならそこへ、そうでなければ新しいタブへ入る。⌘N は新しいウインドウのまま。

## 設定（⌘,）

置き場は UserDefaults（`com.aaedit.MrkDiff`）、読み口は `Settings.swift` の 1 か所。
配色（MrEditor と同じプリセット: システム / Solarized / Monokai / Dracula / Nord / Grass / Red Sands / カスタム。
カスタムは文字と背景の 2 色で、ヘッダーと一覧はその混色。`Theme.swift`）、表の文字の大きさ、
Hex の 1 行のバイト数（8 / 16 / 32）、画像を開いたときの見方、画像のしきい値の初期値、
違う画素に印、テキスト／Hex それぞれのエディタ。変えたら `.settingsChanged` で開いている表が組み直す（比べ直さない）。

## 試用

**14 日**。初回起動の時刻 ＋ 14 × 24 時間で、その瞬間を過ぎたら比較できなくなる
（開く・ドロップ・メニューが止まり、表の代わりに「試用が終わりました」の板）。
鍵を入れれば戻る。始まりの時刻は Keychain に署名付きで置く（`Trial.swift`）。
試用切れの画面は `MRKDIFF_TRIAL_DAYS_AGO=20 open -a "MrkDiff"`（debug ビルドのみ）。

## 購入

$29、買い切り、Mac 2 台、アップデート無期限。Checkout Link:
https://buy.polar.sh/polar_cl_d6KBxOv3nFDqlc4iAShXcvyKOuoYhbFmG0kqY18zYj3

LP（`../MrDiff` の `docs/index.*.html` の `#hex` 節）と `LicenseConfig.shipping.purchaseURL`
（アプリ内の「購入」ボタン）から同じリンクを指す。2026-09-24、¥0 で通ってしまう不具合が
直っていることを実チェックアウトで確認した上で LP の Hex 節を main へ統合済み。

14 日間無料で試す DMG:
https://github.com/MR-TABATA/MrkAppRelease/releases/download/mrkdiff-v1.7.0/MrkDiff-1.7.0.dmg

## 未決

- 大容量（1 GB 級）。NSTableView の行数の限界を越えるので、行を自前で描く段が要る
- 画像の「違いの塊」の一覧（いまは最初の 1 点だけ。塊にまとめるのは判定側の仕事で、まだ無い）
