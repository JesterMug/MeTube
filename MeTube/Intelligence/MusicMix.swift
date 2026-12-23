import Foundation
import Observation
import SwiftData
import SwiftUI

/// A music playlist made for now: songs you come back to at this time of day and in this mood, with
/// new ones from the radio of the best of them. Chosen on the device; the radio is the only thing asked for.
struct MusicMix: Codable, Sendable, Equatable {
    /// Plays as a playlist (see `ModelContext.playable`).
    static let id = "music-mix"
    /// Another, beside it: a different mood, or favourites left a while, or what was played this time of year.
    static let otherId = "music-mix-other"
    static func isMix(_ playlistId: String) -> Bool { playlistId == id || playlistId == otherId }
    static let length = 25
    /// Fewer isn't a playlist.
    static let least = 8

    var title: String
    var reason: String
    /// "Yorushika, Aimer and more"
    var artists: String
    var tracks: [VideoSummary]
    /// The time of day it was made for.
    var part: String
    var built = Date.now
    /// The playlist it's been kept as.
    var savedAs: String?
    /// Why it was chosen, and each song (by its video).
    var why: [WhyThis.Reason]?
    var songWhy: [String: String]?
    /// Nil for the mix for now; what sets the other apart ("mood", "rested", "seasonal").
    var angle: String?
    /// The other's: when the first it was made beside was made (so a device takes the pair together).
    var beside: Date?
    /// The lines under its name, as Apple Intelligence wrote them (`MixBlurb`). Nil until then, and
    /// the page shows a plain one instead.
    var blurb: String?
    /// What its page says under its name.
    var description: String { blurb ?? MixBlurb.plain(self) }
    var playlistId: String { angle == nil ? Self.id : Self.otherId }

    /// "Queen and more"
    var shortArtists: String {
        let first = artists.components(separatedBy: ", ").first ?? artists
        return first == artists ? artists : "\(first) and more"
    }

    /// A song of yours, as the choosing sees it.
    struct Song: Sendable {
        var video: VideoSummary
        var artist: String
        var score: Double
        /// Played at this time of day, and in all.
        var timesNow = 0
        var times = 0
        var isLiked = false
        var isWanted = false
        var isPlayedHere = false
        /// By an artist in the Apple Music library.
        var isLibraryArtist = false
        /// Fits the mood.
        var fitsMood = false
        /// Played around this time of year, a year or more ago.
        var isSeasonal = false
        /// Played often once, and not for a while.
        var isRested = false
        var timesToday = 0
        var moods: [String] = []
    }

    struct Choice: Sendable {
        var songs: [Song] = []
        var mood: VideoMood?
        var genre: String?
        var heard: Set<String> = []
        /// Their songs aren't chosen: left out, or asked for less of.
        var unwanted: Set<String> = []
        var place: String?
        /// What was just played had a say.
        var followsMood = false
        /// What was just watched (not music) had a say.
        var followsWatching = false
        /// Set on a second mix: what sets it apart from the first ("mood", "rested", "seasonal").
        var angle: String?
    }

    /// A second mix worth having beside the first, from the same songs: another mood there's enough of,
    /// else favourites left a while, else what was played at this time of year. Nil when there's no
    /// such thing to offer (never the first again under another name). `taken`: the first's songs.
    static func another(than choice: Choice, taken: Set<String>) -> Choice? {
        let open = choice.songs.filter { !taken.contains($0.video.id) }
        func made(_ songs: [Song], angle: String, mood: VideoMood? = nil) -> Choice {
            Choice(songs: songs, mood: mood, genre: nil, heard: choice.heard, unwanted: choice.unwanted, place: choice.place, angle: angle)
        }
        // Another mood: the one most of what's left is in, if that's enough for a mix of its own.
        var weight: [String: Double] = [:], count: [String: Int] = [:]
        for song in open { for mood in Set(song.moods) where mood != choice.mood?.rawValue { weight[mood, default: 0] += song.score; count[mood, default: 0] += 1 } }
        if let best = weight.filter({ (count[$0.key] ?? 0) >= least }).max(by: { ($0.value, $1.key) < ($1.value, $0.key) }), let mood = VideoMood(rawValue: best.key) {
            var songs = open.filter { $0.moods.contains(best.key) }
            for index in songs.indices { songs[index].fitsMood = true }
            return made(songs, angle: "mood", mood: mood)
        }
        let rested = open.filter(\.isRested)
        if rested.count >= least { return made(rested, angle: "rested") }
        let seasonal = open.filter(\.isSeasonal)
        if seasonal.count >= least { return made(seasonal, angle: "seasonal") }
        return nil
    }

    // MARK: Choosing

