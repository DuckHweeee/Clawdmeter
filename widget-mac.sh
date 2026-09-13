#!/bin/bash
# Clawdmeter desktop widget — the real firmware UI on your desk, no hardware.
#
# Runs the native simulator in live mode: it reads the daemon's latest payload
# from ~/.config/claude-usage-monitor/last.json, which the daemon rewrites on
# every poll whether or not a board is connected. Same UI, same mascot scenes,
# same usage-rate logic as the device.
#
#   ./widget-mac.sh                 # 240x240, always on top
#   SIM_SCALE=1 ./widget-mac.sh     # full 480x480
#   SIM_TOPMOST=0 ./widget-mac.sh   # let other windows cover it
#
# Needs the daemon running (./install-mac.sh) for live data. Without it the
# widget shows the "disconnected" scene until a payload appears.
set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN="$SCRIPT_DIR/firmware/.pio/build/sim/program"
STATE="$HOME/.config/claude-usage-monitor/last.json"

# PlatformIO lives in its own venv (Homebrew python is PEP 668 / externally
# managed, so `pip install --user platformio` is refused there).
PIO="$(command -v pio || true)"
[ -z "$PIO" ] && [ -x "$HOME/.platformio/penv/bin/pio" ] && PIO="$HOME/.platformio/penv/bin/pio"
[ -z "$PIO" ] && [ -x "/opt/homebrew/bin/pio" ] && PIO="/opt/homebrew/bin/pio"

if [ ! -x "$BIN" ]; then
    [ -z "$PIO" ] && {
        echo "pio not found. Install it into its own venv:"
        echo "  python3.13 -m venv ~/.platformio/penv"
        echo "  ~/.platformio/penv/bin/pip install platformio"
        exit 1
    }
    echo "Building the simulator (first run)..."
    "$PIO" run -d "$SCRIPT_DIR/firmware" -e sim
fi

[ -f "$STATE" ] || echo "note: $STATE not there yet — start the daemon (./install-mac.sh) for live data."

cd "$SCRIPT_DIR/firmware"
SIM_LIVE=1 SIM_SCALE="${SIM_SCALE:-0.5}" SIM_TOPMOST="${SIM_TOPMOST:-1}" exec "$BIN"
