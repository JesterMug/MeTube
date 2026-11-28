#if os(iOS) || os(macOS)
import AppIntents

/// What Control Center's KoTube controls do. Built into both the app and the widget extension (the
/// control names the action; the app performs it): each brings KoTube forward and acts there, through
/// `ControlActions.perform`, which the app sets as it starts.
struct PlayWatchLaterControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Play Watch Later"
    static let description = IntentDescription("Plays Watch Later from the newest video.")
    static let supportedModes: IntentModes = .foreground
    /// Shortcuts already has Play Watch Later (with a Shuffle option).
    static let isDiscoverable = false

    @MainActor func perform() async throws -> some IntentResult {
        ControlActions.perform?(.watchLater(shuffled: false))
        return .result()
    }
}

struct PickForMeControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Pick for Me"
    static let description = IntentDescription("Chooses something from Watch Later that fits the time you have.")
    static let supportedModes: IntentModes = .foreground
    static let isDiscoverable = false

    @MainActor func perform() async throws -> some IntentResult {
        ControlActions.perform?(.pickForMe)
        return .result()
    }
}

/// Set by the app as it starts (the widget extension leaves it empty: it never runs these itself).
@MainActor
enum ControlActions {
    static var perform: ((DeepLink) -> Void)?
}
#endif
