#!/bin/zsh
# Builds NativeTube.app into ./build (pass --install to also copy it to /Applications).
set -euo pipefail
cd "${0:A:h}/.."

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)"
APP="build/NativeTube.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/NativeTube" "$APP/Contents/MacOS/NativeTube"
cp Sources/NativeTube/Resources/engine.js "$APP/Contents/Resources/engine.js"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>NativeTube</string>
  <key>CFBundleDisplayName</key><string>NativeTube</string>
  <key>CFBundleIdentifier</key><string>local.nativetube</string>
  <key>CFBundleExecutable</key><string>NativeTube</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>$(git rev-list --count HEAD 2>/dev/null || echo 1)</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.entertainment</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

codesign --force --sign - "$APP" >/dev/null
echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  rm -rf /Applications/NativeTube.app
  cp -R "$APP" /Applications/
  echo "Installed to /Applications/NativeTube.app"
fi
