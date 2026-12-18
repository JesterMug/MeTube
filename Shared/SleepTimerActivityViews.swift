#if os(iOS)
import ActivityKit
import AppIntents
import SwiftUI

// The sleep timer's Live Activity, shared by the app (which starts and ends it) and the widget
// extension (which draws it). The countdown runs by itself on the Lock Screen and in the Dynamic
// Island: the app says when the timer ends, not every second that passes.

struct SleepTimerActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// When playback stops. Nil when it stops at the end of the video instead.
        var endsAt: Date?
        /// When the countdown began (the start of its bar).
        var startedAt: Date

        /// The stretch counted down. Never back to front, whatever the clock did.
        var interval: ClosedRange<Date>? { endsAt.map { min(startedAt, $0)...$0 } }
    }
}

/// "15 More Minutes" on the Live Activity. It runs in the app, which holds the timer.
struct ExtendSleepTimerActivityIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Add 15 Minutes to the Sleep Timer"
    static let isDiscoverable = false

    @MainActor func perform() async throws -> some IntentResult {
        SleepTimerActions.extend?()
        return .result()
    }
}

/// "Turn Off" on the Live Activity.
struct CancelSleepTimerActivityIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Turn Off the Sleep Timer"
    static let isDiscoverable = false

    @MainActor func perform() async throws -> some IntentResult {
        SleepTimerActions.cancel?()
        return .result()
    }
}

/// Set by the app as it starts (the widget extension leaves them empty: it never runs these itself).
@MainActor
enum SleepTimerActions {
    static var extend: (() -> Void)?
    static var cancel: (() -> Void)?
}

/// The moon on KoTube's red.
struct SleepTimerActivityGlyph: View {
    var body: some View {
        ZStack {
            Circle().fill(koTubeRed.opacity(0.22))
            Image(systemName: "moon.zzz.fill")
                .resizable()
                .scaledToFit()
                .padding(.all, 9)
                .foregroundStyle(koTubeRed)
        }
        .accessibilityHidden(true)
    }
}

/// The time left, counting down by itself.
struct SleepTimerActivityCountdown: View {
    let interval: ClosedRange<Date>

    var body: some View {
        Text(timerInterval: interval, countsDown: true)
            .monospacedDigit()
            .multilineTextAlignment(.trailing)
            // One line always: it shrinks a little before it would ever wrap.
            .lineLimit(1)
            .minimumScaleFactor(0.6)
    }
}

/// The two buttons: more time (a timed stop only) and off.
struct SleepTimerActivityButtons: View {
    let isTimed: Bool

    var body: some View {
        HStack(spacing: 10) {
            if isTimed {
                Button(intent: ExtendSleepTimerActivityIntent()) {
                    Label("15 Minutes", systemImage: "plus").frame(maxWidth: .infinity)
                }
                .accessibilityLabel("15 more minutes")
            }
            Button(intent: CancelSleepTimerActivityIntent()) {
                Label("Turn Off", systemImage: "xmark").frame(maxWidth: .infinity)
            }
        }
        .buttonStyle(.bordered)
        .tint(koTubeRed)
        .font(.subheadline.weight(.semibold))
    }
}

/// The Lock Screen (and the banner on iPhones without the Dynamic Island).
struct SleepTimerActivityLockScreen: View {
    let state: SleepTimerActivityAttributes.ContentState
    /// The end time has passed and the app hasn't said so yet.
    let isStale: Bool

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                SleepTimerActivityGlyph().frame(width: 46, height: 46)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Sleep Timer").font(.headline).lineLimit(1)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let interval = state.interval, !isStale {
                    SleepTimerActivityCountdown(interval: interval)
                        .font(.title2.weight(.semibold))
                        .frame(maxWidth: 110, alignment: .trailing)
                }
            }
            if let interval = state.interval, !isStale {
                ProgressView(timerInterval: interval, countsDown: true) { EmptyView() } currentValueLabel: { EmptyView() }
                    .tint(koTubeRed)
                    .accessibilityHidden(true)
            }
            // (Out of date, there's still a way to clear it: Turn Off.)
            SleepTimerActivityButtons(isTimed: state.endsAt != nil && !isStale)
        }
        .padding(16)
    }

    private var detail: String {
        if isStale { return "KoTube has stopped playing" }
        return state.endsAt == nil ? "Stops when this video ends" : "Stops playing"
    }
}
#endif
