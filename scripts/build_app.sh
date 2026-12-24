#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/DroidMirror.app"
BUNDLE_ADB=false
MAKE_DMG=false
MAKE_ZIP=false

for arg in "$@"; do
  case "$arg" in
    --bundle-adb) BUNDLE_ADB=true ;;
    --dmg) MAKE_DMG=true ;;
    --zip) MAKE_ZIP=true ;;
  esac
done

echo "▸ Compilando DroidMirror (release)..."
swift build --disable-sandbox --package-path "$ROOT_DIR" -c release

BIN_PATH="$ROOT_DIR/.build/release/DroidMirror"
RES_BUNDLE="$ROOT_DIR/.build/release/DroidMirror_DroidMirror.bundle"

echo "▸ Creando DroidMirror.app en $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources/bin"

cp "$BIN_PATH" "$APP_BUNDLE/Contents/MacOS/DroidMirror"
cp "$ROOT_DIR/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$ROOT_DIR/Resources/scrcpy-server" "$APP_BUNDLE/Contents/Resources/scrcpy-server"
cp "$ROOT_DIR/Resources/scrcpy-version.txt" "$APP_BUNDLE/Contents/Resources/scrcpy-version.txt"
if [ -f "$ROOT_DIR/Resources/AppIcon.icns" ]; then
  cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi

if [ -d "$RES_BUNDLE" ]; then
  cp -R "$RES_BUNDLE" "$APP_BUNDLE/Contents/Resources/"
fi

if [ "$BUNDLE_ADB" = true ]; then
  ADB_SRC="$(command -v adb || true)"
  if [ -n "$ADB_SRC" ]; then
    echo "▸ Empaquetando adb desde $ADB_SRC..."
    cp "$ADB_SRC" "$APP_BUNDLE/Contents/Resources/bin/adb"
    chmod +x "$APP_BUNDLE/Contents/Resources/bin/adb"
  else
    echo "⚠ No se encontró adb en PATH para empaquetar."
  fi
fi

echo "▸ Firmando ad-hoc DroidMirror.app..."
codesign --force --deep --sign - "$APP_BUNDLE"

if [ "$MAKE_ZIP" = true ]; then
  ZIP_PATH="$DIST_DIR/DroidMirror-macOS.zip"
  rm -f "$ZIP_PATH"
  echo "▸ Generando $ZIP_PATH..."
  ditto -c -k --keepParent "$APP_BUNDLE" "$ZIP_PATH"
fi

if [ "$MAKE_DMG" = true ]; then
  DMG_PATH="$DIST_DIR/DroidMirror.dmg"
  rm -f "$DMG_PATH"
  echo "▸ Generando $DMG_PATH..."
  hdiutil create -volname "DroidMirror" -srcfolder "$APP_BUNDLE" -ov -format UDZO "$DMG_PATH"
fi

echo "✓ Listo: $APP_BUNDLE"
