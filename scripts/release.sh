#!/bin/sh
# End-to-end MrkDiff Hex release. Without --publish this is a read-only preflight.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/release.conf"

VERSION="${1:-}"
MODE="${2:---check}"
case "$VERSION" in
    [0-9]*.[0-9]*.[0-9]*) ;;
    *) echo "usage: $0 <major.minor.patch> [--check|--prepare|--publish] [--skip-polar]" >&2; exit 2 ;;
esac
printf '%s' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || exit 2
case "$MODE" in --check|--prepare|--publish) ;; *) echo "unknown mode: $MODE" >&2; exit 2;; esac
SKIP_POLAR=0
[ "${3:-}" = "--skip-polar" ] && SKIP_POLAR=1

PUBLIC_ROOT="$(cd "$ROOT/$PUBLIC_REPOSITORY_PATH" && pwd)"
RELEASE_ROOT="$(cd "$ROOT/$RELEASE_REPOSITORY_PATH" && pwd)"
TAG="$PRODUCT_SLUG-v$VERSION"
SOURCE_TAG="v$VERSION"
ASSET="$ASSET_STEM-$VERSION.dmg"
DMG="$ROOT/.build/$PRODUCT_NAME-$VERSION.dmg"
PUBLISH_DMG="$ROOT/.build/$ASSET"

need() { command -v "$1" >/dev/null 2>&1 || { echo "required command not found: $1" >&2; exit 1; }; }
clean_repo() {
    repo="$1"
    [ -z "$(git -C "$repo" status --porcelain)" ] || {
        echo "working tree is not clean: $repo" >&2
        git -C "$repo" status --short >&2
        exit 1
    }
    [ "$(git -C "$repo" branch --show-current)" = "main" ] || {
        echo "not on main: $repo" >&2; exit 1
    }
}
main_repo() {
    repo="$1"
    [ "$(git -C "$repo" branch --show-current)" = "main" ] || {
        echo "not on main: $repo" >&2; exit 1
    }
}
release_notes() {
    awk -v version="$VERSION" '
        $0 ~ "^## v" version "([[:space:]]|$)" { found=1; next }
        found && /^## / { exit }
        found { print }
    ' "$ROOT/CHANGELOG.md"
}
generated_notes() {
    previous_tag="$(git -C "$ROOT" tag --list 'v[0-9]*' --sort=-version:refname | head -1)"
    if [ -n "$previous_tag" ]; then
        git -C "$ROOT" log "$previous_tag..HEAD" --format='- %s' -- Sources \
            | awk '!seen[$0]++'
    else
        git -C "$ROOT" log --format='- %s' -- Sources | awk '!seen[$0]++'
    fi
}
create_changelog_entry() {
    notes="$1"
    output="$(mktemp)"
    today="$(date '+%Y-%m-%d')"
    awk -v version="$VERSION" -v today="$today" -v notes="$notes" '
        BEGIN {
            while ((getline line < notes) > 0) body = body line ORS
            close(notes)
        }
        !inserted && /^## / {
            printf "## v%s — %s\n\n%s\n", version, today, body
            inserted=1
        }
        { print }
    ' "$ROOT/CHANGELOG.md" > "$output"
    mv "$output" "$ROOT/CHANGELOG.md"
}

for tool in git gh jq curl openssl swift xcrun codesign spctl; do need "$tool"; done
for repo in "$ROOT" "$PUBLIC_ROOT" "$RELEASE_ROOT"; do main_repo "$repo"; done
clean_repo "$PUBLIC_ROOT"
clean_repo "$RELEASE_ROOT"
security find-identity -v -p codesigning | grep -Fq "$SIGN_IDENTITY" || {
    echo "Developer ID certificate not found: $SIGN_IDENTITY" >&2; exit 1
}
xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null

if [ "$MODE" = "--check" ]; then
    echo "Preflight OK for $PRODUCT_NAME $VERSION"
    echo "Release notes will be generated from source commits since the previous version:"
    generated_notes
    echo "No files changed. Run '$0 $VERSION --publish' to release."
    exit 0
fi

if [ "$MODE" = "--prepare" ]; then
    sh "$ROOT/scripts/update_release_refs.sh" "$VERSION"
    echo "References prepared; review the changes. Nothing was published."
    exit 0
fi

if ! gh auth status -h github.com >/dev/null 2>&1; then
    echo ">> GitHub login"
    gh auth login --hostname github.com --git-protocol https --web
