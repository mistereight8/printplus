#!/bin/bash
# Compila Print+.app (Intel + Apple Silicon) compatibile da macOS 10.14 Mojave.
# Richiede Xcode 26 o precedente: Xcode 27 non accetta più target sotto macOS 12.
set -euo pipefail
cd "$(dirname "$0")"

APP=PrintPlus          # nome dell'eseguibile
BUNDLE="Print+"        # nome dell'app nel Finder
OUT=build
rm -rf "$OUT"
mkdir -p "$OUT"

SDK=$(xcrun --sdk macosx --show-sdk-path)
SRC=(Sources/*.swift)

echo "== Xcode in uso =="
xcodebuild -version || true

echo "== Compilo Intel (x86_64, macOS 10.14) =="
xcrun swiftc -O -swift-version 5 -sdk "$SDK" -target x86_64-apple-macos10.14 \
  -o "$OUT/$APP-x86_64" "${SRC[@]}"

echo "== Compilo Apple Silicon (arm64, macOS 11) =="
xcrun swiftc -O -swift-version 5 -sdk "$SDK" -target arm64-apple-macos11.0 \
  -o "$OUT/$APP-arm64" "${SRC[@]}"

APPDIR="$OUT/$BUNDLE.app"
mkdir -p "$APPDIR/Contents/MacOS" "$APPDIR/Contents/Resources"
lipo -create -output "$APPDIR/Contents/MacOS/$APP" "$OUT/$APP-x86_64" "$OUT/$APP-arm64"
cp Resources/Info.plist "$APPDIR/Contents/Info.plist"
cp Resources/ui.html "$APPDIR/Contents/Resources/ui.html"
cp Resources/Logo-*.png "$APPDIR/Contents/Resources/"
cp Resources/art/art-*.jpg "$APPDIR/Contents/Resources/"
# numero di versione = numero della compilazione su GitHub (la release v5.0.N)
BUILD_N="${GITHUB_RUN_NUMBER:-0}"
plutil -replace CFBundleVersion -string "$BUILD_N" "$APPDIR/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "5.0.$BUILD_N" "$APPDIR/Contents/Info.plist"

ICONSET="$OUT/AppIcon.iconset"
mkdir -p "$ICONSET"
for s in 16 32 128 256 512; do
  sips -z $s $s Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) Resources/AppIcon.png --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APPDIR/Contents/Resources/AppIcon.icns"

# loghi anche per l'autotest (Bundle.main) — già copiati sopra
# Firma "ad hoc" (senza account sviluppatore): necessaria su Apple Silicon
codesign --force --deep --sign - "$APPDIR"
codesign --verify --verbose "$APPDIR"

lipo -info "$APPDIR/Contents/MacOS/$APP"
(cd "$OUT" && ditto -c -k --keepParent "$BUNDLE.app" "$APP.zip")
echo "OK: $OUT/$APP.zip"
