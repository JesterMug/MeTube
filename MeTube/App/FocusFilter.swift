// KoTube's Focus filter (iPhone, iPad and Mac). In a Focus's settings, under Focus Filters, KoTube can
// be given a profile to show and be told to hide Shorts or turn Autoplay off while that Focus is on.
// When the Focus ends, each of those goes back to how it was, unless it was changed by hand since.
#if os(iOS) || os(macOS)
import AppIntents
import Foundation

struct KoTubeFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Set KoTube for a Focus"
    static let description = IntentDescription("Chooses whose library KoTube shows while a Focus is on, and whether Shorts and Autoplay are off.")

    @Parameter(title: "Profile", description: "The profile KoTube shows while this Focus is on. Leave empty to keep the one showing.")
    var profile: ProfileEntity?

    @Parameter(title: "Hide Shorts", description: "Keeps Shorts out of KoTube while this Focus is on.", default: false)
    var hidesShorts: Bool

    @Parameter(title: "Turn Autoplay Off", description: "Nothing plays by itself after a video ends while this Focus is on.", default: false)
    var stopsAutoplay: Bool

    var displayRepresentation: DisplayRepresentation {
        let parts = [profile.map { $0.name }, hidesShorts ? "No Shorts" : nil, stopsAutoplay ? "Autoplay off" : nil].compactMap { $0 }
        return DisplayRepresentation(title: "KoTube", subtitle: parts.isEmpty ? "No changes" : "\(parts.joined(separator: " · "))")
    }

    @MainActor func perform() async throws -> some IntentResult {
        KoTubeFocus.apply(wanted)
        return .result()
    }

    var wanted: KoTubeFocus.Wanted {
        .init(profile: profile.map { $0.id == ProfileEntityQuery.mainKey ? Profiles.mainId : $0.id }, hidesShorts: hidesShorts, stopsAutoplay: stopsAutoplay)
    }
}

@MainActor
enum KoTubeFocus {
    /// What a Focus asks of KoTube. Nothing asked is what the system sends when the Focus ends.
    struct Wanted: Equatable {
        var profile: String?
        var hidesShorts = false
        var stopsAutoplay = false
    }

    /// The profile a Focus switched away from and the one it switched to, so it can go back.
    struct Kept: Codable, Equatable {
        var profileBefore: String
        var profileSet: String
    }

    /// The profile there was before a Focus changed it. If it was changed by hand since, or the one
    /// before is gone, that is the one showing now.
    static func base(now: String, kept: Kept?, profileExists: (String) -> Bool) -> String {
        guard let kept, now == kept.profileSet, profileExists(kept.profileBefore) else { return now }
        return kept.profileBefore
    }

    /// The profile a Focus wants shown, and what to keep so it can go back.
    static func target(from base: String, wanted: String?, profileExists: (String) -> Bool) -> (profile: String, kept: Kept?) {
        guard let wanted, wanted != base, profileExists(wanted) else { return (base, nil) }
        return (wanted, Kept(profileBefore: base, profileSet: wanted))
    }

    /// The same Focus asked again (KoTube opened while it's on, say) after a profile was chosen by hand
    /// during it: that choice stands.
    static func choseByHand(now: String, kept: Kept?, wanted: String?) -> Bool {
        guard let kept, let wanted else { return false }
        return wanted == kept.profileSet && now != kept.profileSet
    }

    private static let keptKey = "focus.kept"
    /// A profile to switch to once no video is open (switching closes what's open).
    private static var waiting: Task<Void, Never>?

    static func apply(_ wanted: Wanted) {
        let defaults = UserDefaults.standard
        // Shorts and Autoplay: held off here, on this device, for as long as the Focus asks. The
        // settings themselves aren't written, so nothing is sent to other devices or needs putting back.
        let shortsShown = PlaybackPreferences.showShorts
        defaults.set(wanted.hidesShorts, forKey: PlaybackPreferences.shortsHiddenByFocusKey)
        if PlaybackPreferences.showShorts != shortsShown {
            YouTubeEngine.shared.applyShortsPreference()
            SearchCache.clear()
            AppState.front?.requestFeedRefresh()
        }
        if PlayQueue.shared.heldByFocus != wanted.stopsAutoplay { PlayQueue.shared.heldByFocus = wanted.stopsAutoplay }

        // The profile: switched, and remembered so the end of the Focus can switch back.
        let kept = defaults.data(forKey: keptKey).flatMap { try? JSONDecoder().decode(Kept.self, from: $0) }
        let now = ProfileState.shared.currentId
        if choseByHand(now: now, kept: kept, wanted: wanted.profile) {
            waiting?.cancel()
            waiting = nil
            return
        }
        let before = base(now: now, kept: kept, profileExists: exists)
        let (profile, keeping) = target(from: before, wanted: wanted.profile, profileExists: exists)
        // (Kept as the switch is made: one still waiting hasn't changed anything to put back.)
        func keep() {
            if let keeping, let data = try? JSONEncoder().encode(keeping) { defaults.set(data, forKey: keptKey) }
            else { defaults.removeObject(forKey: keptKey) }
        }

        waiting?.cancel()
        waiting = nil
        guard profile != now else { return keep() }
        // Switching profile closes the video that's open, playing or paused. So it waits until none is.
        guard videoOpen else {
            keep()
            return ProfileState.shared.switchTo(profile)
        }
        waiting = Task {
            while !Task.isCancelled, videoOpen { try? await Task.sleep(for: .seconds(15)) }
            // Still wanted, and the profile wasn't changed by hand meanwhile.
            guard !Task.isCancelled else { return }
            // (Kept either way: with one chosen by hand, the Focus asking again leaves that choice alone.)
            keep()
            guard ProfileState.shared.currentId == now, exists(profile) else { return }
            ProfileState.shared.switchTo(profile)
        }
    }

    private static var videoOpen: Bool { NowPlaying.shared.playing != nil || PlaybackSession.anythingPlaying }

    private static func exists(_ id: String) -> Bool {
        id == Profiles.mainId || LibraryStore.shared.mainContext.profiles().contains { $0.profileId == id }
    }

    /// As the app starts: a Focus may have begun while KoTube wasn't running. Only a filter the system
    /// hands over is applied. With none to read, things are left as they are (the system tells KoTube
    /// itself when a Focus ends).
    static func catchUp() {
        guard SiriContext.talksToSystem else { return }
        Task {
            guard let filter = try? await KoTubeFocusFilter.current else { return }
            apply(filter.wanted)
        }
    }
}
#endif