fi
[ -n "${POLAR_ACCESS_TOKEN:-}" ] || POLAR_ACCESS_TOKEN="$(security find-generic-password -w -a "$USER" -s "$POLAR_KEYCHAIN_SERVICE" 2>/dev/null || true)"
export POLAR_ACCESS_TOKEN
[ "$SKIP_POLAR" -eq 1 ] || [ -n "${POLAR_ACCESS_TOKEN:-}" ] || {
    echo "Polar token not found in the environment or Keychain service $POLAR_KEYCHAIN_SERVICE." >&2
    echo "Store it once with: security add-generic-password -U -a \"\$USER\" -s \"$POLAR_KEYCHAIN_SERVICE\" -w" >&2
    exit 1
}
git -C "$ROOT" rev-parse -q --verify "refs/tags/$SOURCE_TAG" >/dev/null 2>&1 && {
    echo "source tag already exists: $SOURCE_TAG" >&2; exit 1
}
gh release view "$TAG" --repo "$RELEASE_REPOSITORY" >/dev/null 2>&1 && {
    echo "GitHub release already exists: $TAG" >&2; exit 1
}

echo ">> Tests"
swift test --package-path "$ROOT"

if [ -n "$(git -C "$ROOT" status --porcelain)" ]; then
    echo ">> Commit application changes"
    git -C "$ROOT" add -A
    git -C "$ROOT" commit -m "$PRODUCT_NAME $VERSION の変更"
fi

notes_file="$(mktemp)"
trap 'rm -f "$notes_file"' EXIT HUP INT TERM
if grep -Eq "^## v$VERSION([[:space:]]|$)" "$ROOT/CHANGELOG.md"; then
    release_notes > "$notes_file"
else
    generated_notes > "$notes_file"
    [ -s "$notes_file" ] || printf '%s\n' '- Maintenance update' > "$notes_file"
    create_changelog_entry "$notes_file"
fi
[ -s "$notes_file" ] || { echo "release notes are empty" >&2; exit 1; }

echo ">> Release notes"
cat "$notes_file"

echo ">> Signed and notarized DMG"
SIGN_IDENTITY="$SIGN_IDENTITY" NOTARY_PROFILE="$NOTARY_PROFILE" VERSION="$VERSION" \
    sh "$ROOT/scripts/make_dmg.sh"
[ -f "$DMG" ] || { echo "DMG was not created: $DMG" >&2; exit 1; }
cp "$DMG" "$PUBLISH_DMG"

echo ">> Update version references"
sh "$ROOT/scripts/update_release_refs.sh" "$VERSION"

echo ">> Commit release metadata"
git -C "$ROOT" add VERSION README.md CHANGELOG.md scripts release.conf
git -C "$ROOT" commit -m "$PRODUCT_NAME $VERSION"
git -C "$PUBLIC_ROOT" add docs/MrkDiffHex.ja.html docs/MrkDiffHex.en.html
git -C "$PUBLIC_ROOT" commit -m "$PRODUCT_NAME $VERSION のダウンロード先を更新"
git -C "$RELEASE_ROOT" add README.md
git -C "$RELEASE_ROOT" commit -m "$PRODUCT_NAME $VERSION の配布先を更新"
git -C "$ROOT" tag -a "$SOURCE_TAG" -m "$PRODUCT_NAME $VERSION"

echo ">> Publish GitHub release and DMG"
gh release create "$TAG" "$PUBLISH_DMG" --repo "$RELEASE_REPOSITORY" \
    --title "$PRODUCT_NAME $VERSION" --notes-file "$notes_file"

if [ "$SKIP_POLAR" -eq 0 ]; then
    echo ">> Upload DMG to Polar"
    sh "$ROOT/scripts/upload_polar.sh" "$PUBLISH_DMG" "$VERSION"
else
    echo ">> Polar upload skipped"
fi

echo ">> Push source tag and all release metadata"
git -C "$ROOT" push origin main "$SOURCE_TAG"
git -C "$RELEASE_ROOT" push origin main
git -C "$PUBLIC_ROOT" push origin main

download_url="https://github.com/$RELEASE_REPOSITORY/releases/download/$TAG/$ASSET"
curl --fail --silent --show-error --location --range 0-0 --output /dev/null "$download_url"
echo "Released $PRODUCT_NAME $VERSION"
echo "$download_url"
