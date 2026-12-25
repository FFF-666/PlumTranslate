#!/bin/zsh
# 打一个只装 App 的 .pkg：安装到 /Applications/梅花转译.app，第一次打开时由 App
# 自己下载本地模型（app/ModelSetup.swift），所以安装包只有几 MB。
#
#   ./deploy/make-pkg.sh
#   SIGN_ID="Developer ID Application: …" SIGN_PKG_ID="Developer ID Installer: …" ./deploy/make-pkg.sh
#
# 输出：dist/梅花转译-<版本>.pkg 和 dist/梅花转译-<版本>.pkg.sha256
set -e
cd ${0:A:h:h}

NAME=梅花转译
OUT_NAME=${OUT_NAME:-$NAME}
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' app/Info.plist)
APP="app/build/$NAME.app"
OUT="dist/$OUT_NAME-$VERSION.pkg"

if pgrep -x PlumTranslate >/dev/null 2>&1; then
  echo "先退出正在运行的「$NAME」再打包。" >&2
  exit 1
fi

echo "== 1/4 编译 App（不装进 /Applications）"
NO_INSTALL=1 ./app/build.sh

echo "== 2/4 准备包内容：只有 App，模型第一次启动时下载"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/root/Applications" "$WORK/scripts"
COPYFILE_DISABLE=1 ditto --noextattr --noqtn "$APP" "$WORK/root/Applications/$NAME.app"
# 去掉 com.apple.provenance 等扩展属性，否则 pkgbuild 会在包里生成一堆 ._ AppleDouble 文件
xattr -cr "$WORK/root" 2>/dev/null || true

cat > "$WORK/scripts/postinstall" <<'EOF'
#!/bin/sh
# 让安装好的 App 立刻出现在 Spotlight / LaunchServices 里。
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister \
  -f "/Applications/梅花转译.app" >/dev/null 2>&1 || true
exit 0
EOF
chmod +x "$WORK/scripts/postinstall"

echo "== 3/4 pkgbuild + 产品标题"
COPYFILE_DISABLE=1 pkgbuild --root "$WORK/root" \
  --scripts "$WORK/scripts" \
  --identifier local.plum.translate.pkg \
  --version "$VERSION" \
  --install-location / \
  "$WORK/component.pkg"

cat > "$WORK/distribution.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
  <title>$NAME $VERSION</title>
  <options customize="never" require-scripts="false" hostArchitectures="arm64"/>
  <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
  <choices-outline>
    <line choice="default"/>
  </choices-outline>
  <choice id="default" visible="false">
    <pkg-ref id="local.plum.translate.pkg"/>
  </choice>
  <pkg-ref id="local.plum.translate.pkg" version="$VERSION" onConclusion="none">component.pkg</pkg-ref>
</installer-gui-script>
EOF

echo "== 4/4 productbuild"
mkdir -p dist
if [[ -n "$SIGN_PKG_ID" ]]; then
  productbuild --distribution "$WORK/distribution.xml" --package-path "$WORK" --sign "$SIGN_PKG_ID" "$OUT"
else
  productbuild --distribution "$WORK/distribution.xml" --package-path "$WORK" "$OUT"
fi
(cd dist && shasum -a 256 "$OUT_NAME-$VERSION.pkg" > "$OUT_NAME-$VERSION.pkg.sha256")

echo "built: $OUT"
echo "       $OUT.sha256"
echo "安装后第一次打开「$NAME」，App 会下载语音识别与翻译模型到 ~/models（约 8 GB）。"
