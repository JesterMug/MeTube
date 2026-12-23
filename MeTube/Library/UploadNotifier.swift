#if !os(tvOS)
import Foundation
import SwiftData
import SwiftUI
import UserNotifications
#if os(iOS)
import BackgroundTasks
#endif

/// Notifications for new uploads from the channels you've rung the bell on (or every subscription, if
/// that's turned on). Checked from each channel's RSS feed in the background (iPhone and iPad: a
/// background app refresh; Mac: every half hour while KoTube is open), on the device, with no account.
///
/// For each channel it remembers the newest upload it has seen; anything newer is announced. The first
/// check of a channel only records where things stand, so turning the bell on never floods you.
@MainActor
final class UploadNotifier: NSObject {
    static let shared = UploadNotifier()

    static let refreshTaskId = "dev.metube.app.uploads"
    static let allChannelsKey = "notify.allChannels"

    /// Each profile's own "every subscription" choice.
    static var allChannelsKeyForProfile: String {
        let profile = Profiles.currentId
        return profile.isEmpty ? allChannelsKey : "\(allChannelsKey).\(profile)"
    }

    private var seenKey: String {
        let profile = Profiles.currentId
        return profile.isEmpty ? "notify.seen" : "notify.seen.\(profile)"
    }

    /// Newest upload date seen, per channel.
    private var seen: [String: Double] {
        get { UserDefaults.standard.dictionary(forKey: seenKey) as? [String: Double] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: seenKey) }
    }

    /// Channels whose new videos break through a Focus (chosen in the channel's bell menu, on this device).
    private static let urgentKey = "notify.urgent"
    static func isUrgent(_ channelId: String) -> Bool {
        (UserDefaults.standard.stringArray(forKey: urgentKey) ?? []).contains(channelId)
    }
    static func setUrgent(_ on: Bool, _ channelId: String) {
        var urgent = Set(UserDefaults.standard.stringArray(forKey: urgentKey) ?? [])
        if on { urgent.insert(channelId) } else { urgent.remove(channelId) }
        UserDefaults.standard.set(urgent.sorted(), forKey: urgentKey)
    }

    private var isChecking = false

    // MARK: Setup

    /// Taps on notifications open the video; Mac starts its timer.
    func start() {
        UNUserNotificationCenter.current().delegate = self
        Self.registerCategory()
        #if os(macOS)
        let activity = NSBackgroundActivityScheduler(identifier: Self.refreshTaskId)
        activity.repeats = true
        activity.interval = 30 * 60
        activity.tolerance = 5 * 60
        activity.qualityOfService = .utility
        activity.schedule { completion in
            Task { @MainActor in
                await UploadNotifier.shared.check()
                completion(.finished)
            }
        }
        macActivity = activity
        #endif
    }

    #if os(macOS)
    private var macActivity: NSBackgroundActivityScheduler?
    #endif

    /// Asks once; true when notifications may be shown.
    func requestPermission() async -> Bool {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional, .ephemeral: return true
        case .denied: return false
        default: return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
    }

    #if os(iOS)
    /// The next background check, about half an hour from now (iOS decides exactly when).
    ///
    /// Asked for there and then, without reading the library first: this is called as the app goes
    /// to the background and at the end of a background check, and anything left for later there may
    /// never run. Whether any channel is being watched is remembered from the last time it was read.
    func scheduleBackgroundCheck(nowWatching: Bool = false) {
        if nowWatching { UserDefaults.standard.set(true, forKey: Self.watchingKey) }
        guard UserDefaults.standard.object(forKey: Self.watchingKey) as? Bool ?? true else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshTaskId)
        request.earliestBeginDate = .now.addingTimeInterval(30 * 60)
        BGTaskScheduler.shared.submitTaskRequest(request) { _ in }
    }
    #endif

    /// Whether the profile showing has any channel to watch, as last read (unknown counts as yes).
    private static var watchingKey: String { "notify.watching.\(Profiles.currentId.isEmpty ? "main" : Profiles.currentId)" }
    #if os(iOS)
    #endif

    // MARK: Which channels

    /// Channel IDs and names to watch for the profile showing. Read on the background worker: this
    /// runs when the system wakes the app to check for uploads, and reading the library on the main
    /// thread there slows the launch (Xcode says as much).
    func watchedChannels() async -> [(id: String, name: String)] {
        let key = Self.watchingKey
        let channels = await LibraryMaintenance.background().watchedChannels(profile: Profiles.currentId,
                                                                             all: UserDefaults.standard.bool(forKey: Self.allChannelsKeyForProfile))
        UserDefaults.standard.set(!channels.isEmpty, forKey: key)
        return channels
    }

    // MARK: Checking

    /// Whether this device says when there's a new video. The bells are the same on all your devices, so
    /// without it every one of them said so.
    static let thisDeviceKey = "notify.thisDevice"
    static var isOnHere: Bool { UserDefaults.standard.object(forKey: thisDeviceKey) as? Bool ?? true }

    /// Takes back the alerts for these videos.
    func forget(_ videoIds: [String]) {
        guard !videoIds.isEmpty else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: videoIds.map { "upload-\($0)" })
    }

    /// Takes back the alerts for videos that have been opened since, on this device or another.
    func clearWatched() async {
        let ids = await UNUserNotificationCenter.current().deliveredNotifications()
            .map(\.request.identifier).filter { $0.hasPrefix("upload-") }.map { String($0.dropFirst("upload-".count)) }
        guard !ids.isEmpty else { return }
        forget(Array(await LibraryMaintenance.background().opened(among: Set(ids), profile: Profiles.currentId)))
    }

    /// Fetches the watched channels' feeds and announces what's new since the last check.
    func check() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        await clearWatched()
        // (Not while it's off here: what comes meanwhile isn't announced in a heap when it's turned on.)
        let channels = await watchedChannels()
        guard !channels.isEmpty else { return }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        let mayNotify = Self.isOnHere && (settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional)

        // (The profile this look is for: another may be chosen before it's done.)
        let profile = Profiles.currentId
        var results: [(channel: (id: String, name: String), videos: [VideoSummary])] = []
        await withTaskGroup(of: ((id: String, name: String), [VideoSummary]?).self) { group in
            var iterator = channels.makeIterator()
            func addNext() {
                guard let channel = iterator.next() else { return }
                group.addTask { (channel, try? await RSSFeed.fetch(channelId: channel.id, attempts: 2)) }
            }
            for _ in 0..<6 { addNext() }
            for await (channel, videos) in group {
                if let videos { results.append((channel, videos)) }
                addNext()
            }
        }

        // Already opened on another device: nothing to say.
        let opened = await LibraryMaintenance.background().opened(among: Set(results.flatMap { $0.videos.map(\.id) }), profile: profile)
        guard profile == Profiles.currentId else { return }
        let seen = seen
        for (channel, videos) in results {
            let dated = videos.compactMap { video in video.publishedDate.map { (video, $0) } }
            guard let newest = dated.map(\.1).max() else { continue }
            // Kept before anything is said, channel by channel: cut short, the next look doesn't say it again.
            guard profile == Profiles.currentId else { return }
            var kept = self.seen
            kept[channel.id] = max(kept[channel.id] ?? 0, newest.timeIntervalSince1970)
            if kept != self.seen { self.seen = kept }
            // First look at this channel: just remember where it is.
            guard let last = seen[channel.id] else { continue }
            let fresh = dated.filter { $0.1.timeIntervalSince1970 > last && !opened.contains($0.0.id) }
                .sorted { $0.1 < $1.1 }
                .map(\.0)
            guard mayNotify, !fresh.isEmpty else { continue }
            // At most three per channel per check, oldest first, so a burst doesn't bury everything else.
            // (Of a burst, the ones that are most this person's.)
            let mine = TasteProfile.current()
            let chosen = fresh.count > 3 ? Set(fresh.enumerated().sorted { (mine.fit($0.element), $0.offset) > (mine.fit($1.element), $1.offset) }.prefix(3).map(\.element.id)) : nil
            for video in fresh where chosen?.contains(video.id) ?? true {
                await post(video, channelName: channel.name)
            }
        }
    }

    /// The feed was refreshed in the app: what's in it has been seen, so it's not announced later.
    func markSeen(_ videos: [VideoSummary]) {
        var seen = seen
        var changed = false
        for video in videos {
            guard let channel = video.channelId, let date = video.publishedDate?.timeIntervalSince1970,
                  let last = seen[channel], date > last else { continue }
            seen[channel] = date
            changed = true
        }
        if changed { self.seen = seen }
    }

    /// Forgets a channel's position (bell just turned on: the next check starts from now).
    func startWatching(_ channelId: String) {
        UserDefaults.standard.set(true, forKey: Self.watchingKey)
        var seen = seen
        seen[channelId] = Date.now.timeIntervalSince1970
        self.seen = seen
    }

    #if DEBUG
    /// `--demo-notify`: pretends the belled channels were last checked a week ago, then checks, so the
    /// past week's uploads arrive as notifications.
    func demoCheck() {
        guard CommandLine.arguments.contains("--demo-notify") else { return }
        Task {
            var seen = seen
            let weekAgo = Date.now.addingTimeInterval(-7 * 86_400).timeIntervalSince1970
            for channel in await watchedChannels() { seen[channel.id] = weekAgo }
            self.seen = seen
            await check()  // before the feed's own refresh marks them seen
        }
    }
    #endif

    private func post(_ video: VideoSummary, channelName: String) async {
        let content = UNMutableNotificationContent()
        content.title = channelName
        content.body = video.title
        content.sound = .default
        // Which of several the system shows first, and whether this one may break through a Focus.
        content.relevanceScore = max(0, min(1, 0.5 + TasteProfile.current().fit(video) * 0.5))
        if let channel = video.channelId, Self.isUrgent(channel) { content.interruptionLevel = .timeSensitive }
        content.threadIdentifier = video.channelId ?? channelName
        content.userInfo = ["videoId": video.id, "title": video.title, "channelId": video.channelId ?? ""]
        content.categoryIdentifier = Self.category
        if let attachment = await thumbnailAttachment(for: video.id) { content.attachments = [attachment] }
        let request = UNNotificationRequest(identifier: "upload-\(video.id)", content: content, trigger: nil)
        try? await UNUserNotificationCenter.current().add(request)
    }

    /// The video's thumbnail beside the notification.
    private func thumbnailAttachment(for videoId: String) async -> UNNotificationAttachment? {
        guard let url = URL(string: thumbnailURL(for: videoId)),
              let (data, response) = try? await PrivateNetwork.session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        let file = URL.temporaryDirectory.appending(path: "\(videoId).jpg")
        guard (try? data.write(to: file)) != nil else { return nil }
        return try? UNNotificationAttachment(identifier: videoId, url: file)
    }
}

