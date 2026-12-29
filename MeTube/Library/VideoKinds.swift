import Foundation
import SwiftData

/// Asks YouTube what each watched video is (its category, and whether it's a podcast episode) and
/// records the answer in the watch log, so Recap knows a song from a video without guessing from the
/// title. A video watched in KoTube is answered for free: the watch page already carries it. Anything
/// logged before that (older viewings, imported history) is caught up here, a few at a time, newest
/// first. The answer syncs with the log, so each video is asked about once, by one device.
@MainActor
enum VideoKinds {
    /// How often YouTube has given no answer for a video. After a few tries it's taken as gone
    /// (deleted, private) and not asked about again from this device; one miss can just be YouTube
    /// not answering for a moment.
    private static let unansweredKey = "videoKinds.misses"
    private static let triesBeforeGivingUp = 3
    /// "Me at the zoo", the first video on YouTube: if there's no answer for this one, YouTube isn't answering.
    private static let knownVideo = "jNQXAC9IVRw"
    private static var learned: [String: String] = [:]

    /// Posted when the watch page learns what a video is, so Home can sort a song into Continue
    /// Listening at once (the log entry gets it only once it's written, and that can be a while).
    static let learnedKind = Notification.Name("VideoKinds.learnedKind")

    /// The watch page's answer, kept for the sitting's log entry (written once it's a real watch).
    static func remember(_ kind: VideoKind, for videoId: String) {
        guard let tag = WatchKind.tag(for: kind), learned[videoId] != tag else { return }
        learned[videoId] = tag
        NotificationCenter.default.post(name: learnedKind, object: nil)
    }

    /// What a video is, as far as anyone here knows: from the watch page, the log (this device's or another's), or a
    /// channel whose videos have all been one thing. Nil when YouTube would have to be asked.
    static func known(_ videoId: String, channelId: String?) async -> String? {
        if let tag = tag(for: videoId) { return tag }
        return await LibraryMaintenance.background().loggedKind(of: videoId, channelId: channelId, profile: Profiles.currentId)
    }

    /// A Short is marked as one whatever else YouTube says of it (see `ShortVideos`).
    static func tag(for videoId: String) -> String? { ShortVideos.contains(videoId) ? WatchKind.short : learned[videoId] }

    /// A catch-up under way: a second caller waits for it rather than being told there's nothing to do.
    private static var running: Task<Bool, Never>?

    /// Asks about up to `limit` logged videos that have no answer yet. Returns whether that got
    /// anywhere (answers recorded, or videos given up on), so a caller can go again and Recap can
    /// refresh. Quietly does nothing offline.
    @discardableResult
    static func catchUp(limit: Int = 60) async -> Bool {
        guard WatchLog.isEnabled else { return false }
        if let running { return await running.value }
        let task = Task { await pass(limit: limit) }
        running = task
        let progressed = await task.value
        running = nil
        return progressed
    }

    private static func pass(limit: Int) async -> Bool {
        let maintenance = await LibraryMaintenance.background()
        let asked = await askKinds(maintenance, limit: limit)
        let checked = await checkOlderShorts(maintenance)
        return asked || checked
    }

    /// Shorts another device found (the mark syncs with the log), so this one leaves them out too.
    /// Whether or not watch time is recorded here: the mark comes from devices that do.
    static func learnSyncedShorts() async {
        ShortVideos.note(await LibraryMaintenance.background().shortVideoIds())
    }

    /// Nothing to ask for now. (The category has a refusal of its own: see `EngineRest.asides`.)
    private static var isResting: Bool { EngineRest.shared.isOn() || EngineRest.asides.isRefused() }

