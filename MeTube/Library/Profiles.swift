import Foundation
import Observation
import SwiftData
import SwiftUI

/// Someone who watches on this library: their own subscriptions, history, Watch Later, likes,
/// playlists, groups and per-channel settings. Profiles sync through iCloud like everything else;
/// which one is showing is chosen on each device.
///
/// Every library record carries the `profileId` it belongs to. "" is the main profile: everything
/// saved before profiles existed (and anything an older version of the app saves) belongs to it, so
/// nothing needs migrating.
@Model
final class Profile {
    var profileId: String = ""
    var name: String = ""
    var colorIndex: Int = 0
    var createdAt: Date = Date.now
    /// A small square JPEG (256 px), synced as an iCloud asset. Nil: the colour and initial.
    @Attribute(.externalStorage) var photo: Data?

    init(profileId: String = UUID().uuidString, name: String, colorIndex: Int) {
        self.profileId = profileId
        self.name = name
        self.colorIndex = colorIndex
    }

    var color: Color { Profiles.palette[colorIndex % Profiles.palette.count] }
    var initial: String { name.first.map { String($0).uppercased() } ?? "?" }
}

enum Profiles {
    static let mainId = ""
    static let currentKey = "profile.current"

    /// The profile this device is showing. Read anywhere (model initialisers stamp new records with it).
    static var currentId: String { UserDefaults.standard.string(forKey: currentKey) ?? mainId }

    static let palette: [Color] = [
        Color(red: 0.95, green: 0.27, blue: 0.27), Color(red: 0.2, green: 0.52, blue: 0.98),
        Color(red: 0.2, green: 0.72, blue: 0.4), Color(red: 0.98, green: 0.62, blue: 0.1),
        Color(red: 0.62, green: 0.38, blue: 0.95), Color(red: 0.1, green: 0.72, blue: 0.78),
        Color(red: 0.95, green: 0.35, blue: 0.65), Color(red: 0.55, green: 0.55, blue: 0.6),
    ]

    static let mainDefaultName = "Me"
}

/// Which profile is showing, observed by the root view (which rebuilds every page when it changes).
@MainActor @Observable
final class ProfileState {
    static let shared = ProfileState()

    private(set) var currentId: String = Profiles.currentId
    /// Apple TV asks who's watching once per launch.
    var askedWhoIsWatching = false

    /// Shows another profile. What was playing stops (its history would otherwise land in the new
    /// profile), and the feed's group filter and the queue start fresh.
    func switchTo(_ id: String) {
        guard id != currentId else { return }
        NowPlaying.shared.stop()
        PlayQueue.shared.clear()
        UserDefaults.standard.set(id, forKey: Profiles.currentKey)
        UserDefaults.standard.set("", forKey: FeedFilter.groupKey)
        RecentSearches.shared.profileChanged()
        currentId = id
    }
}

extension ModelContext {
    /// Every profile, the main one first. The main profile is created (as "Me") the first time it's needed.
    func profiles() -> [Profile] {
        let all = (try? fetch(FetchDescriptor<Profile>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        return all.sorted { ($0.profileId == Profiles.mainId ? 0 : 1, $0.createdAt) < ($1.profileId == Profiles.mainId ? 0 : 1, $1.createdAt) }
    }

    @discardableResult
    func mainProfile() -> Profile {
        let main = Profiles.mainId
        if let existing = try? fetch(FetchDescriptor<Profile>(predicate: #Predicate { $0.profileId == main })).first { return existing }
        let profile = Profile(profileId: main, name: Profiles.mainDefaultName, colorIndex: 0)
        profile.createdAt = .distantPast
        insert(profile)
        try? save()
        return profile
    }

    @discardableResult
    func addProfile(named name: String) -> Profile {
        mainProfile()
        let used = Set(profiles().map(\.colorIndex))
        let color = (0..<Profiles.palette.count).first { !used.contains($0) } ?? profiles().count
        let profile = Profile(name: name, colorIndex: color)
        insert(profile)
        try? save()
        return profile
    }

    /// Deletes a profile and everything in its library. (The main profile can't be deleted.)
    func deleteProfile(_ profile: Profile) {
        let id = profile.profileId
        guard id != Profiles.mainId else { return }
        try? delete(model: Subscription.self, where: #Predicate { $0.profileId == id })
        try? delete(model: WatchRecord.self, where: #Predicate { $0.profileId == id })
        try? delete(model: ChannelSettings.self, where: #Predicate { $0.profileId == id })
        try? delete(model: Playlist.self, where: #Predicate { $0.profileId == id })
        try? delete(model: PlaylistItem.self, where: #Predicate { $0.profileId == id })
        try? delete(model: ChannelGroup.self, where: #Predicate { $0.profileId == id })
        delete(profile)
        try? save()
    }
}

// MARK: Per-profile filters

// Each one captures the profile showing when it's built; the root view rebuilds every page (and with
// them their queries) when the profile changes.

extension Subscription {
    static var inProfile: Predicate<Subscription> { let id = Profiles.currentId; return #Predicate { $0.profileId == id } }
}
extension WatchRecord {
    static var inProfile: Predicate<WatchRecord> { let id = Profiles.currentId; return #Predicate { $0.profileId == id } }
}
extension ChannelSettings {
    static var inProfile: Predicate<ChannelSettings> { let id = Profiles.currentId; return #Predicate { $0.profileId == id } }
}
extension Playlist {
    static var inProfile: Predicate<Playlist> { let id = Profiles.currentId; return #Predicate { $0.profileId == id } }
}
extension PlaylistItem {
    static var inProfile: Predicate<PlaylistItem> { let id = Profiles.currentId; return #Predicate { $0.profileId == id } }
}
extension ChannelGroup {
    static var inProfile: Predicate<ChannelGroup> { let id = Profiles.currentId; return #Predicate { $0.profileId == id } }
}
