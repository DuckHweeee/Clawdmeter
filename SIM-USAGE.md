# Desktop simulator (`-e sim`) — usage

The native desktop simulator runs the full firmware loop in an SDL2 window
standing in for the 480×480 AMOLED — `main.cpp`, `ui.cpp`, `splash.cpp`, idle
fade, pair gesture, JSON parsing, and usage-rate/chime logic all run
unmodified. Only `ble.cpp`/`chime.cpp` are swapped for stubs. Sources live in
`firmware/src/boards/sim/` (HAL against SDL2 + Arduino shims in `shim/`), with
scenario data in `firmware/sim/`.

## Build & run

```bash
sudo apt install libsdl2-dev        # one-time (macOS: brew install sdl2)
pio run -d firmware -e sim
cd firmware && .pio/build/sim/program
```

Launch from the `firmware/` directory — the default scenario path
(`sim/scenario.jsonl`) is resolved relative to it.

## Controls

| Key | Action |
|---|---|
| mouse / left-drag | touch (tap toggles splash ↔ usage) |
| `space` | play/pause scenario playback |
| `←` / `→` | step one scenario state (pauses playback) |
| `1`–`9` | jump to scenario state N (pauses playback) |
| `d` | toggle BLE connected/disconnected |
| `b` (hold) | PRIMARY button (BOOT — HID Space PTT on hardware) |
| `n` (hold) | SECONDARY button (HID Shift+Tab on hardware) |
| `p` | PWR button (short press; hold ~3s + release = pair gesture) |
| `c` | toggle charging |
| `-` / `=` | battery down / up 5% |
| `s` | save screenshot BMP to the current directory |
| window drag-resize | allowed; the panel is letterboxed, never distorted |
| `esc` / window close | quit |

Full, authoritative map: `firmware/src/boards/sim/board.h`.

## Scenarios

`firmware/sim/scenario.jsonl` plays in a loop — one JSON object per line, the
daemon payload plus two optional keys:

- `"name"` — shown in the window title
- `"hold_ms"` — time on this state (default 3000)

Lines starting with `#` are comments. Lines containing an `"ss"` array are
**session payloads** (issue #135 wire format) and go out on the session
characteristic path; everything else is a quota payload.

Session row format:

```
[sid, label, state, ctx%, elapsed_s, model, tool, ntools, nagents, tdone, ttotal, tok]
```

States: 0 starting · 1 idle · 2 thinking · 3 responding · 4 running-tool ·
5 compacting · 6 needs-permission · 7 asking-you · 8 needs-input · 9 error.
`tok` is context tokens in 1k units (190 = 190k); `-1`/absent = unknown.

Override the scenario file with `SIM_SCENARIO=<path>`. If the file is missing,
a small built-in state list is used.

## Live mode — the desktop widget

With `SIM_LIVE` set, the simulator stops playing canned scenarios and shows
**real usage data**: the daemon writes its latest payload to
`~/.config/claude-usage-monitor/last.json` on every poll, and the sim re-reads
it whenever it changes. Same UI, same mascot scenes, same usage-rate logic as
the device — just on your desk instead. Useful before the hardware arrives.

```bash
./widget-mac.sh                 # 240×240, always on top
SIM_SCALE=1 ./widget-mac.sh     # full 480×480
SIM_TOPMOST=0 ./widget-mac.sh   # let other windows cover it
```

Under the hood that is just:

```bash
cd firmware && SIM_LIVE=1 SIM_SCALE=0.5 SIM_TOPMOST=1 .pio/build/sim/program
```

| Env | Meaning |
|---|---|
| `SIM_LIVE=1` | live mode, default path `~/.config/claude-usage-monitor/last.json` |
| `SIM_LIVE=<path>` | live mode reading `<path>` instead |
| `SIM_SCALE=<f>` | window size multiplier, 0.1–8.0 (panel stays 480×480) |
| `SIM_TOPMOST=1` | keep the window above others |

**The daemon polls even with no board attached** — when discovery finds no
device it still hits the API on the normal interval and refreshes
`last.json`, so the widget works before you own the hardware.

**Staleness is the link state.** Each payload carries a `ts` (poll time); once
it is older than 150 s (two missed polls) the sim reports the link as down,
which drives exactly the same "disconnected" artwork the firmware shows when a
real daemon goes away. A dead daemon looks like a dead daemon.

Scenario keys (`space`, arrows, `1`–`9`, `d`) are inert in live mode — the
daemon owns the data and the link state. The window title shows the age of the
current payload.

### Packaged as a macOS app

```bash
./build-widget-mac.sh              # -> dist/Clawdmeter.app
./build-widget-mac.sh --install    # also copies to ~/Applications
```

A double-clickable `.app` wrapping the same live-mode binary: launcher script
defaulting `SIM_LIVE=1 SIM_SCALE=0.5 SIM_TOPMOST=1`, an icon rendered from the
official Clawd art already in the repo (`tools/make_app_icon.js` — no new
artwork, no ImageMagick), and an ad-hoc code signature.

**SDL travels inside the bundle.** `sdl2-compat` reaches SDL3 through an rpath
rather than a direct link, so the script copies *both* dylibs into
`Contents/Frameworks` and repoints the executable's load command and the
library's rpath at the bundle. Without that the app breaks the moment Homebrew
upgrades or removes SDL. `dist/` is gitignored — rebuild rather than commit it.

Env overrides still work, since the bundle executable is a shell launcher:

```bash
SIM_SCALE=1 ~/Applications/Clawdmeter.app/Contents/MacOS/Clawdmeter
```

To have it start at login: System Settings → General → Login Items → add
`Clawdmeter.app`.

### Menu bar utility

```bash
./build-menubar-mac.sh              # -> dist/Clawdmeter Bar.app
./build-menubar-mac.sh --install    # + ~/Applications + start at login
```

`macos/ClawdmeterBar.swift` — an `NSStatusItem` app reading the same
`last.json`, compiled with the Command Line Tools' `swiftc` (no Xcode, no
project file). Shows the session percentage in the menu bar, tinted amber past
50% and red past 80%, dimmed when the payload goes stale. The dropdown carries
session/weekly, the reset countdown, the device clock, and a "Open Clawdmeter
Window" item.