    private static func askKinds(_ maintenance: LibraryMaintenance, limit: Int) async -> Bool {
        var misses = UserDefaults.standard.dictionary(forKey: unansweredKey) as? [String: Int] ?? [:]
        let ids = await maintenance.videosWithoutKind(limit: limit, skipping: [])
        guard !ids.isEmpty else { return false }

        guard !isResting else { return false }
        var (answered, silent, lengths, shaped) = await ask(ids)
        // (YouTube began refusing part way through: that says nothing of the rest.)
        if isResting { silent = [] }
        // The engine said whether each was a Short: no need to ask YouTube's Shorts address too.
        if !shaped.isEmpty {
            UserDefaults.standard.set(Array(Set(UserDefaults.standard.stringArray(forKey: shortsCheckedKey) ?? []).union(shaped)), forKey: shortsCheckedKey)
        }
        // Nothing answered at all usually means no connection (or YouTube isn't answering just now),
        // not that every video is gone: unless YouTube does answer for a video known to exist, leave
        // them all to be asked again.
        if answered.isEmpty, await ask([knownVideo]).tags.isEmpty { return false }
        // Their lengths too (asked in the same breath): what Recap times imported viewings by.
        if !lengths.isEmpty { await maintenance.setLengths(lengths) }
        var tags = answered
        for id in silent {
            misses[id, default: 0] += 1
            // No answer after a few tries: taken as gone (deleted, private). Recorded on the log as
            // "asked, no category", which syncs, so no device asks about it again and it stops
            // standing in the way of the videos behind it.
            if misses[id, default: 0] >= triesBeforeGivingUp {
                tags[id] = WatchKind.categoryPrefix
                misses[id] = nil
            }
        }
        for id in answered.keys { misses[id] = nil }
        UserDefaults.standard.set(misses, forKey: unansweredKey)
        guard !tags.isEmpty else { return !silent.isEmpty || !lengths.isEmpty }
        ShortVideos.note(tags.filter { $0.value == WatchKind.short }.keys)
        await maintenance.setKinds(tags)
        Log.library.info("video kinds: \(answered.count) answered, \(silent.count) not")
        return true
    }

    /// Short videos part-way through (a Short watched for a moment on another device leaves no log entry,
    /// only its place), then viewings of three minutes or less from before Shorts were told apart, oldest
    /// last: each asked about once from this device, one after another, a dozen at most every
    /// ten minutes, and none while YouTube is refusing. Returns whether any turned out to be Shorts.
    private static func checkOlderShorts(_ maintenance: LibraryMaintenance) async -> Bool {
        let defaults = UserDefaults.standard
        if let last = defaults.object(forKey: shortsCheckedAtKey) as? Date, Date.now.timeIntervalSince(last) < 600 { return false }
        guard !EngineRest.shared.isRefused() else { return false }
        var checked = Set(defaults.stringArray(forKey: shortsCheckedKey) ?? [])
        let before = defaults.object(forKey: shortsCheckedBeforeKey) as? Date ?? .distantFuture
        let found = await maintenance.possibleShorts(limit: 12, skipping: checked, before: before)
        guard !found.ids.isEmpty || found.scannedTo != nil else { return false }
        defaults.set(Date.now, forKey: shortsCheckedAtKey)
        var shorts: [String] = []
        var finished = true
        for id in found.ids {
            // No answer (offline, refused, or a consent page in the way): the rest wait for another time.
            guard !Task.isCancelled, let isShort = await isShortOnYouTube(id) else { finished = false; break }
            checked.insert(id)
            if isShort { shorts.append(id) }
            try? await Task.sleep(for: .seconds(2))
        }
        defaults.set(Array(checked), forKey: shortsCheckedKey)
        // The log looked through so far: the next pass starts from there, so a long history is gone
        // through once and not read again from the top.
        if finished, let scannedTo = found.scannedTo { defaults.set(scannedTo, forKey: shortsCheckedBeforeKey) }
        guard !shorts.isEmpty else { return false }
        ShortVideos.note(shorts)
        await maintenance.setKinds(Dictionary(uniqueKeysWithValues: shorts.map { ($0, WatchKind.short) }))
        Log.library.info("video kinds: \(shorts.count) older viewings were Shorts")
        return true
    }

    private static let shortsCheckedKey = "shorts.checked"
    private static let shortsCheckedAtKey = "shorts.checkedAt"
    private static let shortsCheckedBeforeKey = "shorts.checkedBefore"

    /// YouTube's own answer: its Shorts address plays a Short and sends anything else to the watch page.
    /// One small request (the headers alone, the redirect not followed). A video that's gone isn't one.
    /// Nil when it says neither (refused, offline).
    nonisolated static func isShortOnYouTube(_ videoId: String) async -> Bool? {
        guard let url = URL(string: "https://www.youtube.com/shorts/\(videoId)") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 15
        // As a browser asks (anything else is sent to the phone site, which says neither), past the consent page.
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("CONSENT=YES+1; SOCS=CAI", forHTTPHeaderField: "Cookie")
        guard let (_, response) = try? await PrivateNetwork.session.data(for: request, delegate: StayPut.shared),
              let http = response as? HTTPURLResponse else { return nil }
        if http.statusCode == 200 { return true }
        if http.statusCode == 404 { return false }
        guard (300..<400).contains(http.statusCode), let place = http.value(forHTTPHeaderField: "Location"),
              let target = URL(string: place, relativeTo: url) else { return nil }
        return target.host()?.hasSuffix("youtube.com") == true && target.path() == "/watch" ? false : nil
    }

