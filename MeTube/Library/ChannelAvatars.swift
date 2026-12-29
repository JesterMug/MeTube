import Foundation
import Observation
import SwiftData

/// Pictures of channels you watch but don't follow (the ones you follow keep theirs with them), and
/// the names of what you've started: Continue Watching shows whose each video is.
@MainActor @Observable
final class ChannelAvatars {
    static let shared = ChannelAvatars()

    /// Channel ID to its picture's address.
    private(set) var known: [String: String] = UserDefaults.standard.dictionary(forKey: key) as? [String: String] ?? [:]

    private static let key = "channels.avatars"
    private static let limit = 300
    /// Videos asked about in this run of the app: once each.
    @ObservationIgnored private var asked: Set<String> = []

    func learned(_ channelId: String?, avatar: String?) {
        guard let channelId, let avatar, !channelId.isEmpty, known[channelId] != avatar else { return }
        if known.count >= Self.limit { known = [:] }
        known[channelId] = avatar
        UserDefaults.standard.set(known, forKey: Self.key)
    }

    /// With Clear History.
    func forgetAll() {
        known = [:]
        UserDefaults.standard.removeObject(forKey: Self.key)
    }

    /// Fills in what videos you've started are missing: a channel, a title, a length, the channel's
    /// picture. One small request for each that's missing something.
    func fill(_ records: [WatchRecord], followed: [String: String], in context: ModelContext) async {
        for record in records.prefix(8) {
            // (Taken out of History, here or on another device, while the one before was asked about.)
            guard !Task.isCancelled else { return }
            guard !record.isDeleted, record.modelContext != nil else { continue }
            let pictured = record.channelId.map { followed[$0] != nil || known[$0] != nil } ?? false
            let complete = record.author?.isEmpty == false && !record.title.isEmpty && record.lengthSeconds != nil && pictured
            guard !complete, asked.insert(record.videoId).inserted else { continue }
            guard let found = try? await YouTubeEngine.shared.quietly(onScreen: true, { try await $0.videoKind(record.videoId) }) else {
                // (Not answered for now: asked about again another time.)
                if EngineRest.shared.isOn() || !Connection.isUp { asked.remove(record.videoId) }
                continue
            }
            guard !Task.isCancelled, !record.isDeleted, record.modelContext != nil else { return }
            if record.author?.isEmpty != false, let author = found.author { record.author = author }
            if record.channelId == nil, let channel = found.channelId { record.channelId = channel }
            if record.title.isEmpty, let title = found.title { record.title = title }
            if record.lengthSeconds == nil, let length = found.lengthSeconds, length > 0 { record.lengthSeconds = length }
            if context.hasChanges { context.saveOrLog() }
            learned(record.channelId, avatar: found.channelAvatar)
        }
    }
}
