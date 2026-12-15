#!/bin/bash
# Builds the real macOS widget (WidgetKit) — the one you add from "Edit Widgets"
# onto the desktop or Notification Center.
#
# Unlike the menu bar utility, a widget cannot be a loose binary: macOS only
# discovers a widget through an .appex nested in a containing app, so this
# builds both and nests them. No .xcodeproj — swiftc plus a hand-laid bundle,
# same approach as build-menubar-mac.sh — but it does need the full Xcode SDK
# (WidgetKit) and macOS 14+ for desktop widgets.
#
#   ./build-native-widget-mac.sh              # -> dist/Clawdmeter Widget.app
#   ./build-native-widget-mac.sh --install    # + ~/Applications + launch + login agent
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC="$SCRIPT_DIR/macos/widget"
APP="$SCRIPT_DIR/dist/Clawdmeter Widget.app"
APPEX="$APP/Contents/PlugIns/ClawdmeterWidget.appex"
HOST_ID="com.user.clawdmeter.widgethost"
EXT_ID="$HOST_ID.widget"
LABEL="com.user.clawdmeter.widgethost"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
TARGET="arm64-apple-macos14.0"   # desktop widgets are Sonoma+

command -v node >/dev/null || { echo "error: node not found (needed for the mascot art)"; exit 1; }
[ -d /Applications/Xcode.app ] || { echo "error: full Xcode required for the WidgetKit SDK"; exit 1; }
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
SDK="$(xcrun --sdk macosx --show-sdk-path)"
SDK_VER="$(xcrun --sdk macosx --show-sdk-version)"

case "$(uname -m)" in
    arm64) ;;
    x86_64) TARGET="x86_64-apple-macos14.0" ;;
esac

echo "[1/6] Compiling the widget extension..."
rm -rf "$APP"
mkdir -p "$APPEX/Contents/MacOS" "$APPEX/Contents/Resources"
# Two flags Xcode sets for app extensions that swiftc does not, and the widget
# will not run without the second: the entry point must be _NSExtensionMain, not
# Swift's own main. With Swift's main the process starts, WidgetKit resolves the
# bundle and then simply returns — chronod logs "connection ... was invalidated"
# and the widget never appears in the gallery. (-parse-as-library because the
# code's entry is @main on the WidgetBundle rather than top-level statements.)
xcrun swiftc -O -target "$TARGET" -sdk "$SDK" -parse-as-library \
    -application-extension -Xlinker -e -Xlinker _NSExtensionMain \
    -framework WidgetKit -framework SwiftUI -framework AppKit \
    -o "$APPEX/Contents/MacOS/ClawdmeterWidget" \
    "$SRC/Shared.swift" "$SRC/WidgetViews.swift" "$SRC/WidgetMain.swift"

echo "[2/6] Compiling the host app..."
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
xcrun swiftc -O -target "$TARGET" -sdk "$SDK" \
    -framework WidgetKit -framework SwiftUI -framework AppKit \
    -o "$APP/Contents/MacOS/ClawdmeterWidgetHost" \
    "$SRC/Shared.swift" "$SRC/WidgetViews.swift" \
    "$SRC/host/HostApp.swift" "$SRC/host/main.swift"

echo "[3/6] Art..."
# Pixel art at 1 px per cell scaled up by an integer factor — the widget draws it
# with .interpolation(.none), so it stays crisp.
node "$SCRIPT_DIR/tools/make_app_icon.js" --menubar "$APPEX/Contents/Resources/clawd.png" 128 >/dev/null
cp "$APPEX/Contents/Resources/clawd.png" "$APP/Contents/Resources/clawd.png"
# Animation frames: one PNG per frame, because a widget steps through timeline
# entries instead of running a loop.
node "$SCRIPT_DIR/tools/make_widget_frames.js" "$APPEX/Contents/Resources" 8 >/dev/null
ICONSET="$(mktemp -d)/ClawdmeterWidget.iconset"
node "$SCRIPT_DIR/tools/make_app_icon.js" "$ICONSET" >/dev/null
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/ClawdmeterWidget.icns"

echo "[4/6] Info.plists..."
cat > "$APPEX/Contents/Info.plist" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>Clawdmeter</string>
    <key>CFBundleDisplayName</key>     <string>Clawdmeter</string>
    <key>CFBundleExecutable</key>      <string>ClawdmeterWidget</string>
    <key>CFBundleIdentifier</key>      <string>$EXT_ID</string>
    <key>CFBundlePackageType</key>     <string>XPC!</string>
    <key>CFBundleShortVersionString</key> <string>1.0</string>
    <key>CFBundleVersion</key>         <string>1</string>
    <key>CFBundleInfoDictionaryVersion</key> <string>6.0</string>
    <key>CFBundleDevelopmentRegion</key> <string>en</string>
    <key>CFBundleSupportedPlatforms</key> <array><string>MacOSX</string></array>
    <key>DTPlatformName</key>          <string>macosx</string>
    <key>DTSDKName</key>               <string>macosx$SDK_VER</string>
    <key>DTPlatformVersion</key>       <string>$SDK_VER</string>
    <key>LSMinimumSystemVersion</key>  <string>14.0</string>
    <key>NSExtension</key>
    <dict>
        <key>NSExtensionPointIdentifier</key> <string>com.apple.widgetkit-extension</string>
    </dict>