    /// Asks YouTube about each video: the answers as the log records them, and the videos it had
    /// no answer for. Unhurried: two at a time with a breath between, like someone browsing.
    /// `shaped`: the videos whose answer said whether they're a Short.
    nonisolated static func ask(_ ids: [String]) async -> (tags: [String: String], silent: [String], lengths: [String: Int], shaped: Set<String>) {
        var tags: [String: String] = [:]
        var silent: [String] = []
        var lengths: [String: Int] = [:]
        var shaped = Set<String>()
        await withTaskGroup(of: (String, String?, Int?, Bool, Bool).self) { group in
            var next = 0
            func ask() {
                guard next < ids.count else { return }
                let id = ids[next]
                next += 1
                group.addTask {
                    try? await Task.sleep(for: .milliseconds(150))
                    let kind = try? await YouTubeEngine.shared.quietly({ try await $0.videoKind(id) })
                    return (id, kind.flatMap(WatchKind.tag(for:)), kind?.lengthSeconds, kind?.isShort != nil, kind?.isWholeAnswer == true)
                }
            }
            ask()
            ask()
            for await (id, tag, length, saysShape, isWhole) in group {
                if let tag { tags[id] = tag } else { silent.append(id) }
                if saysShape { shaped.insert(id) }
                // (Answered in full, with no length given: 0, "asked", so it isn't asked about again for ever.)
                if let length { lengths[id] = length } else if tag != nil, isWhole { lengths[id] = 0 }
                if Task.isCancelled { group.cancelAll() } else { ask() }
            }
        }
        return (tags, silent, lengths, shaped)
    }
}

