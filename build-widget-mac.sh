#!/bin/bash
# Packages the Clawdmeter desktop widget as a double-clickable macOS .app.
#
# The app is the native simulator in live mode: the real firmware UI, fed by the
# daemon's latest payload (~/.config/claude-usage-monitor/last.json). See
# SIM-USAGE.md. SDL is copied into the bundle, so the app keeps working if
# Homebrew's copy is upgraded or removed.
#
#   ./build-widget-mac.sh              # -> dist/Clawdmeter.app
#   ./build-widget-mac.sh --install    # also copy into ~/Applications
#
# Window size / behaviour are baked in as defaults but still overridable from a
# terminal:  SIM_SCALE=1 open -a Clawdmeter   (or run the inner binary directly)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$SCRIPT_DIR/dist/Clawdmeter.app"
BIN_SRC="$SCRIPT_DIR/firmware/.pio/build/sim/program"

PIO="$(command -v pio || true)"
[ -z "$PIO" ] && [ -x "$HOME/.platformio/penv/bin/pio" ] && PIO="$HOME/.platformio/penv/bin/pio"
[ -z "$PIO" ] && [ -x "/opt/homebrew/bin/pio" ] && PIO="/opt/homebrew/bin/pio"
[ -z "$PIO" ] && { echo "error: pio not found (see CLAUDE.md for the venv install)"; exit 1; }

echo "[1/5] Building the simulator..."
"$PIO" run -d "$SCRIPT_DIR/firmware" -e sim >/dev/null
[ -x "$BIN_SRC" ] || { echo "error: $BIN_SRC missing after build"; exit 1; }

echo "[2/5] Laying out the bundle..."
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN_SRC" "$APP/Contents/MacOS/clawdmeter-bin"

# The bundle executable is a launcher so env vars can be defaulted here and
# still overridden from a shell. `exec` keeps the process (and Dock icon) ours.
cat > "$APP/Contents/MacOS/Clawdmeter" <<'LAUNCHER'
#!/bin/bash
DIR="$(cd "$(dirname "$0")" && pwd)"
export SIM_LIVE="${SIM_LIVE:-1}"
export SIM_SCALE="${SIM_SCALE:-0.5}"
export SIM_TOPMOST="${SIM_TOPMOST:-1}"
exec "$DIR/clawdmeter-bin" "$@"
LAUNCHER
chmod +x "$APP/Contents/MacOS/Clawdmeter"

echo "[3/5] Bundling SDL..."
# sdl2-compat dlopens SDL3 through an rpath, so both libraries travel together
# and the rpath is repointed at the bundle.
SDL2_SRC="$(otool -L "$BIN_SRC" | awk '/libSDL2/ {print $1; exit}')"
[ -n "$SDL2_SRC" ] || { echo "error: the binary does not link SDL2"; exit 1; }
cp "$SDL2_SRC" "$APP/Contents/Frameworks/"
SDL2_NAME="$(basename "$SDL2_SRC")"
chmod u+w "$APP/Contents/Frameworks/$SDL2_NAME"
install_name_tool -change "$SDL2_SRC" "@executable_path/../Frameworks/$SDL2_NAME" \
    "$APP/Contents/MacOS/clawdmeter-bin"
install_name_tool -id "@executable_path/../Frameworks/$SDL2_NAME" \
    "$APP/Contents/Frameworks/$SDL2_NAME"

SDL3_SRC="$(ls /usr/local/opt/sdl3/lib/libSDL3.*.dylib /opt/homebrew/opt/sdl3/lib/libSDL3.*.dylib 2>/dev/null | head -1 || true)"
if [ -n "$SDL3_SRC" ]; then
    cp "$SDL3_SRC" "$APP/Contents/Frameworks/"
    chmod u+w "$APP/Contents/Frameworks/$(basename "$SDL3_SRC")"
    install_name_tool -id "@loader_path/$(basename "$SDL3_SRC")" \
        "$APP/Contents/Frameworks/$(basename "$SDL3_SRC")"
    # Drop Homebrew's rpath, point it at the bundle instead.
    OLD_RPATH="$(otool -l "$APP/Contents/Frameworks/$SDL2_NAME" \
        | awk '/LC_RPATH/{f=1} f&&/path /{print $2; exit}')"
    [ -n "$OLD_RPATH" ] && install_name_tool -delete_rpath "$OLD_RPATH" \
        "$APP/Contents/Frameworks/$SDL2_NAME" 2>/dev/null || true
    install_name_tool -add_rpath "@loader_path" "$APP/Contents/Frameworks/$SDL2_NAME"
fi

echo "[4/5] Icon + Info.plist..."
ICONSET="$(mktemp -d)/Clawdmeter.iconset"
node "$SCRIPT_DIR/tools/make_app_icon.js" "$ICONSET" >/dev/null
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Clawdmeter.icns"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key>            <string>Clawdmeter</string>
    <key>CFBundleDisplayName</key>     <string>Clawdmeter</string>
    <key>CFBundleExecutable</key>      <string>Clawdmeter</string>
    <key>CFBundleIdentifier</key>      <string>com.user.clawdmeter.widget</string>
    <key>CFBundleIconFile</key>        <string>Clawdmeter</string>
    <key>CFBundlePackageType</key>     <string>APPL</string>
    <key>CFBundleShortVersionString</key> <string>1.0</string>
    <key>CFBundleVersion</key>         <string>1</string>
    <key>NSHighResolutionCapable</key> <true/>
    <key>LSMinimumSystemVersion</key>  <string>11.0</string>
</dict>
</plist>
PLIST
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "[5/5] Verifying..."
# Ad-hoc signature: without it macOS refuses a bundle whose libraries were
# rewritten after signing.
codesign --force --deep --sign - "$APP" 2>/dev/null || echo "  (codesign skipped)"
otool -L "$APP/Contents/MacOS/clawdmeter-bin" | grep -q "@executable_path" \
    && echo "  SDL relinked into the bundle" || { echo "error: SDL still points outside"; exit 1; }

if [ "${1:-}" = "--install" ]; then
    mkdir -p "$HOME/Applications"
    rm -rf "$HOME/Applications/Clawdmeter.app"
    cp -R "$APP" "$HOME/Applications/"
    echo "Installed: ~/Applications/Clawdmeter.app"
fi

echo ""
echo "=== Done ==="
echo "  $APP"
echo "  open '$APP'        # or double-click it in Finder"
