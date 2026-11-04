#!/bin/zsh
# Builds StorageBar.app into ~/Applications and (re)starts it.
set -e
cd "${0:A:h}"
APP="$HOME/Applications/StorageBar.app"
mkdir -p "$APP/Contents/MacOS"
swiftc -O -swift-version 5 -target arm64-apple-macosx15.0 *.swift -o "$APP/Contents/MacOS/StorageBar" -framework AppKit -framework IOKit
cp Info.plist "$APP/Contents/Info.plist"
mkdir -p "$APP/Contents/Resources"
cp AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
touch "$APP"   # make Finder/Spotlight pick up icon changes
codesign --force --sign - "$APP"
pkill -x StorageBar 2>/dev/null || true
open "$APP"
echo "Built and launched $APP"
