#!/bin/sh
# MrkDiff の配布版を出す: テスト → 署名・公証済み dmg → タグ → GitHub Release に添付。
#
#   sh scripts/release.sh            # 事前検査だけ。何も作らず、何も送らない
#   sh scripts/release.sh --publish  # 本番。公証（Apple へ送信・数分〜十数分）とタグ・Release の作成まで
#
# 必要な環境変数（--publish のとき）:
#   SIGN_IDENTITY   Developer ID Application 証明書の SHA-1 ハッシュ（security find-identity -v -p codesigning）
#   NOTARY_PROFILE  xcrun notarytool store-credentials で保存したプロファイル名（例: mrkdiff）
# 詳しくは docs/RELEASING.md。
#
# 版は VERSION が正本。タグは v<版>。CHANGELOG.md に「## v<版>」の節が無ければ止まる
# （Release の本文にその節を使う）。
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

PUBLISH=0
for a in "$@"; do
  case "$a" in
    --publish) PUBLISH=1 ;;
    *) echo "知らない引数: $a" >&2; exit 2 ;;
  esac
done

VERSION="$(tr -d '[:space:]' < VERSION)"
TAG="v$VERSION"
REPO="MR-TABATA/MrkDiff"
DMG=".build/MrkDiff-$VERSION.dmg"
fail() { echo "× $1" >&2; exit 1; }
ok() { echo "✓ $1"; }

echo "== 事前検査（${TAG}）"

[ -z "$(git status --porcelain)" ] || fail "未コミットの変更がある。コミットしてから"
ok "作業ツリーはクリーン"

[ "$(git rev-parse --abbrev-ref HEAD)" = "main" ] || fail "main ブランチで実行すること"
git fetch -q origin main --tags
[ "$(git rev-parse HEAD)" = "$(git rev-parse origin/main)" ] || fail "origin/main と一致していない（push か pull が先）"
ok "main は origin/main と同じ"

if git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then fail "タグ $TAG はもうある。VERSION を上げること"; fi
ok "タグ $TAG は未使用"

NOTES="$(awk -v v="## $TAG " 'index($0, v)==1 {on=1; next} /^## /{on=0} on' CHANGELOG.md)"
[ -n "$(printf '%s' "$NOTES" | tr -d '[:space:]')" ] || fail "CHANGELOG.md に「## $TAG …」の節が無い（または空）"
ok "CHANGELOG に $TAG の節がある"

command -v gh >/dev/null || fail "gh が無い"
gh auth status >/dev/null 2>&1 || fail "gh にログインしていない（gh auth login）"
ok "gh は認証済み"

if [ "$PUBLISH" -eq 0 ]; then
  echo
  echo "事前検査は通った。本番は: SIGN_IDENTITY=<SHA-1> NOTARY_PROFILE=<名前> sh scripts/release.sh --publish"
  echo "（Apple へ送信し、タグと GitHub Release を作る。取り消しにくいので、実行前に docs/RELEASING.md を読むこと）"
  exit 0
fi

[ -n "${SIGN_IDENTITY:-}" ] && [ "$SIGN_IDENTITY" != "-" ] || fail "SIGN_IDENTITY が未設定（ad-hoc 署名の dmg は配らない）"
[ -n "${NOTARY_PROFILE:-}" ] || fail "NOTARY_PROFILE が未設定（公証しない dmg は配らない）"
ok "署名・公証の設定がある"

echo "== テスト"
if ! swift test > .build/release-test.log 2>&1; then
  tail -20 .build/release-test.log >&2
  fail "テストが通らない（全文: .build/release-test.log）"
fi
grep -E "Executed [0-9]+ tests" .build/release-test.log | tail -1

echo "== dmg の作成・署名・公証"
SIGN_IDENTITY="$SIGN_IDENTITY" NOTARY_PROFILE="$NOTARY_PROFILE" sh scripts/make_dmg.sh
[ -f "$DMG" ] || fail "dmg ができていない: $DMG"

# 公証済みでなければ配らない（make_dmg.sh も検査するが、配る直前にもう一度、独立に）
spctl -a -vvv -t install "$DMG" 2>&1 | grep -q "Notarized Developer ID" || fail "dmg が Notarized Developer ID として受け入れられない"
xcrun stapler validate "$DMG" >/dev/null || fail "dmg に公証チケットが焼かれていない"
ok "dmg は公証済み"

SHA="$(shasum -a 256 "$DMG" | cut -d' ' -f1)"
echo "sha256: $SHA"

echo "== タグと GitHub Release"
git tag "$TAG"
git push -q origin "$TAG"
printf '%s\n\nsha256: `%s`\n' "$NOTES" "$SHA" > .build/release-notes.md
gh release create "$TAG" "$DMG" -R "$REPO" --title "MrkDiff $VERSION" --notes-file .build/release-notes.md
rm -f .build/release-notes.md
ok "https://github.com/$REPO/releases/tag/$TAG"
