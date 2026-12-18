import SwiftUI
import Foundation

/// The quality videos play at, as Settings lists it. A quality picked in the player is kept here too
/// (see `PlaybackPreferences.qualityHeight`), so the next video opens at the same one. Auto lets the
/// player choose.
enum VideoQuality: Int, CaseIterable, Identifiable {
    case auto = 0, p2160 = 2160, p1440 = 1440, p1080 = 1080, p720 = 720, p480 = 480, p360 = 360, p240 = 240, p144 = 144

    var id: Int { rawValue }
    var label: String { self == .auto ? "Auto" : rawValue == 2160 ? "4K (2160p)" : "\(rawValue)p" }

    /// The choice for a kept height: that one, or the nearest below it (the smallest for anything lower).
    init(nearest height: Int) {
        guard height > 0 else { self = .auto; return }
        let picks = Self.allCases.filter { $0 != .auto }
        self = picks.first { $0.rawValue <= height } ?? picks.last ?? .auto
    }
}

/// SponsorBlock categories (https://wiki.sponsor.ajay.app/w/Segment_Categories).
enum SponsorCategory: String, CaseIterable, Identifiable {
    case sponsor, selfpromo, interaction, intro, outro, preview, music_offtopic, filler

    var id: String { rawValue }
    var label: String {
        switch self {
        case .sponsor: "Sponsor"
        case .selfpromo: "Self-Promotion"
        case .interaction: "Interaction Reminder"
        case .intro: "Intro Animation"
        case .outro: "Endcards and Credits"
        case .preview: "Preview and Recap"
        case .music_offtopic: "Non-Music in Music Videos"
        case .filler: "Filler Tangent"
        }
    }
    var detail: String {
        switch self {
        case .sponsor: "Paid promotions and ad reads."
        case .selfpromo: "Unpaid plugs: merch, Patreon, other channels."
        case .interaction: "“Like and subscribe” reminders."
        case .intro: "Intro sequences with no content."
        case .outro: "Credits and end screens."
        case .preview: "Recaps of earlier episodes or previews of what's coming."
        case .music_offtopic: "Talking sections in music videos."
        case .filler: "Jokes and tangents not needed for the main content."
        }
    }
    var skipsByDefault: Bool { [.sponsor, .selfpromo, .interaction].contains(self) }
    var settingsKey: String { "sponsorBlock.\(rawValue)" }
}

/// Settings stored in UserDefaults (per device). Views bind the same keys with @AppStorage.
enum PlaybackPreferences {
    static let qualityKey = "playback.quality"
    /// Where Settings kept "Maximum Quality", a ceiling only. Not carried over: as a kept pick it would
    /// hold every video at that one resolution, which nobody chose.
    private static let ceilingKey = "playback.defaultQuality"
    static let speedKey = "playback.defaultSpeed"
    static let sponsorBlockKey = "sponsorBlock.enabled"
    static let speeds: [Double] = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 2.5, 3]

    static var defaults: UserDefaults { .standard }

    /// Keep playing (as sound) with the app in the background or the screen locked (iPhone, iPad).
    static var backgroundPlayback: Bool {
        get { defaults.object(forKey: backgroundKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: backgroundKey) }
    }
    static let backgroundKey = "playback.background"

    /// Leaving a watch page shrinks the video to the mini player (true) or pauses it.
    static var keepsPlayingInMiniPlayer: Bool {
        get { defaults.object(forKey: miniPlayerKey) as? Bool ?? true }
        set { defaults.set(newValue, forKey: miniPlayerKey) }
    }
    static let miniPlayerKey = "playback.miniPlayer"

    /// Shorts appear (feed, search, channel pages) only when this is on. Off by default.
    /// Whether Shorts show now: the setting is on, and no Focus is hiding them on this device.
    static var showShorts: Bool { defaults.bool(forKey: showShortsKey) && !defaults.bool(forKey: shortsHiddenByFocusKey) }
    /// Set by a Focus (see `KoTubeFocus`). The setting itself is left alone, so it isn't carried to
    /// your other devices and is as it was when the Focus ends.
    static let shortsHiddenByFocusKey = "focus.hidesShorts"
    static let showShortsKey = "content.showShorts"

    /// System (default), Light or Dark.
    static let appearanceKey = "display.appearance"

    /// Like and dislike counts from Return YouTube Dislike. On by default.
    static var showDislikes: Bool { defaults.object(forKey: showDislikesKey) as? Bool ?? true }
    static let showDislikesKey = "content.showDislikes"

    /// Community titles and thumbnails from DeArrow instead of the uploader's. Off unless turned on:
    /// a video should look the way its maker published it until someone asks otherwise.
    static var deArrow: Bool { defaults.object(forKey: deArrowKey) as? Bool ?? false }
    static let deArrowKey = "content.deArrow"

    /// Player volume, 0...1, kept between videos.
    static var volume: Float {
        get { defaults.object(forKey: "playback.volume") as? Float ?? 1 }
        set { defaults.set(newValue, forKey: "playback.volume") }
    }

    /// The quality every video opens at: the height last picked (in the player or Settings), 0 for Auto.
    /// Kept on this device only: a 4K pick on a TV shouldn't follow to a phone.
    static var qualityHeight: Int {
        get {
            if defaults.object(forKey: ceilingKey) != nil { defaults.removeObject(forKey: ceilingKey) }
            return max(defaults.integer(forKey: qualityKey), 0)
        }
        set { if newValue != qualityHeight { defaults.set(max(newValue, 0), forKey: qualityKey) } }
    }
    static var defaultSpeed: Double {
        let value = defaults.double(forKey: speedKey)
        return value > 0 ? value : 1
    }
    static var sponsorBlockEnabled: Bool {
        defaults.object(forKey: sponsorBlockKey) as? Bool ?? true
    }
    static func skips(_ category: SponsorCategory) -> Bool {
        defaults.object(forKey: category.settingsKey) as? Bool ?? category.skipsByDefault
    }
    static var skippedCategories: [SponsorCategory] {
        sponsorBlockEnabled ? SponsorCategory.allCases.filter(skips) : []
    }
}

func formatSpeed(_ speed: Double) -> String {
    speed == 1 ? "Normal" : "\(speed.formatted(.number.precision(.fractionLength(0...2))))×"
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