    /// Your songs for this moment, the best first.
    ///
    /// Each time a song was played counts, less the longer ago; more at this time of day, on this kind
    /// of day, and where you're listening. Then how it feels: the moods and energy of what you usually
    /// play now, and of what you've just played.
    static func choose(from viewings: [TasteProfile.Viewing], now: Date = .now, place: String? = nil, plays: [TasteSignals.Play] = [],
                       said: [TasteSignals.Said] = [], artists: [String: Double] = [:], removed: Set<String> = [],
                       note: (String) -> VideoNote? = { VideoNotes.of($0) }) -> Choice {
        let calendar = Calendar.current
        let part = TasteProfile.part(of: now), weekend = calendar.isDateInWeekend(now)
        func fits(_ date: Date) -> Bool { TasteProfile.part(of: date) == part }
        let weekday = calendar.component(.weekday, from: now), dayOfYear = calendar.ordinality(of: .day, in: .year, for: now) ?? 1
        /// Around this time of year, in an earlier one: what comes back with the season.
        func isThisSeason(_ date: Date) -> Bool {
            guard now.timeIntervalSince(date) > 300 * 86_400, let day = calendar.ordinality(of: .day, in: .year, for: date) else { return false }
            let apart = abs(day - dayOfYear)
            return min(apart, 365 - apart) <= 21
        }
        let songs = viewings.filter { $0.isMusic && ($0.length.map { $0 >= 60 && $0 <= 12 * 60 } ?? true) && !$0.title.isEmpty }

        // How now feels: the moods of what's played at this time, against what's played at any.
        var here: [String: Double] = [:], all: [String: Double] = [:], genres: [String: Double] = [:]
        var energy = 0.0, energyWeight = 0.0
        for play in songs where !play.liked {
            guard let note = note(play.videoId) else { continue }
            let age = now.timeIntervalSince(play.startedAt) / 86_400
            let recent = exp(-age / 60)
            // Just played: the mood you're in.
            let just = now.timeIntervalSince(play.startedAt) < 3 * 3600 ? 3.0 : 0
            let weight = recent * ((fits(play.startedAt) ? 1 : 0) * (calendar.isDateInWeekend(play.startedAt) == weekend ? 1.3 : 1) + just)
            for mood in note.moods {
                here[mood, default: 0] += weight
                all[mood, default: 0] += recent
            }
            if weight > 0 {
                energy += Double(note.energy) * weight
                energyWeight += weight
                if let genre = note.genre { genres[genre, default: 0] += weight }
            }
        }
        // What was just watched, music or not: after something calm, calm; after something lively, lively.
        // (Less than a song's say, and nothing where songs have already been played since.)
        var followsWatching = false
        for play in viewings where !play.isMusic && !play.liked && play.seconds >= 120 {
            let ago = now.timeIntervalSince(play.startedAt)
            guard ago >= 0, ago < 2 * 3600, let note = note(play.videoId) else { continue }
            let weight = 1.2 * (1 - ago / (2 * 3600))
            for mood in note.moods { here[mood, default: 0] += weight }
            energy += Double(note.energy) * weight
            energyWeight += weight
            followsWatching = true
        }
        let total = here.values.reduce(0, +), totalAll = all.values.reduce(0, +)
        let feels = Dictionary(uniqueKeysWithValues: here.map { ($0.key, total > 0 ? $0.value / total : 0) })
        // Named for its mood when that's plain, and not just how everything you play feels.
        let mood = total < 2 ? nil : feels.filter { $0.value >= 0.16 }
            .max { ($0.value * lift($0, all, totalAll), $1.key) < ($1.value * lift($1, all, totalAll), $0.key) }
            .flatMap { VideoMood(rawValue: $0.key) }
        let genre = genres.max { ($0.value, $1.key) < ($1.value, $0.key) }.flatMap { $0.value >= 1.5 ? $0.key : nil }
        let usualEnergy = energyWeight > 1 ? energy / energyWeight : nil

        let disliked = Set(said.filter { !$0.more }.map(\.videoId)), wanted = Set(said.filter(\.more).map(\.videoId))
        let unwanted = Set(said.filter { !$0.more }.compactMap { $0.author.map { WatchKind.artistName(fromChannel: $0).lowercased() } }).union(removed.map { $0.lowercased() })
        let playedHere = Set(plays.filter { $0.place == place && place != nil }.map(\.videoId))
        let highest = max(artists.values.max() ?? 1, 0.001)

        var found: [String: Song] = [:], latest: [String: Date] = [:]
        for play in songs {
            let artist = WatchKind.artistName(fromChannel: play.channelName ?? "")
            guard !disliked.contains(play.videoId), !unwanted.contains(artist.lowercased()) else { continue }
            let age = max(0, now.timeIntervalSince(play.startedAt) / 86_400)
            // Left almost at once says little for it.
            let heardWell = play.liked || !play.isMeasured || play.seconds >= 45
            var worth = play.liked ? 1.2 : heardWell ? exp(-age / 45) + 0.15 : -0.3
            if !play.liked, heardWell {
                if fits(play.startedAt) { worth *= 1.8 }
                if calendar.isDateInWeekend(play.startedAt) == weekend { worth *= 1.15 }
                // This very day of the week, at this time: a habit.
                if fits(play.startedAt), calendar.component(.weekday, from: play.startedAt) == weekday { worth *= 1.2 }
                // Long ago, but at this time of year: it counts as if it were lately.
                if isThisSeason(play.startedAt) { worth += 0.45 }
            }
            let video = VideoSummary(id: play.videoId, title: play.title, author: play.channelName, channelId: play.channelId,
                                     duration: play.length.map(formatDuration), thumbnail: nil, views: nil, published: nil)
            var song = found[play.videoId] ?? Song(video: video, artist: artist, score: 0)
            song.score += worth
            if play.liked { song.isLiked = true } else if heardWell {
                song.times += 1
                if fits(play.startedAt) { song.timesNow += 1 }
                if fits(play.startedAt), calendar.component(.weekday, from: play.startedAt) == weekday { song.timesToday += 1 }
                if isThisSeason(play.startedAt) { song.isSeasonal = true }
            }
            if song.video.author == nil { song.video = video; song.artist = artist }
            found[play.videoId] = song
            if !play.liked { latest[play.videoId] = max(latest[play.videoId] ?? .distantPast, play.startedAt) }
        }
        var ranked: [Song] = []
        for (id, entry) in found where entry.score > 0 {
            var song = entry
            // Played again and again counts, but not so one song drowns the rest.
            song.score = log(1 + song.score)
            if let note = note(id) {
                song.score *= 0.75 + min(0.8, note.moods.reduce(0) { $0 + (feels[$1] ?? 0) } * 1.4)
                if let usualEnergy { song.score *= 1 - abs(Double(note.energy) - usualEnergy) * 0.18 }
                if let genre, note.genre == genre { song.score *= 1.1 }
                song.fitsMood = mood.map { note.moods.contains($0.rawValue) } ?? false
                song.moods = note.moods
            }
            if wanted.contains(id) { song.score *= 1.4; song.isWanted = true }
            if playedHere.contains(id) { song.score *= 1.25; song.isPlayedHere = true }
            if let love = artists.first(where: { AppleMusic.sameArtist($0.key, song.artist) })?.value {
                song.score *= 1 + 0.3 * love / highest
                song.isLibraryArtist = true
            }
            // Only just heard: something else first.
            if let last = latest[id], now.timeIntervalSince(last) < 6 * 3600 { song.score *= 0.25 }
            // Played a good deal once and left alone since: due another hearing.
            if let last = latest[id], song.times >= 4, now.timeIntervalSince(last) > 60 * 86_400, !song.isSeasonal {
                song.score *= 1.2
                song.isRested = true
            }
            ranked.append(song)
        }
        ranked.sort { ($0.score, $1.video.id) > ($1.score, $0.video.id) }
        let justPlayed = songs.contains { !$0.liked && now.timeIntervalSince($0.startedAt) < 3 * 3600 && now >= $0.startedAt }
        return Choice(songs: ranked, mood: mood, genre: genre, heard: Set(found.keys).union(disliked), unwanted: unwanted, place: place, followsMood: justPlayed, followsWatching: followsWatching && !justPlayed)
    }

