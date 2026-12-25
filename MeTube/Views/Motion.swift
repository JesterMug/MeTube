import os
import SwiftUI

/// How things move: five springs, used everywhere. With Reduce Motion on, each is a short fade.
extension Animation {
    /// Presses and toggles, small changes of state.
    static var press: Animation { Motion.spring(0.28, 0) }
    /// Hearts, counts and badges.
    static var pop: Animation { Motion.spring(0.32, 0.38) }
    /// Things that click into place: tabs, steps, focus.
    static var click: Animation { Motion.spring(0.42, 0.28) }
    /// Panels and pages, lists changing.
    static var soft: Animation { Motion.spring(0.45, 0.12) }
    /// The video travelling: into its page, down to small.
    static var flight: Animation { Motion.spring(0.52, 0.14) }
}

enum Motion {
    private static let reduced = OSAllocatedUnfairLock(initialState: false)
    static var isReduced: Bool { reduced.withLock { $0 } }

    static func spring(_ duration: Double, _ bounce: Double) -> Animation {
        isReduced ? .easeOut(duration: 0.15) : .spring(duration: duration, bounce: bounce)
    }

    /// Follows the setting from launch (an animation is asked for from anywhere, the setting only on the main thread).
    @MainActor static func follow() {
        #if os(macOS)
        let read = { @MainActor in NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        let center = NSWorkspace.shared.notificationCenter, name = NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
        #else
        let read = { @MainActor in UIAccessibility.isReduceMotionEnabled }
        let center = NotificationCenter.default, name = UIAccessibility.reduceMotionStatusDidChangeNotification
        #endif
        let now = read()
        reduced.withLock { $0 = now }
        Task { @MainActor in
            for await _ in center.notifications(named: name).map({ _ in () }) {
                let now = read()
                reduced.withLock { $0 = now }
            }
        }
    }
}

/// What the hand feels. An iPhone taps, a Mac's trackpad clicks, and Apple TV and iPad have neither.
enum Feel {
    /// A button under the finger.
    case tap
    /// One step of many: a tab, a choice, a chapter passed.
    case tick
    /// Saved, liked, added.
    case done
    /// Something big settling into place.
    case land

    var feedback: SensoryFeedback {
        #if os(macOS)
        switch self {
        case .land: .levelChange
        case .tap, .tick, .done: .alignment
        }
        #else
        switch self {
        case .tap: .impact(weight: .light)
        case .tick: .selection
        case .done: .success
        case .land: .impact(flexibility: .soft, intensity: 0.7)
        }
        #endif
    }
}

extension View {
    func feels<T: Equatable>(_ feel: Feel, trigger: T) -> some View { sensoryFeedback(feel.feedback, trigger: trigger) }

    func feels<T: Equatable>(_ feel: Feel, trigger: T, when: @escaping (T, T) -> Bool) -> some View {
        sensoryFeedback(feel.feedback, trigger: trigger, condition: when)
    }
}