extension LibraryMaintenance {
    /// The kind the log has for a video, or for its channel's: when the last five of those whose kind is known are
    /// all the same thing, so is this one.
    func loggedKind(of videoId: String, channelId: String?, profile: String) -> String? {
        let gaveUp = WatchKind.categoryPrefix, short = WatchKind.short
        var own = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.videoId == videoId && $0.kind != nil && $0.kind != gaveUp })
        own.fetchLimit = 1
        if let kind = (try? modelContext.fetch(own))?.first?.kind { return kind }
        guard let channelId, !channelId.isEmpty else { return nil }
        var others = FetchDescriptor<WatchSession>(
            predicate: #Predicate { $0.channelId == channelId && $0.profileId == profile && $0.kind != nil && $0.kind != gaveUp && $0.kind != short },
            sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        others.fetchLimit = 60
        others.propertiesToFetch = [\.videoId, \.kind]
        var seen = Set<String>(), kinds: [String] = []
        for session in (try? modelContext.fetch(others)) ?? [] where kinds.count < 5 && seen.insert(session.videoId).inserted {
            if let kind = session.kind { kinds.append(kind) }
        }
        return kinds.count == 5 && Set(kinds).count == 1 ? kinds[0] : nil
    }

    /// Logged videos nobody has asked YouTube about, most recently watched first; and imported viewings
    /// asked about before their length was kept (so Recap can time them), except videos given up on.
    func videosWithoutKind(limit: Int, skipping: Set<String>) -> [String] {
        let gaveUp = WatchKind.categoryPrefix
        let unasked = #Predicate<WatchSession> { $0.kind == nil || ($0.lengthSeconds == nil && $0.seconds <= 0 && $0.kind != gaveUp) }
        var descriptor = FetchDescriptor(predicate: unasked, sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        descriptor.fetchLimit = 4000
        descriptor.propertiesToFetch = [\.videoId]
        var seen = skipping, ids: [String] = []
        for session in (try? modelContext.fetch(descriptor)) ?? [] where !session.videoId.isEmpty && seen.insert(session.videoId).inserted {
            ids.append(session.videoId)
            if ids.count == limit { break }
        }
        return ids
    }

    /// Which of these videos are music, by the same rules as Recap (YouTube's own label where it's
    /// known, else the title and channel). `learned`: what the watch page has just been told, which the
    /// log may not have yet.
    func musicVideos(among ids: [String], learned: [String: String] = [:], profile: String) -> Set<String> {
        guard !ids.isEmpty else { return [] }
        let sessions = (try? modelContext.fetch(FetchDescriptor<WatchSession>(predicate: #Predicate { $0.profileId == profile && ids.contains($0.videoId) }))) ?? []
        var viewings = sessions.map(\.viewing)
        // Started on another device: its place in History arrives first and its log entry later, or never
        // (a short listen leaves none). Judged by the History entry until then, not taken for a video.
        let logged = Set(viewings.map(\.videoId))
        let unlogged = ids.filter { !logged.contains($0) }
        if !unlogged.isEmpty {
            let records = (try? modelContext.fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.profileId == profile && unlogged.contains($0.videoId) }))) ?? []
            viewings += records.map {
                WatchKind.Viewing(videoId: $0.videoId, title: $0.title, channelId: $0.channelId, channelName: $0.author, length: $0.lengthSeconds, tagged: nil)
            }
        }
        for index in viewings.indices { if let tag = learned[viewings[index].videoId] { viewings[index].tagged = tag } }
        let classifier = WatchKind.Classifier(viewings: viewings)
        return Set(viewings.filter { classifier.kind(of: $0) == WatchKind.music }.map(\.videoId))
    }

    /// Records each video's length on its viewings and History entries that have none (in every
    /// profile: it's a fact about the video). 0 for a live stream: asked, and nothing to time it by.
    func setLengths(_ lengths: [String: Int]) {
        let ids = Array(lengths.keys)
        let sessions = (try? modelContext.fetch(FetchDescriptor<WatchSession>(predicate: #Predicate { $0.lengthSeconds == nil && ids.contains($0.videoId) }))) ?? []
        for session in sessions { session.lengthSeconds = lengths[session.videoId] }
        let records = (try? modelContext.fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.lengthSeconds == nil && ids.contains($0.videoId) }))) ?? []
        for record in records { if let length = lengths[record.videoId], length > 0 { record.lengthSeconds = length } }
        keepChanges()
    }

    /// Records what was learned on every viewing of those videos that has no kind yet (in every
    /// profile: it's a fact about the video). A Short is marked as one even where a kind was recorded.
    func setKinds(_ tags: [String: String]) {
        let ids = Array(tags.keys)
        let sessions = (try? modelContext.fetch(FetchDescriptor<WatchSession>(predicate: #Predicate { ids.contains($0.videoId) }))) ?? []
        for session in sessions {
            guard let tag = tags[session.videoId], session.kind != tag, session.kind == nil || tag == WatchKind.short else { continue }
            session.kind = tag
        }
        keepChanges()
    }

    /// Every video whose viewings are marked as a Short (in any profile).
    func shortVideoIds() -> Set<String> {
        let short = WatchKind.short
        var descriptor = FetchDescriptor<WatchSession>(predicate: #Predicate { $0.kind == short })
        descriptor.propertiesToFetch = [\.videoId]
        return Set(((try? modelContext.fetch(descriptor)) ?? []).map(\.videoId))
    }

    /// Videos that may be Shorts, not yet asked about: those of three minutes or less part-way through
    /// (what Continue Watching would offer), then viewings of three minutes or less logged before
    /// `before`, newest first. `scannedTo`: how far back the log was looked through (nil: nothing left).
    func possibleShorts(limit: Int, skipping: Set<String>, before: Date) -> (ids: [String], scannedTo: Date?) {
        var seen = skipping, ids: [String] = []
        func take(_ id: String) -> Bool {
            guard !id.isEmpty, !ShortVideos.contains(id), seen.insert(id).inserted else { return false }
            ids.append(id)
            return true
        }
        let longest = ShortVideos.longest
        var recent = FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.lengthSeconds != nil },
                                                  sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        recent.fetchLimit = Watched.recentForContinuing
        for record in (try? modelContext.fetch(recent)) ?? [] where ids.count < limit {
            if let length = record.lengthSeconds, length <= longest, record.isInProgress { _ = take(record.videoId) }
        }
        let short = WatchKind.short, gaveUp = WatchKind.categoryPrefix
        var logged = FetchDescriptor<WatchSession>(predicate: #Predicate {
            $0.startedAt < before && $0.kind != nil && $0.kind != short && $0.kind != gaveUp && $0.lengthSeconds != nil
        }, sortBy: [SortDescriptor(\.startedAt, order: .reverse)])
        logged.fetchLimit = 600
        logged.propertiesToFetch = [\.videoId, \.startedAt, \.lengthSeconds]
        var scannedTo: Date?
        for session in (try? modelContext.fetch(logged)) ?? [] {
            guard ids.count < limit else { break }
            scannedTo = session.startedAt
            if let length = session.lengthSeconds, length > 0, length <= longest { _ = take(session.videoId) }
        }
        return (ids, scannedTo)
    }
}
