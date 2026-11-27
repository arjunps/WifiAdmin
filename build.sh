#!/bin/zsh
# Builds "Wifi Admin.app" next to this script.
set -e
cd "$(dirname "$0")"
swift build -c release
APP="Wifi Admin.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/WifiAdmin "$APP/Contents/MacOS/WifiAdmin"
[ -f Icon/AppIcon.icns ] || Icon/make_icns.sh
cp Icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Wifi Admin</string>
  <key>CFBundleDisplayName</key><string>Wifi Admin</string>
  <key>CFBundleIdentifier</key><string>local.wifiadmin.app</string>
  <key>CFBundleExecutable</key><string>WifiAdmin</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSLocalNetworkUsageDescription</key><string>Wifi Admin scans your local network to tell you when new devices join.</string>
</dict></plist>
PLIST
codesign --force --deep -s - "$APP"
echo "Built $(pwd)/$APP"

# ./build.sh install  → replace the copy in /Applications and relaunch it
if [ "$1" = "install" ]; then
  pkill -x WifiAdmin 2>/dev/null || true
  rm -rf "/Applications/$APP"
  mv "$APP" "/Applications/$APP"
  open "/Applications/$APP"
  echo "Installed to /Applications/$APP"
fi