</dict>
</plist>
PLIST_EOF

cat > "$APP/Contents/Info.plist" <<PLIST_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>Clawdmeter Widget</string>
    <key>CFBundleDisplayName</key>     <string>Clawdmeter Widget</string>
    <key>CFBundleExecutable</key>      <string>ClawdmeterWidgetHost</string>
    <key>CFBundleIdentifier</key>      <string>$HOST_ID</string>
    <key>CFBundleIconFile</key>        <string>ClawdmeterWidget</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>CFBundleShortVersionString</key> <string>1.0</string>
    <key>CFBundleVersion</key>         <string>1</string>
    <key>CFBundleInfoDictionaryVersion</key> <string>6.0</string>
    <key>CFBundleDevelopmentRegion</key> <string>en</string>
    <key>CFBundleSupportedPlatforms</key> <array><string>MacOSX</string></array>
    <key>DTPlatformName</key>          <string>macosx</string>
    <key>DTSDKName</key>               <string>macosx$SDK_VER</string>
    <key>NSHighResolutionCapable</key> <true/>
    <key>LSMinimumSystemVersion</key>  <string>14.0</string>
</dict>
</plist>
PLIST_EOF
plutil -lint "$APPEX/Contents/Info.plist" >/dev/null
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "[5/6] Signing..."
# pkd refuses to register an .appex that is not sandboxed. An app group would be
# the usual way to hand a sandboxed extension its data, but containermanagerd
# rejects a group id that is not prefixed with a real team ID and kills the
# extension on launch — ad-hoc signing has none. A temporary exception for the
# daemon's directory is what works without a developer account.
ENT="$(mktemp -d)/widget.entitlements"
cat > "$ENT" <<ENT_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>com.apple.security.app-sandbox</key> <true/>
    <key>com.apple.security.temporary-exception.files.home-relative-path.read-only</key>
    <array><string>/.config/claude-usage-monitor/</string></array>
</dict>
</plist>
ENT_EOF
# Inside-out: the nested .appex must be signed before the app that contains it,
# or the app's seal covers an unsigned plug-in and the extension never loads.
codesign --force --sign - --timestamp=none --entitlements "$ENT" "$APPEX"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --deep --strict "$APP" && echo "  signature OK (ad-hoc)"

echo "[6/6] Done building."
echo ""
echo "  $APP"

if [ "${1:-}" = "--install" ]; then
    DEST="$HOME/Applications/Clawdmeter Widget.app"
    mkdir -p "$HOME/Applications"
    # A stale copy keeps its old registration, so retire it explicitly first.
    [ -d "$DEST" ] && { pkill -f "Clawdmeter Widget.app" 2>/dev/null || true; rm -rf "$DEST"; }
    cp -R "$APP" "$DEST"
    echo "Installed: ~/Applications/Clawdmeter Widget.app"

    LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
    "$LSREG" -f "$DEST" >/dev/null 2>&1 || true
    pluginkit -a "$DEST/Contents/PlugIns/ClawdmeterWidget.appex" >/dev/null 2>&1 || true

    cat > "$PLIST" <<AGENT_EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>              <string>$LABEL</string>
    <key>ProgramArguments</key>
    <array>
        <string>$DEST/Contents/MacOS/ClawdmeterWidgetHost</string>
        <string>--agent</string>
    </array>
    <key>RunAtLoad</key>          <true/>
    <key>KeepAlive</key>          <true/>
</dict>
</plist>
AGENT_EOF
    plutil -lint "$PLIST" >/dev/null
    launchctl unload "$PLIST" 2>/dev/null || true

    # Launch once with a UI so macOS registers the extension and shows the
    # "how to add it" window; the LaunchAgent takes over on the next login.
    open "$DEST"
    sleep 2
    launchctl load -w "$PLIST"

    echo ""
    echo "Widget registered. Add it:"
    echo "  right-click the desktop (or click the menu bar clock) -> Edit Widgets -> search 'Clawdmeter'"
    echo ""
    echo "To remove:  launchctl unload -w \"$PLIST\" && rm \"$PLIST\" && rm -rf \"$DEST\""
fi
