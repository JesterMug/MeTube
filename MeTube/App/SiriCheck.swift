#if DEBUG && !os(tvOS)
import AppIntents
import Foundation
import SwiftData

extension EngineCheck {
    /// Part of `--library-check`: what Siri is told and what its actions do, tried against a made-up
    /// playlist, video and channel in the check's own library. Everything made here is taken out again.
    @MainActor
    static func siriChecks() async -> [(name: String, actual: String, wanted: String)] {
        var found: [(name: String, actual: String, wanted: String)] = []
        func expect(_ name: String, _ actual: some Equatable, _ wanted: some Equatable) { found.append((name, "\(actual)", "\(wanted)")) }
        let context = LibraryStore.shared.mainContext

        // Reading a request.
        let channels = [(id: "UCsirichecksirichecksiri", name: "PixelHarbor")]
        expect("siri: “play something” carries on, a channel's name means its uploads, anything else is searched for",
               [SiriSearch.request("play something", channels: channels), SiriSearch.request("Play the latest from Pixel Harbor", channels: channels),
                SiriSearch.request("pixelharbor", channels: channels), SiriSearch.request("pixel harbor sourdough", channels: channels),
                SiriSearch.request(" sourdough bread ", channels: channels)],
               [SiriSearch.Request.continuing, .channel(id: "UCsirichecksirichecksiri", name: "PixelHarbor"), .channel(id: "UCsirichecksirichecksiri", name: "PixelHarbor"),
                .words("pixel harbor sourdough"), .words("sourdough bread")])
        let smallWords = [(id: "UC1", name: "The Verge"), (id: "UC2", name: "Last Week Tonight"), (id: "UC3", name: "New")]
        expect("siri: a title made of small words is looked for, and a channel with such a word in its name is still that channel",
               [SiriSearch.request("New", channels: []), SiriSearch.request("The Last Video", channels: []), SiriSearch.request("play some music", channels: []),
                SiriSearch.request("play the latest from The Verge", channels: smallWords), SiriSearch.request("newest Last Week Tonight video", channels: smallWords),
                SiriSearch.request("new", channels: smallWords), SiriSearch.request("play the latest sourdough video", channels: smallWords)],
               [SiriSearch.Request.words("New"), .words("The Last Video"), .continuing, .channel(id: "UC1", name: "The Verge"),
                .channel(id: "UC2", name: "Last Week Tonight"), .channel(id: "UC3", name: "New"), .words("sourdough")])
        expect("siri: a channel is matched by its name or the start of it, not by a few letters inside it",
               [SiriSearch.isChannel("TED", "ed"), SiriSearch.isChannel("Edsheeran", "ed"), SiriSearch.isChannel("PixelHarbor", "pixelharbor"),
                SiriSearch.isChannel("Pixel Harbor Live", "pixelharbor"), SiriSearch.isChannel("HarborPixel", "pixel"), SiriSearch.isChannel(nil, "pixel")],
               [false, false, true, true, false, false])

        // Chapters.
        let chapters = [Chapter(title: "Intro", start: 0, thumbnail: nil), Chapter(title: "Mixing the Dough", start: 60, thumbnail: nil),
                        Chapter(title: "Baking", start: 300, thumbnail: nil)]
        func chapter(_ asked: String, at position: Double) -> String { SiriChapters.find(asked, in: chapters, at: position)?.title ?? "none" }
        expect("siri: a chapter by “next”, “previous”, its number or its title, and none when there isn't one",
               [chapter("next", at: 70), chapter("next chapter", at: 400), chapter("previous", at: 70), chapter("Chapter 3", at: 0), chapter("2", at: 0),
                chapter("9", at: 0), chapter("mixing", at: 0), chapter("baking", at: 0), chapter("icing", at: 0), chapter("the last chapter", at: 0)],
               ["Baking", "none", "Intro", "Baking", "Mixing the Dough", "none", "Mixing the Dough", "Baking", "none", "Baking"])
        let numbered = [Chapter(title: "Start", start: 0, thumbnail: nil), Chapter(title: "Top 10", start: 50, thumbnail: nil), Chapter(title: "2", start: 90, thumbnail: nil)]
        expect("siri: a chapter named with a number is found by its name first",
               [SiriChapters.find("2", in: numbered, at: 0)?.title ?? "none", SiriChapters.find("10", in: numbered, at: 0)?.title ?? "none",
                SiriChapters.find("chapter 1", in: numbered, at: 0)?.title ?? "none"],
               ["2", "Top 10", "Start"])
        expect("siri: no chapters, no chapter", SiriChapters.find("next", in: [], at: 0)?.title ?? "none", "none")
        #if os(iOS) || os(macOS)
        let alike = [Chapter(title: "Dough, part one", start: 0, thumbnail: nil), Chapter(title: "Dough, part two", start: 50, thumbnail: nil),
                     Chapter(title: "Baking", start: 90, thumbnail: nil), Chapter(title: "Dough", start: 120, thumbnail: nil)]
        expect("siri: words in several chapters' titles are worth asking about, and a whole title, a number or “next” is not",
               [SiriChapters.titled("part", in: alike).count, SiriChapters.titled("baking", in: alike).count, SiriChapters.titled("icing", in: alike).count,
                SiriChapters.isExact("part", in: alike) ? 1 : 0, SiriChapters.isExact("Dough", in: alike) ? 1 : 0,
                SiriChapters.isExact("chapter 2", in: alike) ? 1 : 0, SiriChapters.isExact("next chapter", in: alike) ? 1 : 0],
               [2, 1, 0, 0, 1, 1, 1])
        #endif

        // A made-up video, found a moment ago and kept nowhere yet.
        let video = VideoSummary(id: "sirichk0001", title: "Sirichk Lantern Walk", author: "Sirichk Studio", channelId: "UCsirichecksirichecksiri",
                                 duration: "10:00", thumbnail: nil, views: nil, published: nil)
        expect("siri: nothing is made up for a video KoTube has never seen", await SiriSearch.video("sirichk0001") == nil, true)
        SiriSearch.remember([video])
        expect("siri: a video just found is that video again by its ID", await SiriSearch.video("sirichk0001")?.title ?? "none", "Sirichk Lantern Walk")
        let linked = await SiriSearch.videos(at: [URL(string: "https://www.youtube.com/watch?v=sirichk0001")!, URL(string: "https://youtu.be/sirichk0002")!,
                                                  URL(string: "https://example.com/nothing")!])
        expect("siri: links become their videos, and a link that isn't to a video becomes nothing", linked.map(\.id), ["sirichk0001", "sirichk0002"])

        // Playlists: made once, named however it's said.
        let made = LibraryActions.makePlaylist(named: " Sirichk Evening ", in: context)
        expect("siri: a new playlist is made once, and not again under the same name or as Watch Later",
               [made?.name ?? "none", LibraryActions.makePlaylist(named: "sirichk evening", in: context)?.name ?? "none",
                LibraryActions.makePlaylist(named: "  ", in: context)?.name ?? "none", LibraryActions.makePlaylist(named: "watch later", in: context)?.name ?? "none"],
               ["Sirichk Evening", "none", "none", "none"])
        guard let made else { return found }
        let listId = made.playlistId
        expect("siri: a name that's taken has a free one beside it", LibraryActions.spareName(for: "Sirichk Evening", in: context) ?? "none", "Sirichk Evening 2")
        expect("siri: your own playlist is yours, and one shared with other people says so",
               [PlaylistEntity(id: listId, name: made.name, count: 0).ownership == [], PlaylistEntity(id: SharedPlaylist.idPrefix + "x", name: "Shared", count: 0).ownership == .shared],
               [true, true])
        let week = await LibraryMaintenance.background().watchDays(profile: "sirichk-no-such-profile")
        expect("siri: the last seven days are seven days, today last, and empty for nobody",
               [week.count, week.filter { $0.seconds > 0 }.count, week.last.map { Calendar.current.isDateInToday($0.day) } == true ? 1 : 0], [7, 0, 1])
        #if os(iOS) || os(macOS)
        let named = ((try? await SiriAudioSearch.playlists(matching: "my sirichkevening playlist")) ?? []).map(\.title)
        expect("siri: “my … playlist” finds the playlist, with or without its spaces", named, ["Sirichk Evening"])
        expect("siri: words that name no playlist find none", ((try? await SiriAudioSearch.playlists(matching: "zzqqxx")) ?? []).count, 0)
        let partly = try? await SiriAudioSearch.playlistsNamed("evening")
        expect("siri: a playlist that only has the word in its name isn't the one named",
               [partly?.exact.count ?? -1, partly?.partial.map(\.title).contains("Sirichk Evening") ?? false ? 1 : 0, partly?.saidPlaylist == false ? 1 : 0], [0, 1, 1])

        // The actions themselves.
        let entity = PlaylistEntity(id: listId, name: made.name, count: 0)
        let add = AddVideoToPlaylistIntent()
        add.video = VideoEntity(video)
        add.playlist = entity
        _ = try? await add.perform()
        _ = try? await add.perform()
        expect("siri: adding a video to a playlist adds it once", context.items(in: listId).map(\.videoId), ["sirichk0001"])
        let several = (2...4).map { VideoSummary(id: "sirichk000\($0)", title: "Sirichk \($0)", author: nil, channelId: nil, duration: nil, thumbnail: nil, views: nil, published: nil) }
        let addedAll = [LibraryActions.add(all: [video] + several, to: made, in: context), LibraryActions.add(all: several, to: made, in: context)]
        expect("siri: several videos at once keep their order, and none is added twice",
               ["\(addedAll)", "\(context.items(in: listId).map(\.videoId))"], ["[3, 0]", "\(["sirichk0002", "sirichk0003", "sirichk0004", "sirichk0001"])"])
        for extra in several { context.remove(extra.id, from: listId) }
        expect("siri: a saved video is found by its title or its channel, and nothing is found for words that fit nothing",
               [await SiriSearch.library(matching: "lantern").map(\.id), await SiriSearch.library(matching: "Sirichk Studio").map(\.id),
                await SiriSearch.videos(matching: "zzqqxx nothing", online: false).map(\.id)],
               [["sirichk0001"], ["sirichk0001"], []])
        expect("siri: what the camera sees is looked up word by word, each video once, and short or empty words are skipped",
               [await SiriSeen.videos(for: ["Lantern", "lantern", "zzqqxx", "a", " "]).map(\.id), await SiriSeen.videos(for: []).map(\.id)],
               [["sirichk0001"], []])
        expect("siri: a playlist's videos that aren't downloaded are the ones to download, each once",
               SiriDownloads.missing(among: [video, video] + several).map(\.id), ["sirichk0001", "sirichk0002", "sirichk0003", "sirichk0004"])
        expect("siri: with nothing playing there is nothing up next, and nothing to show as playing",
               [SiriUpNext.read(after: "sirichk0001").count, SiriNowPlaying.read() == nil ? 1 : 0], [PlayQueue.shared.items.count, 1])
        let again = CreatePlaylistIntent()
        again.name = "sirichk evening"
        let listsBefore = (try? context.fetchCount(FetchDescriptor<Playlist>())) ?? -1
        _ = try? await again.perform()
        expect("siri: asked to make a playlist that exists, none is made",
               [((try? context.fetchCount(FetchDescriptor<Playlist>())) ?? -2) == listsBefore, LibraryActions.hasPlaylist(named: "Sirichk Evening 2", in: context)], [true, false])
        var nothingNext = 0
        do { _ = try await NextVideoIntent().perform() } catch { nothingNext += 1 }
        do { _ = try await UpNextIntent().perform() } catch { nothingNext += 1 }
        expect("siri: with nothing playing, “next” and “what's next” say so", nothingNext, 2)

        let like = SetLikedIntent()
        like.video = VideoEntity(video)
        like.isLiked = true
        _ = try? await like.perform()
        let liked = context.isLiked("sirichk0001")
        like.isLiked = false
        _ = try? await like.perform()
        expect("siri: liking and unliking a video", [liked, context.isLiked("sirichk0001")], [true, false])

        let gone = AddVideoToPlaylistIntent()
        gone.video = VideoEntity(video)
        gone.playlist = PlaylistEntity(id: "sirichk-no-such-list", name: "Gone", count: 0)
        var refused = false
        do { _ = try await gone.perform() } catch { refused = true }
        expect("siri: a playlist that's gone is said to be gone, not made again", [refused, context.playlist("sirichk-no-such-list") == nil], [true, true])

        let remove = RemoveVideoFromPlaylistIntent()
        remove.video = VideoEntity(video)
        remove.playlist = entity
        _ = try? await remove.perform()
        expect("siri: removing a video from a playlist", context.items(in: listId).count, 0)

        // With nothing playing, the actions about what's playing say so.
        var silent = 0
        do { _ = try await StopAtEndOfVideoIntent().perform() } catch { silent += 1 }
        let time = GoToTimeIntent()
        time.seconds = 90
        do { _ = try await time.perform() } catch { silent += 1 }
        let unnamed = SetLikedIntent()
        unnamed.isLiked = true
        do { _ = try await unnamed.perform() } catch { silent += 1 }
        expect("siri: with nothing playing, stopping at the end, a time and “like this” say so and change nothing",
               [silent, SleepTimer.shared.isActive ? 1 : 0], [3, 0])
        // Audio Only asked for a song lasts a moment, and is settled by whatever opens next.
        AudioOnlyCarry.shared.ask(for: "sirichk0001")
        let other = AudioOnlyCarry.shared.opening("sirichk0009")
        let later = AudioOnlyCarry.shared.opening("sirichk0001")
        AudioOnlyCarry.shared.ask(for: "sirichk0001")
        let asked = AudioOnlyCarry.shared.opening("sirichk0001")
        AudioOnlyCarry.shared.ended("sirichk0001")
        expect("siri: a song asked for opens as sound alone, once, and not after another video opened instead", [other, later, asked], [false, false, true])
        #endif

        // A Focus: the profile it shows, and the one it goes back to.
        #if os(iOS) || os(macOS)
        typealias Focus = KoTubeFocus
        let known: (String) -> Bool = { ["", "work", "kids"].contains($0) }
        let work = Focus.target(from: "", wanted: "work", profileExists: known)
        expect("focus: a Focus shows its profile, and its end goes back to the one before",
               [work.profile, Focus.target(from: Focus.base(now: work.profile, kept: work.kept, profileExists: known), wanted: nil, profileExists: known).profile], ["work", ""])
        expect("focus: a profile chosen by hand during a Focus stays when it ends",
               Focus.base(now: "kids", kept: work.kept, profileExists: known), "kids")
        let next = Focus.target(from: Focus.base(now: work.profile, kept: work.kept, profileExists: known), wanted: "kids", profileExists: known)
        expect("focus: one Focus straight after another goes back to the profile before the first",
               [next.profile, next.kept?.profileBefore ?? "none"], ["kids", ""])
        expect("focus: nothing is kept when the profile is already showing, isn't asked for, or is gone",
               [Focus.target(from: "work", wanted: "work", profileExists: known).kept == nil, Focus.target(from: "", wanted: nil, profileExists: known).kept == nil,
                Focus.target(from: "", wanted: "deleted", profileExists: known).profile == ""], [true, true, true])
        expect("focus: opening KoTube again during a Focus keeps a profile chosen by hand, and the Focus's own profile still counts as set",
               [Focus.choseByHand(now: "kids", kept: work.kept, wanted: "work"), Focus.choseByHand(now: "work", kept: work.kept, wanted: "work"),
                Focus.choseByHand(now: "kids", kept: work.kept, wanted: nil)], [true, false, false])
        expect("focus: a profile deleted during a Focus is not gone back to",
               Focus.base(now: "work", kept: .init(profileBefore: "deleted", profileSet: "work"), profileExists: known), "work")
        let queue = PlayQueue.shared
        let (wasOn, wasHeld) = (queue.autoplay, queue.heldByFocus)
        queue.autoplay = true
        queue.heldByFocus = true
        let held = [queue.autoplays, queue.autoplay]
        queue.toggleAutoplay()
        let letGo = [queue.autoplays, queue.autoplay, queue.heldByFocus]
        queue.toggleAutoplay()
        let off = [queue.autoplays, queue.autoplay]
        queue.autoplay = wasOn
        queue.heldByFocus = wasHeld
        expect("focus: Autoplay held off by a Focus leaves the setting on, the button lets go of it, and pressed again turns Autoplay off",
               [held, letGo, off], [[false, true], [true, true, false], [false, false]])
        let defaults = UserDefaults.standard
        let (shortsWere, hiddenWas) = (defaults.bool(forKey: PlaybackPreferences.showShortsKey), defaults.bool(forKey: PlaybackPreferences.shortsHiddenByFocusKey))
        defaults.set(true, forKey: PlaybackPreferences.showShortsKey)
        defaults.set(true, forKey: PlaybackPreferences.shortsHiddenByFocusKey)
        let hidden = [PlaybackPreferences.showShorts, defaults.bool(forKey: PlaybackPreferences.showShortsKey)]
        defaults.set(false, forKey: PlaybackPreferences.shortsHiddenByFocusKey)
        let back = PlaybackPreferences.showShorts
        defaults.set(shortsWere, forKey: PlaybackPreferences.showShortsKey)
        defaults.set(hiddenWas, forKey: PlaybackPreferences.shortsHiddenByFocusKey)
        expect("focus: Shorts hidden by a Focus leaves the setting on, and they show again when it ends", [hidden, [back]], [[false, true], [true]])
        expect("focus: what a Focus holds off isn't among the settings sent to other devices",
               SyncedSettings.keys.contains { $0.hasPrefix("focus.") }, false)
        #endif

        // The sleep timer: more time is exactly that much more, and never past four hours.
        SleepTimer.shared.set(.minutes(10))
        let firstEnd = SleepTimer.shared.endsAt
        SleepTimer.shared.extend(by: 15 * 60)
        let added = firstEnd.flatMap { first in SleepTimer.shared.endsAt.map { $0.timeIntervalSince(first) } } ?? -1
        SleepTimer.shared.extend(by: 600 * 60)
        let capped = (SleepTimer.shared.left()?.seconds ?? 0) <= 240 * 60
        SleepTimer.shared.set(.endOfVideo)
        SleepTimer.shared.extend(by: 15 * 60)
        let untimed = SleepTimer.shared.endsAt == nil
        SleepTimer.shared.set(.off)
        expect("sleep timer: 15 more minutes is 15 minutes more, capped at four hours, and only for a timed stop",
               [Int(added.rounded()), capped ? 1 : 0, untimed ? 1 : 0, SleepTimer.shared.isActive ? 1 : 0], [900, 1, 1, 0])

        // Channels: followed once, unfollowed once.
        let follow = [LibraryActions.setSubscribed(true, channelId: "UCsirichecksirichecksiri", name: "Sirichk Studio", in: context),
                      LibraryActions.setSubscribed(true, channelId: "UCsirichecksirichecksiri", name: "Sirichk Studio", in: context),
                      LibraryActions.isSubscribed(to: "UCsirichecksirichecksiri", in: context)]
        let request = SiriSearch.request("newest sirichk studio video", channels: SiriSearch.channels())
        let unfollow = [LibraryActions.setSubscribed(false, channelId: "UCsirichecksirichecksiri", name: "Sirichk Studio", in: context),
                        LibraryActions.isSubscribed(to: "UCsirichecksirichecksiri", in: context)]
        expect("siri: following a channel once, asking for its newest by name, and unfollowing it",
               ["\(follow)", "\(request)", "\(unfollow)"],
               ["[true, false, true]", "\(SiriSearch.Request.channel(id: "UCsirichecksirichecksiri", name: "Sirichk Studio"))", "[true, false]"])

        // Left as it was found.
        context.deletePlaylist(made)
        expect("siri: the check leaves nothing behind", [context.playlist(listId) == nil, context.knownSummary(for: "sirichk0001") == nil], [true, true])
        return found
    }
}
#endif
