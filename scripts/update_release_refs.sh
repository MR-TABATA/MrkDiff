#!/bin/sh
# Update every public/private reference to a MrkDiff Hex release.
set -eu

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/release.conf"

VERSION="${1:-}"
case "$VERSION" in
    [0-9]*.[0-9]*.[0-9]*) ;;
    *) echo "usage: $0 <major.minor.patch>" >&2; exit 2 ;;
esac
printf '%s' "$VERSION" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+$' || {
    echo "version must be major.minor.patch: $VERSION" >&2
    exit 2
}

PUBLIC_ROOT="$(cd "$ROOT/$PUBLIC_REPOSITORY_PATH" && pwd)"
RELEASE_ROOT="$(cd "$ROOT/$RELEASE_REPOSITORY_PATH" && pwd)"
TAG="$PRODUCT_SLUG-v$VERSION"
ASSET="$ASSET_STEM-$VERSION.dmg"
URL="https://github.com/$RELEASE_REPOSITORY/releases/download/$TAG/$ASSET"

old_version="$(tr -d '[:space:]' < "$ROOT/VERSION")"
old_tag="$PRODUCT_SLUG-v$old_version"
old_asset="$ASSET_STEM-$old_version.dmg"

replace_file() {
    file="$1"
    perl -0pi -e "s/\\Q$old_tag\\E/$TAG/g; s/\\Q$old_asset\\E/$ASSET/g" "$file"
}

printf '%s\n' "$VERSION" > "$ROOT/VERSION"
replace_file "$ROOT/README.md"
replace_file "$PUBLIC_ROOT/docs/MrkDiffHex.ja.html"
replace_file "$PUBLIC_ROOT/docs/MrkDiffHex.en.html"
replace_file "$RELEASE_ROOT/README.md"

for file in \
    "$ROOT/README.md" \
    "$PUBLIC_ROOT/docs/MrkDiffHex.ja.html" \
    "$PUBLIC_ROOT/docs/MrkDiffHex.en.html" \
    "$RELEASE_ROOT/README.md"
do
    grep -Fq "$URL" "$file" || {
        echo "release URL was not updated in $file" >&2
        exit 1
    }
done

echo "Updated release references to $VERSION"
echo "$URL"