    private static func lift(_ mood: (key: String, value: Double), _ all: [String: Double], _ total: Double) -> Double {
        guard total > 0, let usual = all[mood.key], usual > 0 else { return 1 }
        return min(2, max(0.5, mood.value / (usual / total)))
    }

    /// Yours, with new ones among them: two, then one, never an artist twice running or more than three times.
    static func blend(_ choice: Choice, fresh: [VideoSummary], length: Int = MusicMix.length) -> [VideoSummary] {
        var mine = choice.songs.map { ($0.video, $0.artist.lowercased()) }
        var new = fresh.filter { !choice.heard.contains($0.id) }.map { ($0, WatchKind.artistName(fromChannel: $0.author ?? "").lowercased()) }
            .filter { !choice.unwanted.contains($0.1) }
        var tracks: [VideoSummary] = [], counts: [String: Int] = [:], titles = Set<String>(), last = ""
        func take(_ list: inout [(VideoSummary, String)]) -> Bool {
            // The first that doesn't follow its own artist; failing that, the first there's room for.
            func has(room artist: String) -> Bool { counts[artist, default: 0] < 3 }
            let at = list.firstIndex { has(room: $0.1) && ($0.1 != last || $0.1.isEmpty) } ?? list.firstIndex { has(room: $0.1) }
            guard let at else { list = []; return false }
            let (video, artist) = list.remove(at: at)
            // (The same song under two uploads.)
            guard titles.insert(TitleWords.of(video.title).sorted().joined(separator: " ") + "|" + artist).inserted else { return true }
            counts[artist, default: 0] += 1
            last = artist
            tracks.append(video)
            return true
        }
        var slot = 0
        while tracks.count < length, !(mine.isEmpty && new.isEmpty) {
            let wantsNew = slot % 3 == 2 || mine.isEmpty
            if wantsNew, !new.isEmpty { _ = take(&new) } else if !mine.isEmpty { _ = take(&mine) } else { _ = take(&new) }
            slot += 1
        }
        return tracks
    }

    /// What to ask the radio of: the best few of different artists.
    static func seeds(_ choice: Choice, count: Int = 2) -> [VideoSummary] {
        var artists = Set<String>()
        var found: [VideoSummary] = []
        for song in choice.songs where found.count < count && artists.insert(song.artist.lowercased()).inserted { found.append(song.video) }
        return found
    }

