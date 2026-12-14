#!/bin/zsh
# Builds ClaudeUsage.app and installs it in ~/Applications
set -e
cd "$(dirname "$0")"
APP=ClaudeUsage.app
rm -rf $APP && mkdir -p $APP/Contents/MacOS
swiftc -O -o $APP/Contents/MacOS/ClaudeUsage main.swift MenuBarPin.swift -framework AppKit -framework Security
cat > $APP/Contents/Info.plist <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>ClaudeUsage</string>
<key>CFBundleIdentifier</key><string>com.local.claudeusage</string>
<key>CFBundleExecutable</key><string>ClaudeUsage</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
PL
codesign --force --sign - $APP
mkdir -p ~/Applications && rm -rf ~/Applications/$APP && cp -R $APP ~/Applications/
echo "Installed ~/Applications/$APP"
