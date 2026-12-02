#if DEBUG
import Foundation
import SwiftData

extension EngineCheck {
    /// `KoTube --sync-report`: what this device's library holds, to compare with another device's
    /// (counts by profile, copies not yet folded together, the newest History). Reads only.
    @MainActor
    static func syncReportAndExit() -> Never {
        let context = ModelContext(LibraryStore.shared)
        func count<M: PersistentModel>(_ type: M.Type) -> Int { (try? context.fetchCount(FetchDescriptor<M>())) ?? -1 }
        print("Subscriptions \(count(Subscription.self)) · History \(count(WatchRecord.self)) · Sittings \(count(WatchSession.self))")
        print("Playlists \(count(Playlist.self)) · Playlist videos \(count(PlaylistItem.self)) · Groups \(count(ChannelGroup.self)) · Group channels \(count(GroupMember.self))")
        print("Channel settings \(count(ChannelSettings.self)) · Profiles \(count(Profile.self)) · Notes \(count(RecapNote.self))")
        let records = (try? context.fetch(FetchDescriptor<WatchRecord>(sortBy: [SortDescriptor(\.lastWatched, order: .reverse)]))) ?? []
        var byProfile: [String: Int] = [:], seen: [String: Int] = [:]
        for record in records {
            byProfile[record.profileId.isEmpty ? "main" : record.profileId, default: 0] += 1
            seen[record.profileId + "/" + record.videoId, default: 0] += 1
        }
        print("History by profile: \(byProfile.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "))")
        print("History copies not yet folded: \(seen.values.filter { $0 > 1 }.count)")
        let format = Date.FormatStyle(date: .abbreviated, time: .standard)
        for record in records.prefix(15) {
            print("  \(record.lastWatched.formatted(format))  \(Int(record.position))s/\(record.lengthSeconds ?? 0)s  \(record.videoId)  \(record.title.prefix(50))")
        }
        exit(0)
    }
}
#endif