    /// The song and who it's by, as a list of songs has them: without "(Official Video)", the artist as
    /// the title spells it ("PSY", not "officialpsy"), and from someone else's upload, the title's own.
    static func credit(_ video: VideoSummary) -> (name: String, artist: String) {
        let channel = video.author ?? ""
        var artist = WatchKind.artistName(fromChannel: channel)
        for separator in [" - ", " – ", " — "] {
            guard let range = video.title.range(of: separator) else { continue }
            let before = video.title[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let after = WatchKind.songTitle(video.title[range.upperBound...].trimmingCharacters(in: .whitespaces), artist: "")
            if AppleMusic.plain(before) == AppleMusic.plain(artist) {
                artist = before
            } else if names(artist).contains(where: { $0.count >= 2 && AppleMusic.plain(before).contains(AppleMusic.plain($0)) }) {
                // With others, or written otherwise ("米津玄師, 宇多田ヒカル Kenshi Yonezu, Hikaru Utada - JANE DOE").
                return (after.isEmpty ? video.title : after, readable(artist))
            } else if !channel.hasSuffix(" - Topic"), !before.isEmpty, !after.isEmpty,
                      !AppleMusic.plain(video.title).contains(AppleMusic.plain(artist)) {
                return (after, before)
            }
            break
        }
        let name = AppleMusic.songName(inTitle: video.title, artists: [artist])
        return (name.isEmpty ? video.title : name, readable(artist))
    }

    /// An artist's name in each script it's written in ("米津玄師  Kenshi Yonezu").
    private static func names(_ artist: String) -> [String] {
        let words = artist.components(separatedBy: CharacterSet(charactersIn: " 　()（）/")).filter { !$0.isEmpty }
        let latin = words.filter { AppleMusic.script(of: $0) == nil }.joined(separator: " "), native = words.filter { AppleMusic.script(of: $0) != nil }.joined(separator: " ")
        return [artist, latin, native].filter { !$0.isEmpty }
    }

    /// In both scripts at once: the one this device is read in.
    static func readable(_ artist: String, language: String? = Locale.current.language.languageCode?.identifier) -> String {
        let all = names(artist)
        guard all.count == 3 else { return artist }
        return ["ja", "zh", "ko", "ru", "th", "ar", "he", "hi"].contains(language ?? "") ? all[2] : all[1]
    }

    private static func part(_ date: Date) -> String {
        switch TasteProfile.part(of: date) {
        case "morning": "Morning"
        case "afternoon": "Afternoon"
        case "evening": "Evening"
        default: "Night"
        }
    }

    // MARK: Why

    private static func placeName(_ place: String) -> String {
        switch place {
        case "headphones": "on headphones"
        case "car": "in the car"
        case "tv": "on a TV"
        default: "on this device's speaker"
        }
    }

    /// Why one song: the most telling thing about it.
    static func why(_ song: Song, _ choice: Choice, now: Date) -> String {
        let when = part(now).lowercased(), at = when == "night" ? "at night" : "in the \(when)"
        if song.isWanted { return "You asked for more like it" }
        if choice.angle == "mood", song.fitsMood, let mood = choice.mood { return "It feels \(mood.rawValue)" }
        if choice.angle == "rested", song.isRested { return "You haven't played it in a while" }
        if choice.angle == "seasonal", song.isSeasonal { return "You played it this time of year" }
        if song.timesToday >= 2 { return "You play it on \(now.formatted(.dateTime.weekday(.wide)))s \(at)" }
        if song.timesNow >= 2 { return "You play it \(at)" }
        if song.isSeasonal { return "You played it this time of year" }
        if song.isLiked { return "You liked it" }
        if song.isPlayedHere, let place = choice.place { return "You play it \(placeName(place))" }
        if song.fitsMood, let mood = choice.mood { return "It feels \(mood.rawValue)" }
        if song.isLibraryArtist { return "Their music is in your library" }
        if song.isRested { return "You haven't played it in a while" }
        if song.times >= 3 { return "You play it often" }
        return "You played it lately"
    }

    /// Why the whole of it, each with how many of its songs.
    static func why(_ tracks: [VideoSummary], _ choice: Choice, radio: [String: String], library: Set<String> = [], now: Date) -> (all: [WhyThis.Reason], songs: [String: String]) {
        let mine = Dictionary(choice.songs.map { ($0.video.id, $0) }, uniquingKeysWith: { first, _ in first })
        let chosen = tracks.compactMap { mine[$0.id] }
        // New here: from your Apple Music library, or from a radio.
        let fromLibrary = tracks.filter { mine[$0.id] == nil && library.contains($0.id) }
        let new = tracks.filter { mine[$0.id] == nil && !library.contains($0.id) }
        let when = part(now).lowercased(), at = when == "night" ? "at night" : "in the \(when)"
        var all: [WhyThis.Reason] = []
        func add(_ symbol: String, _ count: Int, _ one: String, _ many: String) {
            if count > 0 { all.append(.init(symbol: symbol, text: count == 1 ? "1 song \(one)" : "\(count) songs \(many)")) }
        }
        if choice.angle == nil {
            add(when == "morning" ? "sunrise" : when == "afternoon" ? "sun.max" : when == "evening" ? "sunset" : "moon.stars", chosen.count { $0.timesNow > 0 }, "you play \(at)", "you play \(at)")
        }
        if choice.angle == "mood", let mood = choice.mood {
            all.append(.init(symbol: "face.smiling", text: "A \(mood.rawValue) mood, for a change"))
        } else if let mood = choice.mood {
            all.append(.init(symbol: "face.smiling", text: choice.followsMood ? "A \(mood.rawValue) mood, like what you've just played" : choice.followsWatching ? "A \(mood.rawValue) mood, like what you've just watched" : "A \(mood.rawValue) mood, like what you usually play \(at)"))
        }
        if let genre = choice.genre { all.append(.init(symbol: "guitars", text: "\(genre.prefix(1).uppercased() + genre.dropFirst()), which you play most \(at)")) }
        add("calendar", chosen.count(where: \.isSeasonal), "you played this time of year", "you played this time of year")
        add("arrow.counterclockwise", chosen.count(where: \.isRested), "you haven't played in a while", "you haven't played in a while")
        add("hand.thumbsup", chosen.count(where: \.isLiked), "you liked", "you liked")
        add("plus.circle", chosen.count(where: \.isWanted), "you asked for more like", "you asked for more like")
        if let place = choice.place { add("headphones", chosen.count(where: \.isPlayedHere), "you play \(placeName(place))", "you play \(placeName(place))") }
        add("music.note.house", chosen.count(where: \.isLibraryArtist), "by an artist in your Apple Music library", "by artists in your Apple Music library")
        if !fromLibrary.isEmpty {
            all.append(.init(symbol: "music.note.list", text: fromLibrary.count == 1 ? "1 song from your Apple Music library, new here"
                                                                                     : "\(fromLibrary.count) songs from your Apple Music library, new here"))
        }
        if !new.isEmpty {
            var seen = Set<String>()
            let from = new.compactMap { radio[$0.id] }.filter { seen.insert($0).inserted }
            let text = new.count == 1 ? "1 new song" : "\(new.count) new songs"
            all.append(.init(symbol: "sparkles", text: from.isEmpty ? text : "\(text), from the radio of \(from.prefix(2).joined(separator: " and "))"))
        }
        if choice.songs.count > chosen.count, !choice.unwanted.isEmpty { all.append(.init(symbol: "minus.circle", text: "Nothing you asked for less of")) }
        var songs = Dictionary(uniqueKeysWithValues: chosen.map { ($0.video.id, why($0, choice, now: now)) })
        for track in new { songs[track.id] = radio[track.id].map { "New, from \($0)'s radio" } ?? "New to you" }
        for track in fromLibrary { songs[track.id] = "From your Apple Music library" }
        return (all, songs)
    }

    static func made(_ choice: Choice, fresh: [VideoSummary], radio: [String: String] = [:], library: Set<String> = [], title: String? = nil, now: Date = .now) -> MusicMix? {
        let tracks = blend(choice, fresh: fresh)
        guard tracks.count >= least else { return nil }
        let reasons = why(tracks, choice, radio: radio, library: library, now: now)
        var seen = Set<String>()
        let artists = tracks.map { credit($0).artist }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        let names = artists.count > 2 ? "\(artists[0]), \(artists[1]) and more" : artists.joined(separator: " and ")
        let reason = switch choice.angle {
        case "mood": "Another mood"
        case "rested": "Not played lately"
        case "seasonal": "From this time of year"
        default: "Your \(part(now).lowercased()) mix"
        }
        return MusicMix(title: title ?? MixNames.composed(MixNames.Moment(mood: choice.mood, genre: choice.genre, angle: choice.angle, now: now).of(tracks), seed: 0), reason: reason,
                        artists: names, tracks: tracks, part: TasteProfile.part(of: now), built: now, why: reasons.all, songWhy: reasons.songs, angle: choice.angle)
    }
}

extension LibraryMaintenance {
    func musicChoice(profile: String, place: String?) -> MusicMix.Choice {
        let signals = TasteSignals.load(profile)
        return MusicMix.choose(from: tasteViewings(profile: profile), place: place, plays: signals.plays, said: signals.said,
                               artists: AppleMusicLibrary.artists(profile), removed: signals.removed)
    }
}

/// The mix on Home: made again as the time of day changes, or after a few hours, and kept meanwhile.
@MainActor @Observable
final class MusicMixModel {
    static let shared = MusicMixModel()

