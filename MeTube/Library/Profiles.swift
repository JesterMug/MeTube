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
/// Synced with its personal fields end-to-end encrypted in iCloud (see `Legacy` for the records
/// from before, which are moved into these).
typealias Profile = SealedProfile

@Model
final class SealedProfile: LibraryCopy {
    /// This copy's own ID, the same on every device: picks which of two identical copies stays (see
    /// `LibraryStore.mergeDuplicates`).
    var copyId: String = UUID().uuidString
    var profileId: String = ""
    @Attribute(.allowsCloudEncryption) var name: String = ""
    var colorIndex: Int = 0
    var createdAt: Date = Date.now
    /// A square JPEG (`ProfilePhoto.side` pixels), synced as an iCloud asset. Nil: the colour and initial.
    @Attribute(.externalStorage) var photo: Data?

    init(profileId: String = UUID().uuidString, name: String, colorIndex: Int) {
        self.profileId = profileId
        self.name = name
        self.colorIndex = colorIndex
    }

    var color: Color { Profiles.color(colorIndex) }

    /// Someone has set this profile up: it has a photo, or a name other than the placeholder every
    /// library starts with. Both sync, so a profile set up on one device is set up on all of them
    /// (and nothing new is added to what iCloud stores).
    var isSetUp: Bool {
        setUpRank > 0
    }
}

enum Profiles {
    static let mainId = ""
    static let currentKey = "profile.current"

    /// The profile this device is showing. Read anywhere (model initialisers stamp new records with it).
    static var currentId: String { UserDefaults.standard.string(forKey: currentKey) ?? mainId }

    static let shades: [AccentShade] = [
        AccentShade(0.95, 0.27, 0.27), AccentShade(0.2, 0.52, 0.98), AccentShade(0.2, 0.72, 0.4), AccentShade(0.98, 0.62, 0.1),
        AccentShade(0.62, 0.38, 0.95), AccentShade(0.1, 0.72, 0.78), AccentShade(0.95, 0.35, 0.65), AccentShade(0.55, 0.55, 0.6),
    ]
    static let palette: [Color] = shades.map(\.color)
    /// The same colours, deep enough for white words on them (and to be read as words on white).
    static let deepPalette: [Color] = shades.map { $0.deepened().color }

    /// The accent as words on a light page and on a dark one. (Red is KoTube's own, as the accent is.)
    private static let wordShades = [AccentShade(1.0, 0.27, 0.23)] + shades.dropFirst()
    static let wordsOnLight: [Color] = wordShades.map { $0.deepened(to: 7).color }
    static let wordsOnDark: [Color] = wordShades.map { $0.lightened(to: 7.4).color }

    static let colorNames = ["Red", "Blue", "Green", "Orange", "Purple", "Teal", "Pink", "Grey"]

    static func color(_ index: Int) -> Color { palette[((index % palette.count) + palette.count) % palette.count] }

    static let mainDefaultName = "Me"

    /// This device has been through profile setup (or found the profile already set up). The profile
    /// carries the real answer (`Profile.isSetUp`, which syncs); this only stops a device asking twice
    /// about a profile whose owner chose to keep the placeholder name.
    static let setUpKey = "profile.setUp"
    static var askedHere: Bool { UserDefaults.standard.bool(forKey: setUpKey) }
    static func markSetUp() { UserDefaults.standard.set(true, forKey: setUpKey) }

    /// The setup sheet is up and has been typed in (see `ProfileEditor.touched`).
    @MainActor static var editingSetup = false

    /// Setup is asked for only when no device has done it for this profile.
    static func needsSetUp(_ profile: Profile) -> Bool { !profile.isSetUp && !askedHere }
}

/// A colour by its parts, so how well white reads on it can be worked out.
struct AccentShade: Equatable {
    var red: Double, green: Double, blue: Double
    init(_ red: Double, _ green: Double, _ blue: Double) { (self.red, self.green, self.blue) = (red, green, blue) }

    var color: Color { Color(red: red, green: green, blue: blue) }

    /// White's contrast against it (WCAG): 1 is none, 21 the most there is.
    var contrastWithWhite: Double {
        func linear(_ part: Double) -> Double { part <= 0.04045 ? part / 12.92 : pow((part + 0.055) / 1.055, 2.4) }
        return 1.05 / (0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue) + 0.05)
    }

    /// Darkened, the hue kept, only as far as it needs. (KoTube's own red already is deep enough.)
    func deepened(to least: Double = 3.4) -> AccentShade {
        var shade = self
        while shade.contrastWithWhite < least { shade = AccentShade(shade.red * 0.98, shade.green * 0.98, shade.blue * 0.98) }
        return shade
    }

    /// Towards white, until it reads as words on a dark page.
    func lightened(to least: Double = 5.5) -> AccentShade {
        var shade = self
        while 21 / shade.contrastWithWhite < least { shade = AccentShade(1 - (1 - shade.red) * 0.97, 1 - (1 - shade.green) * 0.97, 1 - (1 - shade.blue) * 0.97) }
        return shade
    }
}

