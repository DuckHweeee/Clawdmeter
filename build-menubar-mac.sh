#!/bin/bash
# Builds the Clawdmeter menu bar utility (macOS) and optionally makes it start
# at login.
#
# A tiny NSStatusItem app that reads the daemon's payload and shows Claude usage
# in the menu bar. Compiled with the Command Line Tools' swiftc — no Xcode.
#
#   ./build-menubar-mac.sh              # -> dist/Clawdmeter Bar.app
#   ./build-menubar-mac.sh --install    # + ~/Applications + start at login
#
# Login is handled with a LaunchAgent rather than SMAppService, which needs
# macOS 13; this works on Monterey too.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$SCRIPT_DIR/dist/Clawdmeter Bar.app"
LABEL="com.user.clawdmeter.menubar"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

command -v swiftc >/dev/null || { echo "error: swiftc not found (xcode-select --install)"; exit 1; }

echo "[1/4] Compiling..."
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -framework Cocoa \
    -o "$APP/Contents/MacOS/ClawdmeterBar" \
    "$SCRIPT_DIR/macos/ClawdmeterBar.swift" "$SCRIPT_DIR/macos/main.swift"

echo "[2/4] Icons..."
# @2x pixels for an 18pt menu bar slot; the art is 24x21 cells so this lands at
# 1 px per cell — native pixel-art resolution, no resampling mush.
node "$SCRIPT_DIR/tools/make_app_icon.js" --menubar "$APP/Contents/Resources/menubar.png" 36 >/dev/null
ICONSET="$(mktemp -d)/ClawdmeterBar.iconset"
node "$SCRIPT_DIR/tools/make_app_icon.js" "$ICONSET" >/dev/null
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/ClawdmeterBar.icns"

echo "[3/4] Info.plist..."
cat > "$APP/Contents/Info.plist" <<'PLIST_EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>Clawdmeter Bar</string>
    <key>CFBundleDisplayName</key>     <string>Clawdmeter Bar</string>
    <key>CFBundleExecutable</key>      <string>ClawdmeterBar</string>
    <key>CFBundleIdentifier</key>      <string>com.user.clawdmeter.menubar</string>
    <key>CFBundleIconFile</key>        <string>ClawdmeterBar</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>CFBundleShortVersionString</key> <string>1.0</string>
    <key>CFBundleVersion</key>         <string>1</string>
    <key>NSHighResolutionCapable</key> <true/>
    <key>LSMinimumSystemVersion</key>  <string>11.0</string>
    <key>LSUIElement</key>             <true/>
</dict>
PLIST_EOF
echo '</plist>' >> "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
codesign --force --deep --sign - "$APP" 2>/dev/null || echo "  (codesign skipped)"

echo "[4/4] Done building."
if [ "${1:-}" = "--install" ]; then
    mkdir -p "$HOME/Applications"
    # Replace a running copy cleanly.
    launchctl unload "$PLIST" 2>/dev/null || true
    pkill -f "Clawdmeter Bar.app/Contents/MacOS/ClawdmeterBar" 2>/dev/null || true
    rm -rf "$HOME/Applications/Clawdmeter Bar.app"
    cp -R "$APP" "$HOME/Applications/"

    mkdir -p "$HOME/Library/LaunchAgents"
    cat > "$PLIST" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$HOME/Applications/Clawdmeter Bar.app/Contents/MacOS/ClawdmeterBar</string>
    </array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key>
    <dict><key>SuccessfulExit</key><false/></dict>
    <key>ThrottleInterval</key><integer>10</integer>
</dict>
</plist>
PLIST_EOF
    plutil -lint "$PLIST" >/dev/null
    launchctl load -w "$PLIST"
    echo ""
    echo "Installed: ~/Applications/Clawdmeter Bar.app"
    echo "Starts at login (LaunchAgent $LABEL)."
    echo "To stop autostart:  launchctl unload -w \"$PLIST\" && rm \"$PLIST\""
else
    echo ""
    echo "  $APP"
    echo "  ./build-menubar-mac.sh --install   # to install + start at login"
fi
