#!/bin/zsh
# Builds a coin price gadget and installs it in ~/Applications.
#   ./build.sh btc → BTCPrice.app    ./build.sh eth → ETHPrice.app    ./build.sh tqqq → TQQQPrice.app
# Menu bar order (left → right): TQQQ, ETH, BTC, Claude.
set -e
cd "$(dirname "$0")"
COIN=${1:-btc}
case $COIN in
  btc) NAME=BTCPrice; SYM=BTCUSDT; GLYPH="₿"; COLOR=".systemOrange"; STEP=500; LEFT='["com.local.ethprice"]' ;;
  eth) NAME=ETHPrice; SYM=ETHUSDT; GLYPH="Ξ"; COLOR="NSColor(srgbRed: 0.55, green: 0.6, blue: 1, alpha: 1)"; STEP=10; LEFT='[]' ;;
  tqqq) NAME=TQQQPrice; SYM=TQQQ; GLYPH="TQQQ"; COLOR=".labelColor"; STEP=0; LEFT='[]' ;;
  *) echo "usage: $0 btc|eth|tqqq"; exit 1 ;;
esac
BID=com.local.${COIN}price
cat > Coin.swift <<SW
import AppKit
let kSym = "$SYM", kGlyph = "$GLYPH", kBundle = "$BID"
let kGlyphColor: NSColor = $COLOR
let kStep: Double = $STEP
let kStock = $( [ $COIN = tqqq ] && echo true || echo false )
/// Gadgets allowed to sit left of this one.
let kLeftOf: [String] = $LEFT
SW
APP=$NAME.app
rm -rf $APP && mkdir -p $APP/Contents/MacOS
swiftc -O -o $APP/Contents/MacOS/$NAME main.swift Coin.swift -framework AppKit
cat > $APP/Contents/Info.plist <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleName</key><string>$NAME</string>
<key>CFBundleIdentifier</key><string>$BID</string>
<key>CFBundleExecutable</key><string>$NAME</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>1.0</string>
<key>LSUIElement</key><true/>
<key>LSMinimumSystemVersion</key><string>13.0</string>
</dict></plist>
PL
codesign --force --sign - $APP
mkdir -p ~/Applications && rm -rf ~/Applications/$APP && cp -R $APP ~/Applications/
echo "Installed ~/Applications/$APP"
