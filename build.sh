#!/bin/sh
# Builds FritzMeter.app (universal: Apple silicon + Intel) and installs it to ~/Applications.
set -e
cd "$(dirname "$0")"
APP=build/FritzMeter.app
rm -rf build && mkdir -p "$APP/Contents/MacOS"
swiftc -O -target arm64-apple-macos13 -o build/fm-arm64 main.swift
swiftc -O -target x86_64-apple-macos13 -o build/fm-x86_64 main.swift
lipo -create build/fm-arm64 build/fm-x86_64 -output "$APP/Contents/MacOS/FritzMeter"
# App icon from assets/icon-1024.png (regenerate it with: swift assets/make_icon.swift assets/icon-1024.png)
mkdir -p "$APP/Contents/Resources" build/AppIcon.iconset
for px in 16 32 128 256 512; do
  sips -z $px $px assets/icon-1024.png --out build/AppIcon.iconset/icon_${px}x${px}.png >/dev/null
  sips -z $((px*2)) $((px*2)) assets/icon-1024.png --out build/AppIcon.iconset/icon_${px}x${px}@2x.png >/dev/null
done
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>FritzMeter</string>
<key>CFBundleIdentifier</key><string>io.github.cr34l.fritzmeter</string>
<key>CFBundleExecutable</key><string>FritzMeter</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleShortVersionString</key><string>1.1.0</string>
<key>LSUIElement</key><true/>
<key>NSLocalNetworkUsageDescription</key><string>FritzMeter reads the current internet up/download rate from your FRITZ!Box in the local network.</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
mkdir -p ~/Applications
pkill -x FritzMeter 2>/dev/null || true
rm -rf ~/Applications/FritzMeter.app && cp -R "$APP" ~/Applications/
open ~/Applications/FritzMeter.app
echo "installed ~/Applications/FritzMeter.app"
