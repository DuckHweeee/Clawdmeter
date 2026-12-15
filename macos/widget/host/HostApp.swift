// Host app for the WidgetKit extension.
//
// A widget cannot be installed on its own: macOS discovers the .appex through
// its containing app, which has to exist on disk and be launched once. Beyond
// that this app earns its keep by watching the daemon's payload file and poking
// WidgetCenter when it changes — WidgetKit reloads an idle extension only every
// few minutes, so without this the percentages would lag by up to 20 minutes.
//
// Run with --agent (the LaunchAgent does) to keep the watcher alive with no
// window and no Dock tile.

import AppKit
import SwiftUI
import WidgetKit

// The daemon polls every 60 s; reloading faster than that only spends the
// widget's refresh budget on identical numbers.
private let minReloadInterval = 55.0

final class HostDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var timer: Timer?
    private var lastSeenTS: Double = -1
    private var lastReload = Date.distantPast
    private let agentMode = CommandLine.arguments.contains("--agent")

    func applicationDidFinishLaunching(_ notification: Notification) {
        if agentMode {
            NSApp.setActivationPolicy(.accessory)
        } else {
            NSApp.setActivationPolicy(.regular)
            showWindow()
        }
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Closing the window leaves the watcher running; quit from the menu.
        false
    }

    private func showWindow() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 330),
                         styleMask: [.titled, .closable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "Clawdmeter Widget"
        w.contentView = NSHostingView(rootView: HostWindow())
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = w
    }

    private func poll() {
        mirrorToWidgetContainer()
        guard let snap = readSnapshot() else { return }
        let now = Date()
        guard snap.ts != lastSeenTS, now.timeIntervalSince(lastReload) >= minReloadInterval else { return }
        lastSeenTS = snap.ts
        lastReload = now
        WidgetCenter.shared.reloadAllTimelines()
    }
}

// Copy the daemon's payload into the widget's own sandbox container, which the
// extension can always read even if its temporary exception stops applying.
// Cheap enough (a ~100 byte file) to rewrite whenever the bytes differ.
private func mirrorToWidgetContainer() {
    guard let data = try? Data(contentsOf: daemonStateURL) else { return }
    if let existing = try? Data(contentsOf: mirrorStateURL), existing == data { return }
    try? FileManager.default.createDirectory(at: mirrorStateURL.deletingLastPathComponent(),
                                             withIntermediateDirectories: true)
    try? data.write(to: mirrorStateURL, options: .atomic)
}

struct HostWindow: View {
    @State private var snap: Snapshot? = readSnapshot()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Mascot(height: 28)
                Text("Clawdmeter Widget")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Theme.text)
            }
            Text("Add it from the widget gallery:")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.text)
            VStack(alignment: .leading, spacing: 6) {
                step(1, "Right-click the desktop (or click the date in the menu bar).")
                step(2, "Choose \"Edit Widgets\".")
                step(3, "Search for Clawdmeter, then drag a size onto the desktop or Notification Center.")
            }
            Divider().overlay(Theme.track)
            HStack(spacing: 8) {
                StatusLine(snap: snap)
                Spacer()
                Button("Refresh") {
                    snap = readSnapshot()
                    WidgetCenter.shared.reloadAllTimelines()
                }
            }
            Text("This window can be closed — the app keeps running in the background so the widget updates as soon as the daemon polls. Quit it from the app menu.")
                .font(.system(size: 10))
                .foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bg)
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Text("\(n)")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Theme.bg)
                .frame(width: 16, height: 16)
                .background(Circle().fill(Theme.accent))
            Text(text)
                .font(.system(size: 11))
                .foregroundStyle(Theme.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