    private(set) var mix: MusicMix?
    /// A second, different one, when there's one worth offering (see `MusicMix.another`).
    private(set) var other: MusicMix?
    func mix(for playlistId: String) -> MusicMix? { playlistId == MusicMix.otherId ? other : mix }
    /// Its page is on screen.
    @ObservationIgnored var isOpen = false
    private var profile: String
    private var working = false
    private static let maxAge: TimeInterval = 4 * 3600

    init() {
        profile = Profiles.currentId
        mix = Self.kept(profile)
        other = mix == nil ? nil : Self.kept(profile, other: true)
        #if DEBUG
        if let sample = DemoLaunch.sampleMix { (mix, other) = (sample, nil) }
        #endif
    }

    private nonisolated static func file(_ profile: String, other: Bool = false) -> URL {
        URL.cachesDirectory.appending(path: "MeTube/music-mix-v2\(other ? "-other" : "")\(profile.isEmpty ? "" : "-\(profile)").json")
    }

    private static func kept(_ profile: String, other: Bool = false) -> MusicMix? {
        guard TasteProfile.isEnabled else { return nil }
        return (try? Data(contentsOf: file(profile, other: other))).flatMap { try? JSONDecoder().decode(MusicMix.self, from: $0) }
    }

    /// Without the songs taken out of mixes by hand.
    private static func leaving(_ ids: Set<String>, out choice: MusicMix.Choice) -> MusicMix.Choice {
        guard !ids.isEmpty else { return choice }
        var choice = choice
        choice.songs.removeAll { ids.contains($0.video.id) }
        return choice
    }

    private var isPlaying: Bool { PlayQueue.shared.list.map { MusicMix.isMix($0.playlistId) } ?? false }

    /// Songs new to you, from the radios of the best of a choice's, each with whose radio it came from.
    private func fresh(for choice: MusicMix.Choice, seeds count: Int) async -> (tracks: [VideoSummary], radio: [String: String]) {
        var fresh: [VideoSummary] = [], radio: [String: String] = [:]
        guard choice.songs.count >= 3, !Connection.shared.isLowData else { return ([], [:]) }
        // Taken in turn from each radio, so neither has it to itself.
        var radios: [[VideoSummary]] = []
        for seed in MusicMix.seeds(choice, count: count) {
            guard let tracks = try? await YouTubeEngine.shared.quietly({ try await $0.musicRadio(seed.id) }).tracks.dropFirst().prefix(20) else { continue }
            radios.append(Array(tracks))
            for track in tracks where radio[track.id] == nil { radio[track.id] = MusicMix.credit(seed).artist }
        }
        for index in 0..<(radios.map(\.count).max() ?? 0) { for radio in radios where radio.indices.contains(index) { fresh.append(radio[index]) } }
        let matcher = TasteProfile.current().matcher()
        var seen = Set<String>()
        return (fresh.filter { seen.insert($0.id).inserted && matcher.fit($0) > -0.2 }, radio)
    }