/// Which profile is showing, observed by the root view (which rebuilds every page when it changes).
@MainActor @Observable
final class ProfileState {
    static let shared = ProfileState()

    private(set) var currentId: String = Profiles.currentId
    /// The colour of the profile showing, by its place in the palette. Remembered between launches,
    /// so the app opens in the right colour before the library has been read.
    private(set) var accentIndex: Int = UserDefaults.standard.integer(forKey: ProfileState.accentKey)
    private static let accentKey = "profile.accentIndex"

    /// The app's accent: the profile's colour. Red is KoTube's own red, as it always was.
    var accent: Color { shownIndex == 0 ? .brandRed : Profiles.color(shownIndex) }

    /// The accent under white words (a prominent button), and as words on a white page.
    var deepAccent: Color { shownIndex == 0 ? .brandRed : Profiles.deepPalette[shownIndex] }

    var shownIndex: Int { ((index % Profiles.shades.count) + Profiles.shades.count) % Profiles.shades.count }

    private var index: Int {
        #if DEBUG
        // `--demo-accent N`: the app in palette colour N, to check how each looks.
        if let flag = CommandLine.arguments.firstIndex(of: "--demo-accent"), let index = CommandLine.arguments.dropFirst(flag + 1).first.flatMap(Int.init) { return index }
        #endif
        return accentIndex
    }

    /// The profiles as they are now (at launch, after a switch, an edit, or a sync): the accent
    /// follows the one showing.
    func noteAccent(in profiles: [Profile]) {
        guard let index = profiles.profile(currentId)?.colorIndex, index != accentIndex else { return }
        UserDefaults.standard.set(index, forKey: Self.accentKey)
        withAnimation(.smooth(duration: 0.3)) { accentIndex = index }
    }

    /// Bumped when the profile showing is emptied (Reset Profile): every page is rebuilt, as it is for
    /// another profile, so none goes on holding rows that no longer exist.
    private(set) var resets = 0
    func libraryWasErased() { resets += 1 }
    /// Apple TV asks who's watching once per launch.
    var askedWhoIsWatching = false

    /// Shows another profile. What was playing stops (its history would otherwise land in the new
    /// profile), and the feed's group filter and the queue start fresh.
    func switchTo(_ id: String) {
        guard id != currentId else { return }
        NowPlaying.shared.stop()
        PlayQueue.shared.reset()
        AutoplayMemory.shared.forget()
        if SiriContext.talksToSystem { KoTubeShortcuts.updateAppShortcutParameters() }
        UserDefaults.standard.set(id, forKey: Profiles.currentKey)
        UserDefaults.standard.set("", forKey: FeedFilter.groupKey)
        FeedFilters.shared.channelId = nil
        RecentSearches.shared.profileChanged()
        #if !os(tvOS)
        // Spotlight holds one profile's library at a time: emptied and filled with the new one's.
        Task { @MainActor in LibraryIndex.rebuild() }
        #endif
        // The whole window cross-fades to the other library rather than snapping.
        PlayedLists.shared.open(profile: id)
        withAnimation(.smooth(duration: 0.35)) { currentId = id }
    }

    /// The profile showing was deleted (here, or on another device): back to the main one.
    func checkStillExists(in profiles: [Profile]) {
        guard currentId != Profiles.mainId, !profiles.contains(where: { $0.profileId == currentId }) else { return }
        // A library iCloud hasn't filled yet hasn't got the profile yet either: not gone, still coming.
        guard !LibraryStore.isSyncing || CloudSync.importedOnce else { return }
        switchTo(Profiles.mainId)
    }
}

extension Array where Element == Profile {
    /// The profile with this ID. For a moment after iCloud delivers there can be two copies of one
    /// profile (each device makes the main one for itself; `mergeDuplicates` folds them together a
    /// few seconds later): the copy someone set up is the one to show, never the blank one.
    func profile(_ id: String) -> Profile? {
        var best: Profile?
        for candidate in self where candidate.profileId == id {
            if let current = best, current.setUpRank >= candidate.setUpRank { continue }
            best = candidate
        }
        return best
    }

    /// One of each profile (see `profile(_:)`), in the order given.
    var distinct: [Profile] {
        var seen = Set<String>()
        return compactMap { seen.insert($0.profileId).inserted ? profile($0.profileId) : nil }
    }
}

extension LibraryMaintenance {
    /// Nothing subscribed to, watched or saved: what a new install looks like before iCloud delivers.
    func isEmpty(profile: String) -> Bool {
        var subscriptions = FetchDescriptor<Subscription>(predicate: #Predicate { $0.profileId == profile })
        subscriptions.fetchLimit = 1
        var watched = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile })
        watched.fetchLimit = 1
        var saved = FetchDescriptor<PlaylistItem>(predicate: #Predicate { $0.profileId == profile })
        saved.fetchLimit = 1
        return ((try? modelContext.fetchCount(subscriptions)) ?? 0) == 0 && ((try? modelContext.fetchCount(watched)) ?? 0) == 0
            && ((try? modelContext.fetchCount(saved)) ?? 0) == 0
    }
}

