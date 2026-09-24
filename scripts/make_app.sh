#!/bin/sh
# 「MrkDiff Hex.app」を作る。
#
#   sh scripts/make_app.sh [debug|release]
#   SIGN_IDENTITY=<SHA-1> sh scripts/make_app.sh release   # 正式署名（証明書は MrEditor と同じ）
#
# MrEditor の scripts/make_app.sh と同じ形。resource bundle（MrDiffCore の Localizable.strings）
# を Resources に同梱する ── 無いと Bundle.module が落ちる（mrdiff の配布と同じ穴）。
set -e

CONFIG="${1:-debug}"
APP_NAME="${APP_NAME:-MrkDiff Hex}"
BUNDLE_ID="${BUNDLE_ID:-com.aaedit.MrkDiff}"
EXECUTABLE="MrkDiff"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${VERSION:-$(tr -d '[:space:]' < "$ROOT/VERSION")}"
ICON="$ROOT/art/AppIcon.icns"
BINDIR="$ROOT/.build/$CONFIG"
BIN="$BINDIR/$EXECUTABLE"
OUTDIR="${OUTDIR:-$ROOT/.build}"
APP="$OUTDIR/$APP_NAME.app"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

if [ ! -f "$BIN" ]; then
    echo "バイナリが見つかりません: $BIN (先に swift build -c $CONFIG)" >&2
    exit 1
fi
if [ ! -f "$ICON" ] && command -v rsvg-convert >/dev/null 2>&1; then
    sh "$ROOT/scripts/make_icon.sh" >/dev/null
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$EXECUTABLE"
for b in "$BINDIR"/*.bundle; do
    [ -d "$b" ] && cp -R "$b" "$APP/Contents/Resources/"
done
[ -f "$ICON" ] && cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>
    <string>$APP_NAME</string>
    <key>CFBundleDisplayName</key>
    <string>$APP_NAME</string>
    <key>CFBundleIdentifier</key>
    <string>$BUNDLE_ID</string>
    <key>CFBundleExecutable</key>
    <string>$EXECUTABLE</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleVersion</key>
    <string>$VERSION</string>
    <key>CFBundleShortVersionString</key>
    <string>$VERSION</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleLocalizations</key>
    <array>
        <string>en</string>
        <string>ja</string>
    </array>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHumanReadableCopyright</key>
    <string>© 2026 TABATA Hitoshi. All rights reserved.</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.developer-tools</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <!-- Finder の「このアプリケーションで開く」に出す。どんなファイルでも比べる対象なので public.data。
         Alternate ＝ 既定アプリは奪わないが候補には出る。 -->
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Any file</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>public.data</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

# ---------------------------------------------------------------------------
# コード署名。**これを省くと、ダウンロードした他の Mac でアプリがクラッシュする**
# （MrEditor の scripts/make_app.sh と同じ理由・同じ注記）。
#
# Swift のリンカは実行バイナリを ad-hoc 署名する（flags: adhoc,linker-signed）が、
# バンドルにリソース署名（Contents/_CodeSignature/CodeResources）が無いまま .app へ
# コピーすると署名が矛盾する。開発機は quarantine が付かず気づけないが、
# ダウンロードした Mac では AMFI がここで落として「予期しない理由で終了しました」になる。
if [ "$SIGN_IDENTITY" = "-" ]; then
    codesign --force --deep --sign - "$APP"
else
    # 正式署名では入れ子から順に署名し、hardened runtime を有効にする（公証の要件）。
    for b in "$APP/Contents/Resources"/*.bundle; do
        [ -d "$b" ] && codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$b"
    done
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi

# 署名が矛盾していないことを必ず確かめる（矛盾したまま配ると他機でクラッシュする）。
codesign --verify --deep --strict "$APP"

echo "$APP"
