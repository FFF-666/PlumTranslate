#!/bin/sh
set -eu
cd "$(dirname "$0")"

VERSION=${VERSION:-2.5.0}
OUT_DIR="../dist"
mkdir -p build assets "$OUT_DIR"

if [ -f /tmp/win-icons/plum.ico ] && [ ! -f assets/plum.ico ]; then
  cp /tmp/win-icons/plum.ico assets/plum.ico
fi

echo "== 1/4 Go tests (host)"
go test -v ./...

echo "== 2/4 Cross-compile Windows x64 (-H=windowsgui)"
GOOS=windows GOARCH=amd64 go vet -unsafeptr=false ./...
GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags "-s -w -H=windowsgui" -o build/PlumTranslate.exe .

echo "== 3/4 Package portable ZIP"
PORTABLE="$OUT_DIR/PlumTranslate-$VERSION-windows-x64.zip"
rm -f "$PORTABLE"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/PlumTranslate"
cp build/PlumTranslate.exe assets/plum.ico README-WINDOWS.txt "$STAGE/PlumTranslate/"
cp ../LICENSE "$STAGE/PlumTranslate/LICENSE.txt"
(cd "$STAGE" && zip -rq "$OLDPWD/$PORTABLE" PlumTranslate)

echo "== 4/4 Build NSIS installer"
SETUP="$OUT_DIR/PlumTranslate-$VERSION-windows-x64-setup.exe"
rm -f "$SETUP"
makensis -DOUT_FILE="$SETUP" installer.nsi

(cd "$OUT_DIR" && shasum -a 256 "PlumTranslate-$VERSION-windows-x64-setup.exe" "PlumTranslate-$VERSION-windows-x64.zip" > "PlumTranslate-$VERSION-windows-x64.SHA256SUMS.txt")
ls -lh "$PORTABLE" "$SETUP"
cat "$OUT_DIR/PlumTranslate-$VERSION-windows-x64.SHA256SUMS.txt"
