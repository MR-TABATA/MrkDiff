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

## 未決

- 何を制限するか（試用の形）。いまはライセンス窓とメニューだけで、機能は全部動く
- 大容量（1 GB 級）。NSTableView の行数の限界を越えるので、行を自前で描く段が要る
- 2 画面テキスト diff と画像オーバーレイ（MrkDiff Hex v1 の残り 2 つ）
- 売値（直前に決める）・EULA・公証
