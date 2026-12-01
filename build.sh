#!/bin/sh
# Builds FritzMeter.app (universal: Apple silicon + Intel) and installs it to ~/Applications.
set -e
cd "$(dirname "$0")"
APP=build/FritzMeter.app
rm -rf build && mkdir -p "$APP/Contents/MacOS"
swiftc -O -target arm64-apple-macos13 -o build/fm-arm64 main.swift
swiftc -O -target x86_64-apple-macos13 -o build/fm-x86_64 main.swift
lipo -create build/fm-arm64 build/fm-x86_64 -output "$APP/Contents/MacOS/FritzMeter"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>FritzMeter</string>
<key>CFBundleIdentifier</key><string>io.github.cr34l.fritzmeter</string>
<key>CFBundleExecutable</key><string>FritzMeter</string>
<key>CFBundlePackageType</key><string>APPL</string>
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
