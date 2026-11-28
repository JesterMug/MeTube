#if os(iOS)
import ActivityKit
import SwiftUI

// The Live Activity for downloads, shared by the app (which starts and updates it) and the widget
// extension (which draws it). One activity covers everything downloading at once: a row of five
// downloads is one line on the Lock Screen, not five.

struct DownloadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable { case downloading, paused, finished }

        var phase: Phase
        /// The video downloading now; once they're all done, the last one finished.
        var title: String
        var finished: Int
        var failed: Int
        /// Every download in this run, including the finished and failed ones.
        var total: Int
        /// How far the whole run is, 0...1.
        var progress: Double

        /// "Downloading 3 videos", "2 of 5 downloaded", "Downloaded", "4 downloaded, 1 couldn't be".
        var headline: String {
            switch phase {
            case .downloading:
                total == 1 ? "Downloading" : finished == 0 ? "Downloading \(total) videos" : "\(finished) of \(total) downloaded"
            case .paused:
                "Paused"
            case .finished:
                if failed == 0 {
                    total == 1 ? "Downloaded" : "\(finished) videos downloaded"
                } else if finished == 0 {
                    total == 1 ? "Couldn't download" : "Couldn't download \(failed) videos"
                } else {
                    "\(finished) downloaded, \(failed) couldn't be"
                }
            }
        }

        var percent: String { (progress.isFinite ? progress : 0).formatted(.percent.precision(.fractionLength(0))) }
    }
}

/// A ring filling with the run's progress around what's happening: an arrow, a pause, a tick.
struct DownloadActivityGlyph: View {
    let state: DownloadActivityAttributes.ContentState
    var lineWidth: CGFloat = 3.5

    private var symbol: String {
        switch state.phase {
        case .downloading: "arrow.down"
        case .paused: "pause"
        case .finished: state.finished == 0 ? "exclamationmark" : "checkmark"
        }
    }

    var body: some View {
        ZStack {
            Circle().stroke(koTubeRed.opacity(0.25), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: state.phase == .finished ? 1 : max(0.02, min(state.progress, 1)))
                .stroke(koTubeRed, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: symbol)
                .resizable()
                .fontWeight(.bold)
                .scaledToFit()
                .padding(lineWidth * 2.4)
                .foregroundStyle(koTubeRed)
        }
        .accessibilityHidden(true)
    }
}

/// The run's progress as a bar, in the ring's colours (drawn here rather than a system progress bar,
/// so it looks the same on the Lock Screen, in the Dynamic Island and in pictures of either).
struct DownloadActivityBar: View {
    let progress: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(koTubeRed.opacity(0.25))
                Capsule().fill(koTubeRed)
                    .frame(width: max(geometry.size.height, geometry.size.width * min(max(progress, 0), 1)))
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

/// The Lock Screen (and the expanded banner on iPhones without the Dynamic Island).
struct DownloadActivityLockScreen: View {
    let state: DownloadActivityAttributes.ContentState
    /// Not updated for a while: the app is suspended and the system carries on downloading on its own.
    let isStale: Bool

    var body: some View {
        HStack(spacing: 14) {
            DownloadActivityGlyph(state: state, lineWidth: 4).frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline) {
                    Text(state.headline).font(.headline).lineLimit(1)
                    Spacer(minLength: 8)
                    if state.phase == .downloading, !isStale {
                        Text(state.percent).font(.subheadline.weight(.semibold).monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                if state.phase != .finished { DownloadActivityBar(progress: state.progress) }
            }
        }
        .padding(16)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String {
        switch state.phase {
        case .finished where state.finished > 0 && state.total > 1: "Ready to watch offline"
        default: state.title
        }
    }
}
#endif
