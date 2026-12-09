# 配布版（dmg）の出し方

署名・公証済みの `MrkDiff-<版>.dmg` を作り、GitHub Releases に添える。ソースからビルドするだけなら不要
（README の Build）。以下はメンテナ用。

## 一度だけの準備

1. **Developer ID Application 証明書**がキーチェーンにあること。
   `security find-identity -v -p codesigning` で、行頭の 40 桁（SHA-1 ハッシュ）を控える。
   証明書が複数あるときは、名前ではなく**ハッシュで指す**。有効期限が長いほうを選ぶ。
2. **公証の資格情報**を、キーチェーンにプロファイルとして保存する（App 用パスワードは appleid.apple.com で発行。
   Apple ID の本パスワードではない）:

   ```sh
   xcrun notarytool store-credentials mrkdiff \
     --apple-id <AppleID> --team-id <TEAMID> --password <App用パスワード>
   ```
3. `gh auth login` 済みで、`MR-TABATA/MrkDiff` に Release を作れること。

## 出すたびに

1. `VERSION` を上げる（これが版の正本。タグは `v<版>`）。
2. `CHANGELOG.md` の先頭に `## v<版> — YYYY-MM-DD` の節を足す。**この節がそのまま Release の本文になる。**
   無いとスクリプトが止まる。
3. コミットして、`main` に push する（スクリプトは、`main` が `origin/main` と同じであることを要求する）。
4. **事前検査**（何も作らず、何も送らない）:

   ```sh
   sh scripts/release.sh
   ```

   確かめるのは、作業ツリーがクリーン・`main` が最新・タグが未使用・CHANGELOG の節がある・`gh` が認証済み、の 5 つ。
5. **本番**:

   ```sh
   SIGN_IDENTITY=<SHA-1> NOTARY_PROFILE=mrkdiff sh scripts/release.sh --publish
   ```

   順に、テスト → universal ビルド → `.app` の公証・staple → dmg の作成・署名・公証・staple →
   `spctl` と `stapler validate` での検査 → sha256 の算出 → タグの作成と push → Release の作成（dmg 添付）。
   公証は Apple のサーバーで審査されるので、数分かかる。
6. Release のページで、dmg が添付され、本文に CHANGELOG の節と sha256 があることを確かめる。

## 注意

- **ad-hoc 署名の dmg は配らない。** `--publish` は、`SIGN_IDENTITY` と `NOTARY_PROFILE` が無いと止まり、
  配る直前にも公証済みかを独立に検査する。
- **タグと Release は取り消しにくい。** 一度公開した版の dmg は、誰かが保存している。直すときは、同じ版を作り直さず、
  版を上げて出す。
- **自分の Mac で動作を確かめてから**出す（`sh scripts/make_app.sh debug` で起動して触る）。テストは画面を見ない。
- 署名に使う証明書には期限がある。期限が近いほうを使わない。
- `sh scripts/make_dmg.sh` を、署名の環境変数なしで走らせると、ad-hoc 署名の dmg が `.build/` にできる。
  手元の確認用で、配布には使わない。
- この dmg を、MrkTools のダウンロードページ（mrktools.app）から配るかどうかは、別の判断。
  いまの LP は、GitHub のソースへの案内だけ。