    /// The other beside a first from another device: the one made with it, else one made here (and sent on).
    private func takeOther(beside first: MusicMix, profile current: String) async {
        let library = await LibraryMaintenance.background()
        if let synced = await library.syncedOtherMix(beside: first, profile: current) {
            guard current == Profiles.currentId, !isOpen, !isPlaying else { return }
            return setOther(synced)
        }
        // (Its device found none worth making, or hasn't sent it yet: one made here, once.)
        if other?.beside == first.built { return }
        let choice = await library.musicChoice(profile: current, place: ListeningPlace.current)
        guard current == Profiles.currentId else { return }
        await makeOther(from: choice, beside: first, profile: current)
    }

    /// The second mix, made after the first from what the first left: a different mood, or favourites
    /// left a while, or this time of year's. None when there's nothing of the kind.
    private func makeOther(from choice: MusicMix.Choice, beside first: MusicMix, profile current: String) async {
        let gone = Self.leftOutIds(current)
        guard let second = MusicMix.another(than: Self.leaving(gone, out: choice), taken: Set(first.tracks.map(\.id))) else { return setOther(nil) }
        // (One radio, of its best: few questions asked of YouTube for it. None of the first's songs again.)
        let found = await fresh(for: second, seeds: 1)
        let taken = Set(first.tracks.map(\.id)).union(gone)
        // (Another profile now: what it shows is left alone.)
        guard current == Profiles.currentId, current == profile else { return }
        guard var made = MusicMix.made(second, fresh: found.tracks.filter { !taken.contains($0.id) }, radio: found.radio) else { return setOther(nil) }
        made.title = await MixNames.name(for: .init(mood: second.mood, genre: nil, place: ListeningPlace.current, angle: second.angle), tracks: made.tracks, profile: current)
        made.beside = first.built
        guard current == Profiles.currentId, !isOpen, !isPlaying else { return }
        // Another device may have sent one for the same first meanwhile: that one, so they match.
        let library = await LibraryMaintenance.background()
        if let synced = await library.syncedOtherMix(beside: first, profile: current) { return setOther(synced) }
        setOther(made)
        await library.publishOtherMix(made, profile: current)
        describe(MusicMix.otherId)
    }

    private func setOther(_ new: MusicMix?) {
        if new != other { withAnimation(.smooth(duration: 0.35)) { other = new } }
        let file = Self.file(profile, other: true)
        if let new, let data = try? JSONEncoder().encode(new) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        } else {
            try? FileManager.default.removeItem(at: file)
        }
    }

    func refresh() async {
        #if DEBUG
        // `--demo-picks`: what's kept stays as it is, to look at.
        if CommandLine.arguments.contains("--demo-picks") || DemoLaunch.sampleMix != nil { return }
        #endif
        let current = Profiles.currentId
        if current != profile {
            profile = current
            triedOther = false
            show(Self.kept(current))
            other = mix == nil ? nil : Self.kept(current, other: true)
        }
        guard TasteProfile.isEnabled else { return show(nil) }
        // (Not changed while it's being played.)
        guard !working, !isOpen, !isPlaying else { return }
        working = true
        defer { working = false }
        let library = await LibraryMaintenance.background()
        // Songs taken out of mixes on the other devices are left out here too.
        MusicMixModel.restoreRemoved(await library.syncMixRemoved(Self.removed(current), profile: current), profile: current)
        // Made already on another device: that one, and the first made where two were.
        let theirs = await library.syncedMix(profile: current).flatMap { Self.isForNow($0) ? $0 : nil }
        guard current == Profiles.currentId else { return }
        let mine = mix.flatMap { Self.isForNow($0) ? $0 : nil }
        if let theirs, mine.map({ theirs.built < $0.built || (theirs.built == $0.built && (theirs.tracks.count < $0.tracks.count || (theirs.savedAs != nil && $0.savedAs == nil) || (theirs.blurb != nil && $0.blurb == nil))) }) ?? true {
            show(theirs)
            keep(theirs)
            await takeOther(beside: theirs, profile: current)
            return
        }
        if let mine {
            describe(MusicMix.id)
            describe(MusicMix.otherId)
            // The other made beside it on another device, or as changed there (a song taken out).
            // (Not this device's own change on its way out: only another mix, fewer songs or newly kept.)
            if let synced = await library.syncedOtherMix(beside: mine, profile: current),
               other.map({ synced.built != $0.built || synced.tracks.count < $0.tracks.count || (synced.savedAs != nil && $0.savedAs == nil) || (synced.blurb != nil && $0.blurb == nil) }) ?? true {
                guard current == Profiles.currentId, !isOpen, !isPlaying else { return }
                return setOther(synced)
            }
            if other == nil, !triedOther {
                triedOther = true
                let choice = await LibraryMaintenance.background().musicChoice(profile: current, place: ListeningPlace.current)
                guard current == Profiles.currentId else { return }
                await makeOther(from: choice, beside: mine, profile: current)
            }
            return
        }
        let choice = Self.leaving(Self.leftOutIds(current), out: await LibraryMaintenance.background().musicChoice(profile: current, place: ListeningPlace.current))
        let (fresh, radio) = await fresh(for: choice, seeds: 2)
        // Songs from the Apple Music library not played here yet, taking turns with the radio's.
        let fromLibrary = await LibraryFinds.songs(for: choice, profile: current)
        var mixed: [VideoSummary] = []
        for index in 0..<max(fromLibrary.count, fresh.count) {
            if fromLibrary.indices.contains(index) { mixed.append(fromLibrary[index]) }
            if fresh.indices.contains(index) { mixed.append(fresh[index]) }
        }
        guard current == Profiles.currentId else { return }
        // Offline, say: what there was stays.
        let gone = Self.leftOutIds(current)
        guard var made = MusicMix.made(choice, fresh: mixed.filter { !gone.contains($0.id) }, radio: radio, library: Set(fromLibrary.map(\.id))) else { return }
        made.title = await MixNames.name(for: .init(mood: choice.mood, genre: choice.genre, place: ListeningPlace.current), tracks: made.tracks, profile: current)
        guard current == Profiles.currentId else { return }
        // (Opened, or started, while it was being made.)
        guard !isOpen, !isPlaying else { return }
        show(made)
        keep(made)
        await LibraryMaintenance.background().publishMix(made, profile: current)
        describe(MusicMix.id)
        triedOther = true
        await makeOther(from: choice, beside: made, profile: current)
    }

