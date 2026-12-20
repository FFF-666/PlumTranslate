#!/bin/sh
# Build 梅花翻译.app from main.swift and install it into /Applications (or ~/Applications).
#   ./build.sh                                            default icon (vector B)
#   ICON=../icons/current-pixel-B/AppIcon.icns ./build.sh  96-grid pixel B icon
set -e
cd "$(dirname "$0")"
ICON=${ICON:-AppIcon.icns}
DEST=/Applications
[ -w "$DEST" ] || { DEST="$HOME/Applications"; mkdir -p "$DEST"; }
APP="build/梅花翻译.app"
rm -rf build && mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc -O -parse-as-library -target arm64-apple-macos13 main.swift Dictation.swift Proofread.swift -o "$APP/Contents/MacOS/PlumTranslate"
cp Info.plist "$APP/Contents/Info.plist"
cp "$ICON" "$APP/Contents/Resources/AppIcon.icns"
# A fixed local identity keeps the Accessibility grant across rebuilds (ad-hoc changes every build).
# Override with SIGN_ID=...; falls back to ad-hoc when the identity is missing. See README「签名」.
SIGN_ID=${SIGN_ID:-"Plum Translate Local Signing"}
if security find-identity -p codesigning 2>/dev/null | grep -q "\"$SIGN_ID\""; then
  codesign --force --sign "$SIGN_ID" "$APP"
else
  echo "note: signing identity \"$SIGN_ID\" not found, using ad-hoc (Accessibility must be re-granted after each build)"
  codesign --force --sign - "$APP"
fi
rm -rf "$DEST/梅花翻译.app" && cp -R "$APP" "$DEST/"
touch "$DEST/梅花翻译.app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$DEST/梅花翻译.app" 2>/dev/null || true
rm -rf build
echo "installed: $DEST/梅花翻译.app"
