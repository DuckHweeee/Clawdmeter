// The widget extension itself.
//
// WidgetKit never runs a render loop: it asks for a timeline of dated entries,
// renders each one ahead of time, and swaps them in as their dates arrive. So
// the mascot is animated the only way a widget can be — one frame per entry.
//
// Each reload plays the animation once at ~2 fps (fast enough to read as motion,
// slow enough that the system actually renders every entry), then holds Clawd's
// resting pose and ticks the reset countdowns minute by minute until the next
// payload. The host app pokes WidgetCenter when the daemon writes one, so in
// practice Clawd moves every time your usage updates.

import SwiftUI
import WidgetKit

let timelineSpanMinutes = 20
let animStepSeconds = 0.5

struct Provider: TimelineProvider {
    private func sample(_ session: Int = 31, _ weekly: Int = 57) -> Snapshot {
        Snapshot(session: session, weekly: weekly, sessionResetMins: 152, weeklyResetMins: 7232,
                 enterprise: false, ok: true, clockEpoch: nil, clockFmt: 24,
                 ts: Date().timeIntervalSince1970, age: 0)
    }

    func placeholder(in context: Context) -> UsageEntry {
        let snap = sample()
        return UsageEntry(date: Date(), snapshot: snap,
                          anim: clawdAnimName(forSession: snap.session), frame: 0)
    }

    func getSnapshot(in context: Context, completion: @escaping (UsageEntry) -> Void) {
        let snap = readSnapshot() ?? sample()
        let anim = clawdAnimName(forSession: snap.session)
        // The gallery preview is a still, so show the resting pose rather than
        // whatever arbitrary frame the animation happens to start on.
        completion(UsageEntry(date: Date(), snapshot: snap, anim: anim,
                              frame: clawdManifest?.anims[anim]?.loopStart ?? 0))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<UsageEntry>) -> Void) {
        let now = Date()
        let snap = readSnapshot()
        let anim = clawdAnimName(forSession: snap?.session ?? 0)
        let def = clawdManifest?.anims[anim]
        let frameCount = def?.frames.count ?? 0
        let restFrame = def?.loopStart ?? 0

        var entries: [UsageEntry] = []
        var t = now

        // One pass of the animation, a frame per entry.
        for frame in 0..<frameCount {
            entries.append(UsageEntry(date: t, snapshot: snap?.advanced(to: t), anim: anim, frame: frame))
            t = t.addingTimeInterval(animStepSeconds)
        }

        // Then the resting pose, one entry a minute, countdowns ticking down.
        let restStart = max(1, Int(t.timeIntervalSince(now) / 60) + 1)
        for minute in restStart...timelineSpanMinutes {
            let date = now.addingTimeInterval(Double(minute) * 60)
            entries.append(UsageEntry(date: date, snapshot: snap?.advanced(to: date),
                                      anim: anim, frame: restFrame))
        }

        completion(Timeline(entries: entries,
                            policy: .after(now.addingTimeInterval(Double(timelineSpanMinutes) * 60))))
    }
}

struct ClawdmeterWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ClawdmeterUsage", provider: Provider()) { entry in
            ClawdmeterWidgetView(entry: entry)
        }
        .configurationDisplayName("Claude Usage")
        .description("Session and weekly usage, from the Clawdmeter daemon.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    }
}

@main
struct ClawdmeterWidgetBundle: WidgetBundle {
    var body: some Widget { ClawdmeterWidget() }
}
