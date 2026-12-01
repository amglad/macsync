#!/bin/bash
# Builds macsync.app (menu bar only, LSUIElement) from the Swift package — no Xcode project needed.
#
#   scripts/build-app.sh            # release build → ./macsync.app
#   scripts/build-app.sh --install  # also copy to /Applications (replacing an older copy)
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT="$(pwd)"

# SwiftUI's macros (@State etc.) need the full Xcode toolchain, not just Command Line Tools.
# Use Xcode automatically if it's installed and xcode-select points elsewhere.
if [[ -z "${DEVELOPER_DIR:-}" ]] && [[ "$(xcode-select -p 2>/dev/null)" == *CommandLineTools* ]] \
    && [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

echo "==> swift build -c release"
swift build -c release --product MacSync
BIN="$(swift build -c release --product MacSync --show-bin-path)/MacSync"

APP="$ROOT/macsync.app"
VERSION="$(git describe --tags --always 2>/dev/null || echo 0.1)"

echo "==> Assembling $APP"
rm -rf "$APP" "$ROOT/MacSync.app"   # older builds used a capitalised name
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/macsync"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"   # made by scripts/make-icon.swift

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>             <string>macsync</string>
    <key>CFBundleDisplayName</key>      <string>macsync</string>
    <key>CFBundleIdentifier</key>       <string>com.mitchglad.MacSync</string>  <!-- unchanged so settings persist -->
    <key>CFBundleExecutable</key>       <string>macsync</string>
    <key>CFBundleIconFile</key>         <string>AppIcon</string>
    <key>CFBundlePackageType</key>      <string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key>          <string>${VERSION}</string>
    <key>LSMinimumSystemVersion</key>   <string>14.0</string>
    <key>LSUIElement</key>              <true/>
    <key>NSHighResolutionCapable</key>  <true/>
</dict>
</plist>
PLIST

# Ad-hoc sign so macOS will launch it locally (not notarized; this is a personal tool).
codesign --force --sign - "$APP" >/dev/null
echo "==> Built $APP"

if [[ "${1:-}" == "--install" ]]; then
    # Quit the running copy (older versions' process was called "MacSync").
    pkill -x MacSync 2>/dev/null || true
    pkill -x macsync 2>/dev/null || true
    for _ in 1 2 3 4 5 6 7 8 9 10; do
        pgrep -x MacSync >/dev/null || pgrep -x macsync >/dev/null || break
        sleep 0.3
    done
    # Remove the old copy so there's only one. (APFS is usually case-insensitive, so these
    # can be the same folder; removing both covers case-sensitive disks too.)
    rm -rf /Applications/MacSync.app /Applications/macsync.app
    cp -R "$APP" /Applications/
    echo "==> Installed /Applications/macsync.app"
    open /Applications/macsync.app
fi
