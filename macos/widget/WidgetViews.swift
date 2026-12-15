// The widget's look: the device's usage screen, restated for a macOS widget.
// Colors are the firmware's design tokens (firmware/src/theme.h) so the widget,
// the desk widget and the board all read as one product.

import SwiftUI
import WidgetKit

enum Theme {
    static let bg = Color(red: 0.00, green: 0.00, blue: 0.00)        // 0x000000
    static let panel = Color(red: 0.12, green: 0.12, blue: 0.12)     // 0x1f1f1e
    static let text = Color(red: 0.98, green: 0.976, blue: 0.96)     // 0xfaf9f5
    static let dim = Color(red: 0.69, green: 0.68, blue: 0.65)       // 0xb0aea5
    static let accent = Color(red: 0.851, green: 0.467, blue: 0.341) // 0xd97757
    static let green = Color(red: 0.471, green: 0.549, blue: 0.365)  // 0x788c5d
    static let red = Color(red: 0.753, green: 0.224, blue: 0.169)    // 0xc0392b
    static let track = Color(red: 0.165, green: 0.165, blue: 0.157)  // 0x2a2a28

    // Same thresholds the menu bar uses: green under half, terra-cotta past it,
    // red once you are nearly out.
    static func level(_ pct: Int) -> Color {
        if pct >= 80 { return red }
        if pct >= 50 { return accent }
        return green
    }
}

// The idle Clawd pose, rendered from splash_animations.h at build time.
struct Mascot: View {
    var height: CGFloat
    var body: some View {
        pixelImage(Bundle.main.url(forResource: "clawd", withExtension: "png"), height: height)
    }
}

// One frame of a Clawd animation. Which frame is decided by the timeline entry,
// so the widget animates by stepping entries rather than by running a loop.
struct AnimatedMascot: View {
    var anim: String
    var frame: Int
    var height: CGFloat

    var body: some View {
        if let def = clawdManifest?.anims[anim], !def.frames.isEmpty {
            let file = def.frames[((frame % def.frames.count) + def.frames.count) % def.frames.count]
            pixelImage(Bundle.main.url(forResource: (file as NSString).deletingPathExtension,
                                       withExtension: "png"), height: height)
                // Entry-to-entry changes are the one animation widgets do get
                // for free; without an id per frame SwiftUI would cross-fade
                // nothing at all.
                .id(file)
        } else {
            Mascot(height: height)
        }
    }
}

@ViewBuilder private func pixelImage(_ url: URL?, height: CGFloat) -> some View {
    if let url, let img = NSImage(contentsOf: url) {
        Image(nsImage: img)
            .interpolation(.none)          // pixel art: never resample it soft
            .resizable()
            .scaledToFit()
            .frame(height: height)
    }
}

struct MeterRow: View {
    var label: String
    var pct: Int
    var resetMins: Int
    var stale: Bool
    var compact: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(pct)%")
                    .font(.system(size: compact ? 30 : 34, weight: .semibold))
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 4)
                Text(label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.dim)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Theme.track))
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.track)
                    Capsule()
                        .fill(Theme.level(pct))
                        // A hair of width even at 0 %, so the bar reads as a bar.
                        .frame(width: max(6, geo.size.width * CGFloat(min(100, max(0, pct))) / 100))
                }
            }
            .frame(height: 7)
            Text("Resets in \(formatReset(resetMins))")
                .font(.system(size: 11))
                .foregroundStyle(Theme.dim)
        }
        .padding(compact ? 10 : 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.panel))
        .opacity(stale ? 0.55 : 1)
    }
}

struct StatusLine: View {
    var snap: Snapshot?
    var body: some View {
        HStack(spacing: 5) {
            Circle()
                .fill(snap == nil || snap!.stale ? Theme.dim : (snap!.ok ? Theme.accent : Theme.red))
                .frame(width: 6, height: 6)
            Text(caption)
                .font(.system(size: 10))
                .foregroundStyle(Theme.dim)
                .lineLimit(1)
        }
    }
    private var caption: String {
        guard let snap else { return "No data — is the daemon running?" }
        if snap.stale { return String(format: "Stale · %.0f min old", snap.age / 60) }
        if !snap.ok { return "Payload error" }
        return snap.age < 90 ? "Live" : String(format: "Updated %.0f min ago", snap.age / 60)
    }
}

struct ClawdmeterWidgetView: View {
    @Environment(\.widgetFamily) private var family
    var entry: UsageEntry

    var body: some View {
        content
            .containerBackground(Theme.bg, for: .widget)
    }

    @ViewBuilder private var content: some View {
        if let snap = entry.snapshot {
            switch family {
            case .systemSmall:  small(snap)
            case .systemLarge:  large(snap)
            default:            medium(snap)
            }
        } else {
            empty
        }
    }

    // Small: one meter — the session, which is the number you actually watch.
    private func small(_ snap: Snapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                AnimatedMascot(anim: entry.anim, frame: entry.frame, height: 20)
                Spacer()
                StatusLine(snap: snap)
            }
            MeterRow(label: snap.enterprise ? "Spend" : "Current",
                     pct: snap.session, resetMins: snap.sessionResetMins,
                     stale: snap.stale, compact: true)
            Spacer(minLength: 0)
        }
    }

    private func medium(_ snap: Snapshot) -> some View {
        VStack(spacing: 8) {
            HStack {
                AnimatedMascot(anim: entry.anim, frame: entry.frame, height: 24)
                Spacer()
                StatusLine(snap: snap)
            }
            HStack(spacing: 8) {
                MeterRow(label: snap.enterprise ? "Spend" : "Current",
                         pct: snap.session, resetMins: snap.sessionResetMins,
                         stale: snap.stale, compact: true)
                if !snap.enterprise {
                    MeterRow(label: "Weekly", pct: snap.weekly,
                             resetMins: snap.weeklyResetMins,
                             stale: snap.stale, compact: true)
                }
            }
        }
    }

    private func large(_ snap: Snapshot) -> some View {
        VStack(spacing: 10) {
            HStack {
                AnimatedMascot(anim: entry.anim, frame: entry.frame, height: 32)
                Spacer()
                StatusLine(snap: snap)
            }
            MeterRow(label: snap.enterprise ? "Spend" : "Current",
                     pct: snap.session, resetMins: snap.sessionResetMins, stale: snap.stale)
            if !snap.enterprise {
                MeterRow(label: "Weekly", pct: snap.weekly,
                         resetMins: snap.weeklyResetMins, stale: snap.stale)
            }
            Spacer(minLength: 0)
        }
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Mascot(height: 26)
            Text("No usage data yet")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.text)
            Text("Start the daemon:\n./install-mac.sh")
                .font(.system(size: 10))
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.dim)
        }
    }
}