extension UploadNotifier: UNUserNotificationCenterDelegate {
    /// While KoTube is open: still shown, as a banner.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification)
        async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    /// Tapped: open the video. Either way it's a word about what's wanted: opened, or swiped away.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        guard let id = info["videoId"] as? String else { return }
        let title = info["title"] as? String
        let channel = (info["channelId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let dismissed = response.actionIdentifier == UNNotificationDismissActionIdentifier
        await MainActor.run {
            TasteSignals.note(dismissed ? .dismissedAlert : .openedAlert, videoId: id, text: title ?? id, channelId: channel)
            if !dismissed { DeepLinkRouter.shared.open(.video(id: id, title: title)) }
        }
    }

    /// (With its own category, so that swiping one away is told to KoTube.)
    static let category = "dev.metube.upload"
    static func registerCategory() {
        UNUserNotificationCenter.current().setNotificationCategories([UNNotificationCategory(identifier: category, actions: [], intentIdentifiers: [], options: .customDismissAction)])
    }
}
extension LibraryMaintenance {
    /// Which of these videos have been opened (they're in History).
    func opened(among ids: Set<String>, profile: String) -> Set<String> {
        guard !ids.isEmpty else { return [] }
        let records = (try? modelContext.fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { ids.contains($0.videoId) && $0.profileId == profile }))) ?? []
        return Set(records.map(\.videoId))
    }

    /// The channels to check for new uploads: every subscription, or only the ones with the bell on.
    func watchedChannels(profile: String, all: Bool) -> [(id: String, name: String)] {
        let subscriptions = (try? modelContext.fetch(FetchDescriptor<Subscription>(predicate: #Predicate { $0.profileId == profile }))) ?? []
        if all { return subscriptions.map { ($0.channelId, $0.name) } }
        let settings = (try? modelContext.fetch(FetchDescriptor<ChannelSettings>(predicate: #Predicate { $0.profileId == profile }))) ?? []
        let belled = Set(settings.filter(\.notifies).map(\.channelId))
        return subscriptions.filter { belled.contains($0.channelId) }.map { ($0.channelId, $0.name) }
    }
}

/// An upload alert has done its job once the video has been opened, here or on another device.
struct UploadAlertTidying: ViewModifier {
    func body(content: Content) -> some View {
        content
            .onChange(of: NowPlaying.shared.model?.summary.id) { _, id in
                if let id { UploadNotifier.shared.forget([id]) }
            }
            .onReceive(NotificationCenter.default.publisher(for: CloudSync.didImport).debounce(for: .seconds(5), scheduler: RunLoop.main)) { _ in
                Task { await UploadNotifier.shared.clearWatched() }
            }
            .task { await UploadNotifier.shared.clearWatched() }
    }
}
#endif