    /// Has Apple Intelligence write the lines under a mix's name, when it has none yet: once, then kept
    /// and sent on with it, so the other devices (Apple TV among them) show the same. Meanwhile, and
    /// without Apple Intelligence, the page shows the plain lines.
    func describe(_ mixId: String) {
        // (Nobody waits on it: never beside a video or a song. Asked again as the mixes are next looked at.)
        guard AppleIntelligence.isReady, AppleIntelligence.mayWorkNow, let mix = mix(for: mixId), mix.blurb == nil, !describing.contains(mixId) else { return }
        describing.insert(mixId)
        let profile = profile
        Task {
            defer { describing.remove(mixId) }
            guard let text = await MixBlurb.written(mix) else { return }
            // Still the same mix: not made again meanwhile, nor another profile's.
            guard profile == self.profile, var now = self.mix(for: mixId), now.built == mix.built, now.blurb == nil else { return }
            now.blurb = text
            if mixId == MusicMix.otherId {
                setOther(now)
                await LibraryMaintenance.background().publishOtherMix(now, profile: profile)
            } else {
                withAnimation(.smooth(duration: 0.35)) { self.mix = now }
                keep(now)
                await LibraryMaintenance.background().publishMix(now, profile: profile)
            }
        }
    }

    @ObservationIgnored private var describing: Set<String> = []

    /// (Looked for once a launch where the first was already here: not on every visit to Home.)
    @ObservationIgnored private var triedOther = false

    private static func isForNow(_ mix: MusicMix) -> Bool {
        mix.why != nil && mix.part == TasteProfile.part(of: .now) && (0..<maxAge).contains(Date.now.timeIntervalSince(mix.built))
    }

    func saved(_ mixId: String = MusicMix.id, as playlistId: String) {
        if mixId == MusicMix.otherId {
            guard var other else { return }
            other.savedAs = playlistId
            setOther(other)
            let profile = profile
            Task { await LibraryMaintenance.background().publishOtherMix(other, profile: profile) }
            return
        }
        guard var mix else { return }
        mix.savedAs = playlistId
        self.mix = mix
        keep(mix)
        let profile = profile
        Task { await LibraryMaintenance.background().publishMix(mix, profile: profile) }
    }

    private func keep(_ mix: MusicMix) {
        guard let data = try? JSONEncoder().encode(mix) else { return }
        let file = Self.file(profile)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    /// Taken out of a mix by hand: gone from it now (and from the list playing, if it's this one), and
    /// left out of the mixes made after, for a few weeks.
    func remove(_ videoId: String, from mixId: String) {
        let profile = profile
        if mixId == MusicMix.otherId {
            guard var other, other.tracks.contains(where: { $0.id == videoId }) else { return }
            other.tracks.removeAll { $0.id == videoId }
            setOther(other.tracks.isEmpty ? nil : other)
            if !other.tracks.isEmpty { Task { await LibraryMaintenance.background().publishOtherMix(other, profile: profile) } }
        } else {
            guard var mix, mix.tracks.contains(where: { $0.id == videoId }) else { return }
            mix.tracks.removeAll { $0.id == videoId }
            withAnimation(.smooth(duration: 0.3)) { self.mix = mix }
            keep(mix)
            Task { await LibraryMaintenance.background().publishMix(mix, profile: profile) }
        }
        var removed = Self.removed(profile).filter { Date.now.timeIntervalSince($0.value) < Self.leftOut }
        removed[videoId] = .now
        UserDefaults.standard.set(removed.mapValues(\.timeIntervalSince1970), forKey: Self.removedKey(profile))
        Task { _ = await LibraryMaintenance.background().syncMixRemoved(removed, profile: profile) }
        if let changed = self.mix(for: mixId) {
            PlayQueue.shared.follow(playlistId: mixId, name: changed.title, videos: changed.tracks)
            PlayQueue.shared.browsedPlaylistChanged(playlistId: mixId, name: changed.title, videos: changed.tracks)
        } else {
            PlayQueue.shared.follow(playlistId: mixId, name: "", videos: [])
        }
    }

    private static let leftOut: TimeInterval = 30 * 86_400
    nonisolated private static func removedKey(_ profile: String) -> String { "mix.removed.\(profile)" }
    /// Songs taken out of mixes, with when.
    nonisolated static func removed(_ profile: String) -> [String: Date] {
        ((UserDefaults.standard.dictionary(forKey: removedKey(profile)) as? [String: Double]) ?? [:]).mapValues(Date.init(timeIntervalSince1970:))
    }
    nonisolated static func forgetRemoved(profile: String) { UserDefaults.standard.removeObject(forKey: removedKey(profile)) }

    /// A backup's: the later of each song's two dates.
    nonisolated static func restoreRemoved(_ theirs: [String: Date], profile: String) {
        let merged = removed(profile).merging(theirs) { max($0, $1) }
        UserDefaults.standard.set(merged.mapValues(\.timeIntervalSince1970), forKey: removedKey(profile))
    }

    /// Those still left out.
    private static func leftOutIds(_ profile: String) -> Set<String> {
        Set(removed(profile).filter { Date.now.timeIntervalSince($0.value) < leftOut }.keys)
    }

    /// What's kept of a profile's mixes, whichever profile is showing.
    nonisolated static func forgetKept(_ profile: String) {
        forgetRemoved(profile: profile)
        for other in [false, true] { try? FileManager.default.removeItem(at: file(profile, other: other)) }
        MixNames.forget(profile)
    }

    /// With Clear History, or when what's known is erased.
    func forget() {
        Self.forgetKept(profile)
        show(nil)
        setOther(nil)
    }

    private func show(_ new: MusicMix?) {
        guard new != mix else { return }
        withAnimation(.smooth(duration: 0.35)) { mix = new }
    }
}

/// Songs from the Apple Music library that haven't been played in KoTube yet, found on YouTube for
/// mixes. A song is looked for once (by artist and title) and kept only when the result is the same
/// song: same artist, same title, same version and about the same length (`AppleMusic.agrees`). At
/// most three new songs are looked for each time a mix is made, and what was found (or not) is
/// remembered on the device, so YouTube is asked little.
enum LibraryFinds {
    struct Found: Codable, Sendable {
        var video: VideoSummary?
        var at: Date
    }

