#if os(iOS)
import ActivityKit
import Foundation
import UIKit

/// Keeps the sleep timer's Live Activity in step with `SleepTimer`: shown while a timer is set, moved
/// when time is added, and gone when the timer fires or is turned off. One at a time.
///
/// Cheap by design: the system counts down by itself, so the app speaks only when the timer changes.
@MainActor
final class SleepTimerActivity {
    static let shared = SleepTimerActivity()

    private typealias State = SleepTimerActivityAttributes.ContentState

    private var activity: Activity<SleepTimerActivityAttributes>?
    private var shown: State?
    /// The activity was swiped away: not brought back for this timer.
    private var declined = false

    private init() {
        // A timer lasts only as long as the app runs: one left showing from an earlier run is over.
        for old in Activity<SleepTimerActivityAttributes>.activities { Task { await old.end(nil, dismissalPolicy: .immediate) } }
        // Only an app in front may start one. A timer set from Siri or a shortcut shows when KoTube is next opened.
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in SleepTimerActivity.shared.sync() }
        }
    }

    /// What the activity should show for the timer as it is (nil: no timer).
    static func state(mode: SleepTimer.Mode, endsAt: Date?, length: TimeInterval, now: Date = .now) -> SleepTimerActivityAttributes.ContentState? {
        switch mode {
        case .off: nil
        case .endOfVideo: .init(endsAt: nil, startedAt: now)
        case .minutes: endsAt.map { .init(endsAt: $0, startedAt: $0.addingTimeInterval(-max(length, 1))) }
        }
    }

    /// What was last asked of the system: each request waits for the one before, so they land in order.
    private var last: Task<Void, Never>?

    private func send(_ work: @escaping @Sendable () async -> Void) {
        let before = last
        last = Task {
            await before?.value
            await work()
        }
    }

    /// A timer was set afresh: it is shown, even if the one before was swiped away.
    func timerSet() {
        declined = false
        sync()
    }

    /// The timer changed (called by `SleepTimer`), or the app came to the front.
    func sync() {
        let timer = SleepTimer.shared
        guard var state = Self.state(mode: timer.mode, endsAt: timer.endsAt, length: timer.length) else {
            declined = false
            return end()
        }
        if let activity, activity.activityState == .dismissed || activity.activityState == .ended {
            self.activity = nil
            shown = nil
            declined = true
        }
        // (An end-of-video stop has no clock: the moment it was first shown is kept.)
        if state.endsAt == nil, let shown, shown.endsAt == nil { state.startedAt = shown.startedAt }
        guard state != shown else { return }
        // (Stopping at the end of a video has no clock: should KoTube be quit meanwhile, it goes out of date
        // after three hours rather than stay up saying so until the system takes it down.)
        let content = ActivityContent(state: state, staleDate: state.endsAt ?? state.startedAt.addingTimeInterval(3 * 3600))
        if let activity {
            shown = state
            send { await activity.update(content) }
        } else if !declined {
            guard ActivityAuthorizationInfo().areActivitiesEnabled, UIApplication.shared.applicationState == .active else { return }
            do {
                activity = try Activity.request(attributes: SleepTimerActivityAttributes(), content: content)
                shown = state
            } catch {
                Log.playback.error("sleep timer activity: \(error.logged, privacy: .public)")
            }
        }
    }

    private func end() {
        shown = nil
        guard let activity else { return }
        self.activity = nil
        send { await activity.end(nil, dismissalPolicy: .immediate) }
    }
}
#endif
