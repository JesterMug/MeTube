import SwiftUI

/// The sleep timer at a glance in the player's controls: a ring that empties as the time runs out,
/// with the minutes left inside (seconds in the last minute). Set to the end of the video, the ring
/// follows the video instead, with a moon inside. Only drawn while a timer is set, and it only ticks
/// while it's shown: under hidden controls it stays still.
struct SleepTimerRing: View {
    let session: PlaybackSession
    var size: CGFloat = 30
    /// Nil: only shown, not a button (on Apple TV, where the timer is set in the player's own bar).
    var action: (() -> Void)?
    /// The controls are showing. False: drawn once and left still, not ticking every second under
    /// controls that are faded out.
    var active = true

    var body: some View {
        let timer = SleepTimer.shared
        if timer.isActive {
            if let action {
                Button(action: action) { face }
                    .buttonStyle(.bouncy)
                    .transition(.scale.combined(with: .opacity))
            } else {
                face
                    .background(.black.opacity(0.45), in: .circle)
                    .transition(.scale.combined(with: .opacity))
            }
        }
    }

    private var face: some View {
        TimelineView(.periodic(from: .now, by: active ? 1 : 3600)) { context in
            ring(at: context.date)
        }
        .frame(width: size, height: size)
        .padding(size * 0.17)
        .contentShape(Circle())
    }

    private var line: CGFloat { max(2.5, size * 0.07) }

    private func ring(at now: Date) -> some View {
        let timer = SleepTimer.shared
        let state = Self.state(timer: timer, session: session, at: now, live: active)
        return ZStack {
            Circle().stroke(.white.opacity(0.25), lineWidth: line)
            Circle()
                .trim(from: 0, to: state.fraction)
                .stroke(.white, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: state.fraction)
            if let digits = state.digits {
                Text(digits)
                    .font(.system(size: size * 0.38, weight: .bold, design: .rounded).monospacedDigit())
                    .minimumScaleFactor(0.6)
                    .contentTransition(.numericText(countsDown: true))
                    .animation(.smooth, value: digits)
            } else {
                Image(systemName: "moon.fill").font(.system(size: size * 0.36, weight: .semibold))
            }
        }
        .foregroundStyle(.white)
        .accessibilityElement()
        .accessibilityLabel("Sleep Timer")
        .accessibilityValue(state.spoken)
        .accessibilityHint(action == nil ? "" : "Shows the sleep timer settings")
    }

    /// What the ring shows: how full it is, the number inside (nil for the moon) and what VoiceOver says.
    /// `live`: reads the playhead through the session's observed time (redrawn as it moves). Otherwise
    /// straight from the player, so nothing redraws.
    static func state(timer: SleepTimer, session: PlaybackSession, at now: Date, live: Bool = true) -> (fraction: Double, digits: String?, spoken: String) {
        if let left = timer.left(at: now) {
            let seconds = Int(left.seconds.rounded(.up))
            let minutes = Int((left.seconds / 60).rounded(.up))
            let digits = seconds < 60 ? "\(seconds)" : "\(minutes)"
            let spoken = seconds < 60 ? "\(seconds) seconds left" : "\(minutes) minutes left"
            return (left.fraction, digits, spoken)
        }
        // End of video: what's left of this one.
        let length = session.duration ?? 0
        let position = live ? session.time : session.currentPosition
        let fraction = length > 0 ? max(0, min(1, 1 - position / length)) : 1
        return (fraction, nil, "Stops at the end of this video")
    }
}
