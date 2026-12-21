#!/bin/bash
# Builds DriveIgnore.app from source. Pass --install to copy it to /Applications and launch it.
set -euo pipefail

cd "$(dirname "$0")"
APP_NAME="DriveIgnore"
VERSION="${VERSION:-1.0.0}"
BUNDLE_ID="${BUNDLE_ID:-com.obey24.driveignore}"
BUILD_NUMBER="$(date +%Y%m%d%H%M)"
DIST="$PWD/dist"
BUNDLE="$DIST/$APP_NAME.app"

if ! command -v swift >/dev/null 2>&1; then
  echo "Swift is missing. Install Xcode or run: xcode-select --install"
  exit 1
fi

echo "[1/4] Compiling (release)"
swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/$APP_NAME"

echo "[2/4] Assembling $APP_NAME.app"
rm -rf "$BUNDLE"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"
cp "$BIN" "$BUNDLE/Contents/MacOS/$APP_NAME"
cat > "$BUNDLE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key><string>15.0</string>
    <key>LSUIElement</key><true/>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

echo "[3/4] Signing (ad hoc)"
xattr -cr "$BUNDLE"
codesign --force --sign - --options runtime "$BUNDLE"

if [[ "${1:-}" == "--install" ]]; then
  echo "[4/4] Installing"
  TARGET="/Applications"
  [[ -w "$TARGET" ]] || { TARGET="$HOME/Applications"; mkdir -p "$TARGET"; }
  pkill -x "$APP_NAME" 2>/dev/null || true
  sleep 0.5
  rm -rf "$TARGET/$APP_NAME.app"
  cp -R "$BUNDLE" "$TARGET/"
  open "$TARGET/$APP_NAME.app"
  echo "Installed $TARGET/$APP_NAME.app. Look for the cloud icon in the menu bar."
else
  echo "[4/4] Built $BUNDLE"
fi
