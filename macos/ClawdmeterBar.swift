// Clawdmeter menu bar utility.
//
// Reads the daemon's latest payload (~/.config/claude-usage-monitor/last.json)
// and shows Claude usage in the macOS menu bar. Deliberately shows the
// percentage rather than the clock: macOS already puts a clock inches away, so
// the time lives in the dropdown instead.
//
// Built with the Command Line Tools' swiftc — no Xcode, no project file.

import Cocoa

private let stalePayloadSeconds = 150.0   // two missed 60 s polls; matches the sim

struct Snapshot {
    var session: Int
    var weekly: Int
    var sessionResetMins: Int
    var weeklyResetMins: Int
    var enterprise: Bool
    var clockEpoch: Double?
    var clockFmt: Int
    var age: Double

    var stale: Bool { age > stalePayloadSeconds }
}

func readSnapshot(_ url: URL) -> Snapshot? {
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }

    // The daemon writes ints, but be tolerant of floats.
    func num(_ key: String) -> Double? {
        if let d = obj[key] as? Double { return d }
        if let i = obj[key] as? Int { return Double(i) }
        return nil
    }
    let ts = num("ts") ?? 0
    return Snapshot(
        session: Int((num("s") ?? 0).rounded()),
        weekly: Int((num("w") ?? 0).rounded()),
        sessionResetMins: Int(num("sr") ?? -1),
        weeklyResetMins: Int(num("wr") ?? -1),
        enterprise: (obj["acct"] as? String) == "ent",
        clockEpoch: num("t"),
        clockFmt: Int(num("tf") ?? 24),
        age: max(0, Date().timeIntervalSince1970 - ts)
    )
}

// "3h 50m" / "6d 20h" / "45m" — same shape the firmware uses on the device.
func formatReset(_ mins: Int) -> String {
    if mins < 0 { return "—" }
    if mins < 60 { return "\(mins)m" }
    let h = mins / 60, m = mins % 60
    if h < 24 { return "\(h)h \(m)m" }
    return "\(h / 24)d \(h % 24)h"
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private let stateURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/claude-usage-monitor/last.json")

    private let itemSession = NSMenuItem(title: "Session —", action: nil, keyEquivalent: "")
    private let itemWeekly = NSMenuItem(title: "Weekly —", action: nil, keyEquivalent: "")
    private let itemReset = NSMenuItem(title: "Resets in —", action: nil, keyEquivalent: "")
    private let itemClock = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let itemStatus = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem.button {
            let iconURL = Bundle.main.url(forResource: "menubar", withExtension: "png")
            if let iconURL, let img = NSImage(contentsOf: iconURL) {
                img.size = NSSize(width: 18, height: 18)   // points; the @2x pixels give the detail
                button.image = img
                button.imagePosition = .imageLeading
            }
            button.title = " —"
        }

        let menu = NSMenu()
        for item in [itemSession, itemWeekly, itemReset, itemClock] {
            item.isEnabled = false
            menu.addItem(item)
        }
        itemStatus.isEnabled = false
        menu.addItem(.separator())
        menu.addItem(itemStatus)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Open Clawdmeter Window",
                                action: #selector(openWindow), keyEquivalent: "o"))
        menu.addItem(NSMenuItem(title: "Refresh Now",
                                action: #selector(refresh), keyEquivalent: "r"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Clawdmeter Bar",
                                action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        menu.items.forEach { $0.target = $0.target ?? self }
        statusItem.menu = menu

        refresh()
        // 10 s: the daemon polls every 60 s, but this also keeps the "stale"
        // state and the clock line honest between polls.
        timer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    @objc private func openWindow() {
        for path in ["\(NSHomeDirectory())/Applications/Clawdmeter.app",
                     "/Applications/Clawdmeter.app"] {
            if FileManager.default.fileExists(atPath: path) {
                NSWorkspace.shared.open(URL(fileURLWithPath: path))
                return
            }
        }
        let alert = NSAlert()
        alert.messageText = "Clawdmeter.app not found"
        alert.informativeText = "Build it with ./build-widget-mac.sh --install"
        alert.runModal()
    }

    @objc private func refresh() {
        guard let snap = readSnapshot(stateURL) else {
            statusItem.button?.title = " —"
            itemStatus.title = "No data yet — is the daemon running?"
            itemSession.title = "Session —"
            itemWeekly.title = "Weekly —"
            itemReset.title = "Resets in —"
            itemClock.title = ""
            return
        }

        // Dim the number when the payload is stale, so a dead daemon is visible
        // rather than silently frozen at the last value.
        let text = " \(snap.session)%"
        if snap.stale {
            statusItem.button?.attributedTitle = NSAttributedString(
                string: text, attributes: [.foregroundColor: NSColor.tertiaryLabelColor])
            itemStatus.title = String(format: "Stale — last update %.0f min ago", snap.age / 60)
        } else {
            var attrs: [NSAttributedString.Key: Any] = [:]
            if snap.session >= 80 { attrs[.foregroundColor] = NSColor.systemRed }
            else if snap.session >= 50 { attrs[.foregroundColor] = NSColor.systemOrange }
            statusItem.button?.attributedTitle = NSAttributedString(string: text, attributes: attrs)
            itemStatus.title = snap.age < 90 ? "Live" : String(format: "Updated %.0f min ago", snap.age / 60)
        }

        itemSession.title = snap.enterprise ? "Spend      \(snap.session)%"
                                            : "Session    \(snap.session)%"
        itemWeekly.title = snap.enterprise ? "" : "Weekly     \(snap.weekly)%"
        itemWeekly.isHidden = snap.enterprise
        itemReset.title = "Resets in  \(formatReset(snap.sessionResetMins))"

        // The daemon's "t" is local wall-clock already shifted by the tz offset,
        // so render it in UTC to keep it as-is — same trick as the firmware's
        // gmtime_r. Advance it locally by however old the payload is.
        if let base = snap.clockEpoch {
            let now = Date(timeIntervalSince1970: base + snap.age)
            let fmt = DateFormatter()
            fmt.timeZone = TimeZone(identifier: "UTC")
            fmt.dateFormat = snap.clockFmt == 12 ? "h:mm a" : "HH:mm"
            itemClock.title = "Device clock  \(fmt.string(from: now))"
            itemClock.isHidden = false
        } else {
            itemClock.isHidden = true
        }
    }
}

// Launch lives in main.swift: Swift only allows top-level code in a file with
// that name, and keeping it separate lets the logic above be linked into a test
// binary without starting a menu bar app.
