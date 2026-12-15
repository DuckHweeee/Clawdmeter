// Payload reading + formatting shared by the widget extension and its host app.
//
// Same contract as macos/ClawdmeterBar.swift: the daemon rewrites
// ~/.config/claude-usage-monitor/last.json on every poll, whether or not a
// board is connected, so this works with no hardware at all.

import Foundation
import WidgetKit

let stalePayloadSeconds = 150.0   // two missed 60 s polls; matches the sim + menu bar

// The widget extension is sandboxed — pkd refuses to register an unsandboxed
// .appex at all — which shapes how it reaches the daemon's payload:
//
//   * It cannot use an app group: containermanagerd rejects a group container
//     whose id is not prefixed with a real team ID, and kills the extension on
//     launch. Ad-hoc signing has no team ID, so that door is closed.
//   * It CAN read the daemon's file through a sandbox temporary exception
//     (see the entitlements in build-native-widget-mac.sh), and it can always
//     read its own container, which the host app writes to from outside.
//
// Both paths are tried, newest wins, so the widget still updates if either one
// stops working.

let widgetBundleID = "com.user.clawdmeter.widgethost.widget"

// Inside the sandbox NSHomeDirectory() is the container, but pw_dir still
// reports the real home — which is where the daemon writes.
let realHome: String = {
    if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
        return String(cString: dir)
    }
    return NSHomeDirectory()
}()

let daemonStateURL = URL(fileURLWithPath: realHome)
    .appendingPathComponent(".config/claude-usage-monitor/last.json")

// The widget's own sandbox container: $HOME as the extension sees it, an
// ordinary path the (unsandboxed) host app can write into.
let mirrorStateURL = URL(fileURLWithPath: realHome)
    .appendingPathComponent("Library/Containers/\(widgetBundleID)/Data/last.json")

var stateURL: URL {
    func modified(_ u: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date
    }
    return [daemonStateURL, mirrorStateURL]
        .max { (modified($0) ?? .distantPast) < (modified($1) ?? .distantPast) } ?? daemonStateURL
}

struct Snapshot {
    var session: Int
    var weekly: Int
    var sessionResetMins: Int
    var weeklyResetMins: Int
    var enterprise: Bool
    var ok: Bool
    var clockEpoch: Double?
    var clockFmt: Int
    var ts: Double
    var age: Double

    var stale: Bool { age > stalePayloadSeconds }

    // The countdowns are the one thing we can advance without a fresh payload,
    // so a timeline entry N minutes out still reads true.
    func advanced(to date: Date) -> Snapshot {
        var s = self
        let elapsed = max(0, date.timeIntervalSince1970 - ts)
        s.age = elapsed
        if sessionResetMins >= 0 { s.sessionResetMins = max(0, sessionResetMins - Int(elapsed / 60)) }
        if weeklyResetMins >= 0 { s.weeklyResetMins = max(0, weeklyResetMins - Int(elapsed / 60)) }
        return s
    }
}

func readSnapshot(_ url: URL? = nil) -> Snapshot? {
    let url = url ?? stateURL
    guard let data = try? Data(contentsOf: url),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return nil }

    func num(_ key: String) -> Double? {
        if let d = obj[key] as? Double { return d }
        if let i = obj[key] as? Int { return Double(i) }
        return nil
    }
    // Split out rather than inlined into the initializer: as one expression the
    // Swift type-checker gives up on it.
    let ts: Double = num("ts") ?? 0
    let session: Int = Int((num("s") ?? 0).rounded())
    let weekly: Int = Int((num("w") ?? 0).rounded())
    let sessionReset: Int = Int(num("sr") ?? -1)
    let weeklyReset: Int = Int(num("wr") ?? -1)
    let enterprise: Bool = (obj["acct"] as? String) == "ent"
    let ok: Bool = (obj["ok"] as? Bool) ?? true
    let clockFmt: Int = Int(num("tf") ?? 24)
    let age: Double = max(0, Date().timeIntervalSince1970 - ts)

    return Snapshot(session: session, weekly: weekly,
                    sessionResetMins: sessionReset, weeklyResetMins: weeklyReset,
                    enterprise: enterprise, ok: ok,
                    clockEpoch: num("t"), clockFmt: clockFmt,
                    ts: ts, age: age)
}


// "3h 50m" / "6d 20h" / "45m" — same shape the firmware uses on the device.
func formatReset(_ mins: Int) -> String {
    if mins < 0 { return "—" }
    if mins < 60 { return "\(mins)m" }
    let h = mins / 60, m = mins % 60
    if h < 24 { return "\(h)h \(m)m" }
    return "\(h / 24)d \(h % 24)h"
}

// Clawd's animation frames, rendered out of splash_animations.h at build time
// by tools/make_widget_frames.js. A widget cannot run an animation loop —
// WidgetKit only renders a timeline of static entries — so each frame is its
// own image and the timeline steps through them.
struct ClawdAnimDef: Decodable {
    let w: Int
    let h: Int
    let loopStart: Int
    let loopEnd: Int
    let frames: [String]
}

struct ClawdManifest: Decodable {
    let groups: [String]          // one animation per usage group, calm -> frantic
    let anims: [String: ClawdAnimDef]
}

let clawdManifest: ClawdManifest? = {
    guard let url = Bundle.main.url(forResource: "clawd_anims", withExtension: "json"),
          let data = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(ClawdManifest.self, from: data)
}()

// The device picks its animation from the *rate* of usage change (usage_rate.h),
// which needs a history the widget process does not keep. Level is the honest
// stand-in here: Clawd gets livelier as the session burns down.
func clawdAnimName(forSession pct: Int) -> String {
    guard let groups = clawdManifest?.groups, !groups.isEmpty else { return "" }
    let group: Int
    switch pct {
    case ..<25: group = 0
    case ..<50: group = 1
    case ..<80: group = 2
    default:    group = 3
    }
    return groups[min(group, groups.count - 1)]
}

// One rendered moment of the widget. Lives here rather than beside the provider
// so the views compile into the host app too (which has no @main widget).
struct UsageEntry: TimelineEntry {
    var date: Date
    var snapshot: Snapshot?
    var anim: String = ""
    var frame: Int = 0
}
