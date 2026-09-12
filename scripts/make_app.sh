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
VERSION="${VERSION:-0.1.0}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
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

codesign --force --sign "$SIGN_IDENTITY" --deep "$APP" >/dev/null 2>&1 || true
echo "$APP"
