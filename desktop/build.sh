#!/usr/bin/env bash
# build.sh — unsigned local builds of the desktop preview (t-2453) into desktop/bin/:
#   bin/canon.app        macOS bundle (a bare binary opened from Finder runs inside Terminal, with Terminal's PATH)
#   bin/canon-desktop.exe Windows 11, no console window, the canon icon in its resources
# Icons come from build/ (rendered from the Cockpit logo); the Windows resource file needs the wails3 tool at go.mod's Wails version (go run fetches it).
# Usage: desktop/build.sh [mac|windows|all]   (default: all; mac needs a Mac with Xcode command-line tools)
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
target="${1:-all}"
mkdir -p bin
# One version for canon and the app (as Herdr and VS Code do): canon's VERSION plus the commit, '-dirty' when desktop/ has
# uncommitted changes. Shown in the macOS About box and the exe's Properties (the tray line names the installed canon, t-29e6).
version="$(tr -d '[:space:]' < ../VERSION)"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "build.sh: ../VERSION is not x.y.z: $version" >&2; exit 1; }
commit="$(git rev-parse --short HEAD)"
git diff --quiet HEAD -- . || commit="$commit-dirty"
ldflags="-X main.version=$version"
# t-e37c: the wails3 tool matches the module's pinned Wails (go.mod's require line), so a pin bump moves the tool with it
wails="$(awk '{ for (i = 1; i < NF; i++) if ($i == "github.com/wailsapp/wails/v3") { print $(i + 1); exit } }' go.mod)"
[[ "$wails" =~ ^v3\.[0-9]+\.[0-9]+$ ]] || { echo "build.sh: go.mod does not pin github.com/wailsapp/wails/v3 to a release (found '$wails')" >&2; exit 1; }

if [[ "$target" == mac || "$target" == all ]]; then
  app=bin/canon.app
  rm -rf "$app"; mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
  cp build/darwin/icon.icns "$app/Contents/Resources/icon.icns"
  MACOSX_DEPLOYMENT_TARGET=13.0 CGO_CFLAGS=-mmacosx-version-min=13.0 CGO_LDFLAGS=-mmacosx-version-min=13.0 CGO_ENABLED=1 go build -ldflags "$ldflags" -o "$app/Contents/MacOS/canon-desktop" .
  cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>canon</string>
  <key>CFBundleIdentifier</key><string>dev.getcanon.desktop.preview</string>
  <key>CFBundleExecutable</key><string>canon-desktop</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>icon</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$commit</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
  echo "built $app"
fi

if [[ "$target" == windows || "$target" == all ]]; then
  syso=rsrc_windows_amd64.syso   # the exe's icon and manifest; built here, never committed
  info="$(mktemp)"
  trap 'rm -f "$syso" "$info"' EXIT
  cat > "$info" <<JSON
{"fixed": {"file_version": "$version.0", "product_version": "$version.0"},
 "info": {"0409": {"FileVersion": "$version ($commit)", "ProductVersion": "$version", "ProductName": "canon",
  "FileDescription": "canon desktop", "CompanyName": "canon"}}}
JSON
  go run "github.com/wailsapp/wails/v3/cmd/wails3@$wails" generate syso -arch amd64 \
    -icon build/windows/icon.ico -manifest build/windows/canon.exe.manifest -info "$info" -out "$syso" >/dev/null
  GOOS=windows GOARCH=amd64 go build -ldflags "-H windowsgui $ldflags" -o bin/canon-desktop.exe .
  echo "built bin/canon-desktop.exe"
fi
