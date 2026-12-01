#!/usr/bin/env bash
# build.sh — unsigned local builds of the desktop preview (t-2453) into desktop/bin/:
#   bin/canon.app        macOS bundle (a bare binary opened from Finder runs inside Terminal, with Terminal's PATH)
#   bin/canon-desktop.exe Windows 11, no console window
# Usage: desktop/build.sh [mac|windows|all]   (default: all; mac needs a Mac with Xcode command-line tools)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
target="${1:-all}"
mkdir -p bin

if [[ "$target" == mac || "$target" == all ]]; then
  app=bin/canon.app
  rm -rf "$app"; mkdir -p "$app/Contents/MacOS"
  MACOSX_DEPLOYMENT_TARGET=13.0 CGO_CFLAGS=-mmacosx-version-min=13.0 CGO_LDFLAGS=-mmacosx-version-min=13.0 CGO_ENABLED=1 go build -o "$app/Contents/MacOS/canon-desktop" .
  cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>canon</string>
  <key>CFBundleIdentifier</key><string>dev.getcanon.desktop.preview</string>
  <key>CFBundleExecutable</key><string>canon-desktop</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.0.1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
  echo "built $app"
fi

if [[ "$target" == windows || "$target" == all ]]; then
  GOOS=windows GOARCH=amd64 go build -ldflags "-H windowsgui" -o bin/canon-desktop.exe .
  echo "built bin/canon-desktop.exe"
fi