extension Profile {
    /// How much of the profile someone has filled in: what decides which of two copies is kept.
    var setUpRank: Int { (photo != nil ? 2 : 0) + (!name.isEmpty && name != Profiles.mainDefaultName ? 1 : 0) }
}

extension ModelContext {
    /// Every profile, the main one first. The main profile is created (as "Me") the first time it's needed.
    func profiles() -> [Profile] {
        let all = (try? fetch(FetchDescriptor<Profile>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        return all.sorted { ($0.profileId == Profiles.mainId ? 0 : 1, $0.createdAt) < ($1.profileId == Profiles.mainId ? 0 : 1, $1.createdAt) }.distinct
    }

    @discardableResult
    func mainProfile() -> Profile {
        let main = Profiles.mainId
        if let existing = ((try? fetch(FetchDescriptor<Profile>(predicate: #Predicate { $0.profileId == main }))) ?? []).profile(main) { return existing }
        let profile = Profile(profileId: main, name: Profiles.mainDefaultName, colorIndex: 0)
        profile.createdAt = .distantPast
        insert(profile)
        saveOrLog()
        return profile
    }

    /// The first colour no profile uses yet (so new profiles are easy to tell apart).
    func unusedProfileColor() -> Int {
        let all = profiles()
        let used = Set(all.map(\.colorIndex))
        return (0..<Profiles.palette.count).first { !used.contains($0) } ?? all.count % Profiles.palette.count
    }

    @discardableResult
    func addProfile(named name: String, colorIndex: Int? = nil) -> Profile {
        mainProfile()
        let profile = Profile(name: name, colorIndex: colorIndex ?? unusedProfileColor())
        insert(profile)
        saveOrLog()
        return profile
    }

    /// Deletes a profile and everything in its library. (The main profile can't be deleted.) Whether it could.
    func deleteProfile(_ profile: Profile) -> Bool {
        let id = profile.profileId
        guard id != Profiles.mainId else { return false }
        return eraseLibrary(ofProfile: id, alsoDeleting: profile)
    }

    /// Empties a profile: everything in its library goes, on all devices; its name, picture and
    /// colour stay. (Any profile, the main one too.) Whether it could.
    func resetProfile(_ profile: Profile) -> Bool {
        eraseLibrary(ofProfile: profile.profileId, alsoDeleting: nil)
    }

    private func eraseLibrary(ofProfile id: String, alsoDeleting profile: Profile?) -> Bool {
        // (What's waiting to be saved goes first: undoing a refused erase mustn't take it too.)
        saveOrLog()
        Task { @MainActor in NowWatching.shared.removedAll(profile: id) }
        do {
            try delete(model: Subscription.self, where: #Predicate { $0.profileId == id })
            try delete(model: WatchRecord.self, where: #Predicate { $0.profileId == id })
            try delete(model: ChannelSettings.self, where: #Predicate { $0.profileId == id })
            try delete(model: Playlist.self, where: #Predicate { $0.profileId == id })
            try delete(model: PlaylistItem.self, where: #Predicate { $0.profileId == id })
            try delete(model: ChannelGroup.self, where: #Predicate { $0.profileId == id })
            try delete(model: GroupMember.self, where: #Predicate { $0.profileId == id })
            try delete(model: WatchSession.self, where: #Predicate { $0.profileId == id })
            try delete(model: RecapNote.self, where: #Predicate { $0.profileId == id })
            if let profile { delete(profile) }
            try save()
        } catch {
            // Not gone from the library: what this device keeps beside it stays too, so the two still agree.
            Log.library.error("profile not erased: \(error.logged, privacy: .public)")
            rollback()
            return false
        }
        NotificationCenter.default.post(name: NotificationCenter.historyEmptied, object: nil)
        if profile != nil { Task { @MainActor in SharedPlaylists.shared.profileDeleted(id) } }
        TasteSync.forgetMade(id)
        TasteProfile.erase(id)
        Task { @MainActor in PlayedLists.erase(id) }
        #if !os(tvOS)
        TakeoutImporter.Snapshot.forget(profile: id)
        #endif
        // What this device alone keeps for the profile.
        let name = id.isEmpty ? "main" : id
        UserDefaults.standard.removeObject(forKey: id.isEmpty ? "search.recent" : "search.recent.\(id)")
        UserDefaults.standard.removeObject(forKey: "watchLog.backfilled.\(name)")
        // Its saved feed and Top Picks: built from the library that's gone.
        for file in id.isEmpty ? ["feed", "top-picks", "top-picks-v2", "top-picks-v3", "top-picks-shown", "top-picks-shown-v2"]
            : ["feed-\(id)", "top-picks-\(id)", "top-picks-v2-\(id)", "top-picks-v3-\(id)", "top-picks-shown-\(id)", "top-picks-shown-v2-\(id)"] {
            try? FileManager.default.removeItem(at: URL.cachesDirectory.appending(path: "MeTube/\(file).json"))
        }
        return true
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