**It deliberately does not put the clock in the menu bar** — macOS already has
one a few pixels away. The percentage is the part macOS can't show you.

`LSUIElement` keeps it out of the Dock. Autostart is a LaunchAgent
(`com.user.clawdmeter.menubar`) rather than `SMAppService`, which needs
macOS 13; this works on Monterey too. To stop it:

```bash
launchctl unload -w ~/Library/LaunchAgents/com.user.clawdmeter.menubar.plist
```

Launch lives in `macos/main.swift` because Swift only allows top-level code in
a file with that name — which also lets the logic be linked into a test binary:

```bash
mkdir -p /tmp/bartest && cp <tests>.swift /tmp/bartest/main.swift
swiftc -framework Cocoa -o /tmp/bartests macos/ClawdmeterBar.swift /tmp/bartest/main.swift
```

### Native macOS widget (WidgetKit)

```bash
./build-native-widget-mac.sh              # -> dist/Clawdmeter Widget.app
./build-native-widget-mac.sh --install    # + ~/Applications + register + login agent
```

The real thing: right-click the desktop (or click the menu bar clock) -> **Edit
Widgets** -> search *Clawdmeter*, then drag small / medium / large onto the
desktop or Notification Center. Needs macOS 14+ and full Xcode (the WidgetKit
SDK); everything else here is Command Line Tools only.

Sources in `macos/widget/`: `Shared.swift` (payload reading, shared with the
host app), `WidgetViews.swift` (the device's usage screen restated in SwiftUI,
using the same `theme.h` tokens), `WidgetMain.swift` (timeline), `host/` (the
containing app). No `.xcodeproj` — `swiftc` plus a hand-laid bundle, signed
ad-hoc.

Three constraints shape the design, and each one fails silently rather than
with an error — worth knowing before touching this:

- **The extension must be linked with `-e _NSExtensionMain`.** Left with Swift's
  own `main`, the process launches, WidgetKit resolves the widget bundle, and
  then just returns; chronod reports `connection ... was invalidated` and the
  widget is absent from the gallery. `nm -u` on any shipping widget binary
  (Calendar's, Outlook's) shows `_NSExtensionMain` — it is what Xcode links app
  extension targets with.
- **The extension must be sandboxed or `pkd` will not register it at all** — so
  it carries `com.apple.security.app-sandbox`. Ad-hoc signing is enough.
- **An app group cannot carry the data.** containermanagerd rejects a group
  container id that is not prefixed with a real team ID ("Group containers
  identifiers should be prefixed by requestor's team ID") and the extension dies
  on launch. So the widget reads the daemon's file through a sandbox temporary
  exception for `~/.config/claude-usage-monitor/`, and the host app also mirrors
  the payload into the widget's own container
  (`~/Library/Containers/com.user.clawdmeter.widgethost.widget/Data/last.json`),
  which needs no entitlement at all. Newest of the two wins.

**The mascot animates.** Not with a loop — a widget has no render loop — but by
stepping frames across timeline entries. `tools/make_widget_frames.js` renders
one PNG per frame straight out of `splash_animations.h` (the same official art
the device plays, no ImageMagick) into the extension's Resources, with a
`clawd_anims.json` manifest:

```bash
node tools/make_widget_frames.js <out dir> [cell px]   # the build script calls this
```

Each reload plays one pass at ~2 fps (`animStepSeconds`), then holds the
animation's resting frame and ticks the reset countdowns once a minute until the
next payload. Which animation plays comes from the session level — walk, wave,
dance, happy jump — the widget's stand-in for the firmware's rate-driven
`GROUP_NAMES`, since `usage_rate.h` needs a sample history the widget process
does not keep.

Refresh: the timeline hands WidgetKit 20 one-minute entries whose reset
countdowns are advanced locally (same idea as `update_clock()` on the device)
and asks for a reload after 20 minutes. The percentages would lag that long on
their own, so the host app runs as a LaunchAgent
(`com.user.clawdmeter.widgethost`), watches `last.json`, and calls
`WidgetCenter.reloadAllTimelines()` when the daemon writes a new payload —
throttled to the daemon's own 60 s poll. To remove everything:

```bash
launchctl unload -w ~/Library/LaunchAgents/com.user.clawdmeter.widgethost.plist
rm ~/Library/LaunchAgents/com.user.clawdmeter.widgethost.plist
rm -rf ~/Applications/"Clawdmeter Widget.app"
```

## Headless screenshots (CI-friendly)

```bash
SDL_VIDEODRIVER=dummy SIM_AUTOSHOT_MS=6000 .pio/build/sim/program
```

Saves `sim-autoshot.bmp` (override with `SIM_AUTOSHOT_PATH`) after the given
delay and exits. Combine with `SIM_SCENARIO` pointing at a single-state file
to capture any specific screen.

## Caveat

The sim mirrors the S3 2.16 geometry but renders with desktop LVGL and fake
data. It's ideal for iterating UI layouts, but panel-level behavior — column
offsets, rotation, flush rounding — lives in the hardware board folders, so
always do a final check on real hardware before merging panel-related changes.