    static let lookupsPerMix = 3
    static let mostPerMix = 6

    private static func file(_ profile: String) -> URL { TasteProfile.folder.appending(path: "library-finds-\(profile.isEmpty ? "main" : profile).json") }

    static func key(artist: String, title: String) -> String { AppleMusic.plain(artist) + "|" + AppleMusic.core(title) }

    private static func load(_ profile: String) -> [String: Found] {
        (try? Data(contentsOf: file(profile))).flatMap { try? JSONDecoder().decode([String: Found].self, from: $0) } ?? [:]
    }

    /// The order favourites are tried in: by how loved, shuffled a little by day, so mixes don't
    /// always bring the same few.
    static func ordered(_ favourites: [AppleMusicLibrary.Favourite], day: Int) -> [AppleMusicLibrary.Favourite] {
        func jitter(_ favourite: AppleMusicLibrary.Favourite) -> Double {
            let seed = "\(day)|\(favourite.artist)|\(favourite.title)".utf8.reduce(UInt64(1469598103934665603)) { ($0 ^ UInt64($1)) &* 1099511628211 }
            return 0.6 + Double(seed % 1000) / 2500
        }
        return favourites.sorted { ($0.score * jitter($0), $1.title) > ($1.score * jitter($1), $0.title) }
    }

    /// Up to `mostPerMix` of the library's favourites not played here yet, as videos.
    @MainActor static func songs(for choice: MusicMix.Choice, profile: String, now: Date = .now) async -> [VideoSummary] {
        let favourites = AppleMusicLibrary.favourites(profile)
        guard !favourites.isEmpty, TasteProfile.isEnabled, !Connection.shared.isLowData else { return [] }
        let played = Set(choice.songs.map { key(artist: $0.artist, title: MusicMix.credit($0.video).name) })
        var known = load(profile)
        var found: [VideoSummary] = [], lookups = 0, changed = false
        let day = Int(now.timeIntervalSince1970 / 86_400)
        for favourite in ordered(Array(favourites.prefix(80)), day: day) where found.count < mostPerMix {
            let key = key(artist: favourite.artist, title: favourite.title)
            guard !played.contains(key) else { continue }
            if let seen = known[key] {
                if let video = seen.video {
                    if !choice.heard.contains(video.id) { found.append(video) }
                    continue
                }
                // Not found: looked for again after a month.
                if now.timeIntervalSince(seen.at) < 30 * 86_400 { continue }
            }
            guard lookups < lookupsPerMix else { continue }
            lookups += 1
            let video = await look(for: favourite)
            known[key] = Found(video: video, at: now)
            changed = true
            if let video, !choice.heard.contains(video.id) { found.append(video) }
        }
        if changed, let data = try? JSONEncoder().encode(known) { TasteProfile.write(data, to: file(profile)) }
        return found
    }

    /// The song on YouTube, when a search's first few results have it. The artist's own upload (their
    /// channel, or YouTube's "Topic" one) comes first, even at another length (a radio edit of an album
    /// track is still theirs); anyone else's only when it's the same length too. Looked for once more,
    /// by the artist's "Topic" channel, when the first search had only others'.
    static func look(for favourite: AppleMusicLibrary.Favourite) async -> VideoSummary? {
        func matching(_ query: String) async -> (own: VideoSummary?, other: VideoSummary?) {
            guard let results = try? await YouTubeEngine.shared.quietly({ try await $0.search(query) }) else { return (nil, nil) }
            var own: VideoSummary?, other: VideoSummary?
            for video in results.videos.prefix(8) {
                let credit = MusicMix.credit(video), length = video.duration.flatMap(parseDuration)
                let theirs = AppleMusic.sameArtist(WatchKind.artistName(fromChannel: video.author ?? ""), favourite.artist)
                if own == nil, theirs, AppleMusic.agrees(track: favourite.title, by: favourite.artist, seconds: nil,
                                                         song: credit.name, artist: credit.artist, length: length) { own = video }
                if other == nil, AppleMusic.agrees(track: favourite.title, by: favourite.artist, seconds: favourite.seconds,
                                                   song: credit.name, artist: credit.artist, length: length) { other = video }
            }
            return (own, other)
        }
        let first = await matching("\(favourite.artist) \(favourite.title)")
        if let own = first.own { return own }
        return await matching("\(favourite.artist) - Topic \(favourite.title)").own ?? first.other
    }

    static func forget(_ profile: String) { try? FileManager.default.removeItem(at: file(profile)) }
}
