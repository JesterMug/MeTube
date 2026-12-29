import Foundation
import SwiftData

/// The taste record and what was said outright ("More Like This", things removed), on every device of
/// the same Apple Account: kept end-to-end encrypted in iCloud beside Recap's notes, whose record it
/// shares (a period of its own). Apple TV, which can't read videos itself, uses what the others learned.
///
/// So is what each video was found to be: a video read on one device is read for them all, so what's
/// left to read is the same everywhere, and what's behind the record can be seen on any of them.
enum TasteSync {
    static let recordPeriod = "taste", signalsPeriod = "taste.signals", mixPeriod = "taste.mix"
    /// The second mix, made beside the first; and the songs taken out of mixes by hand.
    static let otherMixPeriod = "taste.mix.other", mixRemovedPeriod = "taste.mix.removed"
    /// What Private Cloud Compute made of videos and of how subjects relate (see `CloudChecks`).
    static let checksPeriod = "taste.checks"
    /// What was said in videos watched on one device and not read yet: the reading they wait for can
    /// happen on any device, and each counts the same videos as waiting.
    static let heardPeriod = "taste.heard"
    /// The videos' notes, spread over a few rows so that reading a few more sends little.
    static let notePeriods = (0..<shards).map { "taste.notes.\($0)" }
    static let periods: Set<String> = Set([recordPeriod, signalsPeriod, mixPeriod, otherMixPeriod, mixRemovedPeriod, checksPeriod, heardPeriod] + notePeriods)

    /// Kept as a file on each device, and only passed between them here.
    static func isShared(_ period: String) -> Bool {
        period == signalsPeriod || period == mixRemovedPeriod || period == checksPeriod || period == heardPeriod || notePeriods.contains(period)
    }

    /// What this device made of a profile's watching and keeps beside the library: its topics, mixes, songs
    /// and what's near them. With an erase here or on another device, and a profile reset or deleted.
    static func forgetMade(_ profile: String) {
        Interests.forget(profile: profile)
        TasteNearby.forget(profile)
        AppleMusicLibrary.forget(profile)
        MusicMixModel.forgetKept(profile)
        Task { @MainActor in
            guard profile == Profiles.currentId else { return }
            MusicMixModel.shared.forget()
            TopPicksModel.shared.forget()
        }
    }

    private static let shards = 12
    /// The same on every device (Swift's own hashes aren't).
    static func shard(_ id: String) -> Int { id.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) % 100_003 } % shards }
    static let mostInShard = 250

    struct Notes: Codable, Sendable, Equatable {
        var notes: [String: VideoNote] = [:]
        /// Given up on, and how often they were tried.
        var tried: [String: Int] = [:]

        /// The fuller of each, then the later. When there are too many, notes for videos no longer in
        /// the library go first (`keeping`: the ones that are), then the oldest: a new device then has
        /// what it needs and reads nothing twice.
        func merged(with other: Notes, since erased: Date?, keeping: Set<String> = []) -> Notes {
            var all = Notes(notes: notes.merging(other.notes) { $1.isFuller(than: $0) ? $1 : $0 }, tried: tried.merging(other.tried, uniquingKeysWith: max))
            if let erased { all.notes = all.notes.filter { $0.value.read > erased } }
            if all.notes.count > TasteSync.mostInShard {
                let ranked = all.notes.sorted { a, b in
                    let aKept = keeping.contains(a.key), bKept = keeping.contains(b.key)
                    if aKept != bKept { return aKept }
                    return (a.value.read, a.key) > (b.value.read, b.key)
                }
                all.notes = Dictionary(uniqueKeysWithValues: ranked.prefix(TasteSync.mostInShard).map { ($0.key, $0.value) })
            }
            all.tried = all.tried.filter { all.notes[$0.key] == nil }
            return all
        }

        var packed: Data? {
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            return (try? encoder.encode(self)).flatMap { try? ($0 as NSData).compressed(using: .lzfse) as Data }
        }

        static func unpacked(_ data: Data) -> Notes? {
            (try? (data as NSData).decompressed(using: .lzfse) as Data).flatMap { try? JSONDecoder().decode(Notes.self, from: $0) }
        }
    }
}

extension VideoNote {
    /// Read by a later version, or with what's said in it, or later.
    func isFuller(than other: VideoNote) -> Bool {
        if version != other.version { return version > other.version }
        // (Its backdrop gone the same way: from a device whose version can't keep it.)
        if (backdrop != nil) != (other.backdrop != nil) { return backdrop != nil }
        // (One that's been through a device that couldn't keep its field is the lesser.)
        if (area != nil) != (other.area != nil) { return area != nil }
        if (outline != nil) != (other.outline != nil) { return outline != nil }
        if (style != nil) != (other.style != nil) { return style != nil }
        return read > other.read
    }
}

extension LibraryMaintenance {
    private func tasteNote(_ period: String, _ profile: String) -> RecapNote? {
        let id = "\(profile)/\(period)"
        var descriptor = FetchDescriptor<RecapNote>(predicate: #Predicate { $0.noteId == id }, sortBy: [SortDescriptor(\.writtenAt, order: .reverse)])
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }

    func tasteRow(_ period: String, _ profile: String) -> Data? { tasteNote(period, profile)?.payload }
    func putTasteRow(_ payload: Data, _ period: String, _ profile: String) { put(payload, period, profile) }

    private func put(_ payload: Data, _ period: String, _ profile: String) {
        if let note = tasteNote(period, profile) {
            // Nothing new to say: no upload.
            guard note.payload != payload else { return }
            note.payload = payload
            note.writtenAt = .now
        } else {
            modelContext.insert(RecapNote(profileId: profile, periodId: period, fingerprint: "v\(TasteProfile.version)", payload: payload))
        }
        keepChanges()
    }

    /// The shared record, unless the one just built here ranks above it (see `TasteProfile.ranks`):
    /// every device chooses by the same rule, so all of them show the same record rather than each
    /// its own. (A device that can't add as much, like Apple TV, takes the richer one and never
    /// overwrites it.)
    func syncedTaste(profile: String, over mine: TasteProfile, now: Date = .now) -> TasteProfile? {
        guard let note = tasteNote(TasteSync.recordPeriod, profile),
              let theirs = try? JSONDecoder().decode(TasteProfile.self, from: note.payload), theirs.version == TasteProfile.version,
              !mine.ranks(above: theirs) else { return nil }
        // A shared record left behind (built days before, from no more viewings than this one): the
        // fresh one wins, or an old record that read more videos would keep newer watching out for good.
        if mine.built.timeIntervalSince(theirs.built) > 2 * 86_400, mine.viewings >= theirs.viewings { return nil }
        // Made before the last word here (erased, a name taken out or put back, more or less like this):
        // it doesn't know of that yet, and would undo it. Its device makes another once it has heard.
        let signals = TasteSignals.load(profile)
        let lastWord = ([signals.erased].compactMap(\.self) + signals.removedAt.values + signals.restoredAt.values + signals.said.map(\.at)).max()
        if let lastWord, theirs.built <= lastWord { return nil }
        return theirs
    }

    /// When the shared taste rows last changed (any device), for following them.
    func tasteRowsChanged(profile: String) -> Date? {
        let ids = [TasteSync.recordPeriod, TasteSync.signalsPeriod].map { "\(profile)/\($0)" }
        let rows = (try? modelContext.fetch(FetchDescriptor<RecapNote>(predicate: #Predicate { ids.contains($0.noteId) }))) ?? []
        return rows.map(\.writtenAt).max()
    }

    /// When what's been read, or heard and waiting to be read, last changed on any device.
    func notesRowsChanged(profile: String) -> Date? {
        let ids = (TasteSync.notePeriods + [TasteSync.heardPeriod]).map { "\(profile)/\($0)" }
        let rows = (try? modelContext.fetch(FetchDescriptor<RecapNote>(predicate: #Predicate { ids.contains($0.noteId) }))) ?? []
        return rows.map(\.writtenAt).max()
    }

    /// What's been heard here, told to the other devices (and theirs learned): a small row, cheap
    /// enough to send while a video plays.
    func shareHeard(profile: String) {
        #if !os(tvOS)
        syncHeard(profile: profile, ids: readableIds(profile: profile))
        #endif
    }

    func publishTaste(_ record: TasteProfile, profile: String) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        put(data, TasteSync.recordPeriod, profile)
    }

    /// Both ways: what other devices were told is learned here, and what was said here is told to them.
    func syncSignals(profile: String) {
        let theirs = tasteNote(TasteSync.signalsPeriod, profile).flatMap { try? JSONDecoder().decode(TasteSignals.Store.self, from: $0.payload) }
        let before = TasteSignals.load(profile).erased
        let merged = TasteSignals.merge(theirs, profile: profile)
        // Erased on another device: what this one made of the same watching goes too.
        if let erased = merged.erased, before.map({ $0 < erased }) ?? true { TasteSync.forgetMade(profile) }
        guard !merged.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if let data = try? encoder.encode(merged) { put(data, TasteSync.signalsPeriod, profile) }
    }

    /// Both ways: what other devices read is known here, and what was read here is told to them. `ids`:
    /// this profile's own videos (a note is about a video, whoever watched it).
    func syncNotes(profile: String, ids: Set<String>) {
        let erased = TasteSignals.load(profile).erased
        VideoNotes.forgetIfErased(erased, profile: profile)
        let mine = VideoNotes.known(ids)
        var byShard = [TasteSync.Notes](repeating: TasteSync.Notes(), count: TasteSync.notePeriods.count)
        for (id, note) in mine.notes { byShard[TasteSync.shard(id)].notes[id] = note }
        for (id, times) in mine.tried { byShard[TasteSync.shard(id)].tried[id] = times }
        for (index, period) in TasteSync.notePeriods.enumerated() {
            let row = tasteNote(period, profile)
            let theirs = row.flatMap { TasteSync.Notes.unpacked($0.payload) } ?? TasteSync.Notes()
            let all = theirs.merged(with: byShard[index], since: erased, keeping: ids)
            VideoNotes.learn(all)
            // (Compared as they are, not as packed.)
            guard all != theirs, let data = all.packed else { continue }
            put(data, period, profile)
        }
        #if !os(tvOS)
        syncHeard(profile: profile, ids: ids)
        #endif
    }

    #if !os(tvOS)
    /// Both ways, like the notes: what was heard on the other devices waits here too, and what was heard
    /// here is told to them. (Once read, a video drops out of it on the next pass.)
    /// `ids`: this profile's videos. (Another profile's here aren't its to know.)
    private func syncHeard(profile: String, ids: Set<String>) {
        let row = tasteNote(TasteSync.heardPeriod, profile)
        var theirs: [String: VideoInside.Said] = [:]
        if let row {
            // A row this version can't read (another version's, or damaged) isn't written over: the
            // other devices' waiting videos would go with it.
            guard let read = (try? (row.payload as NSData).decompressed(using: .lzfse) as Data).flatMap({ try? JSONDecoder().decode([String: VideoInside.Said].self, from: $0) }) else {
                Log.intelligence.info("heard captions row not readable here; left as it is")
                return
            }
            theirs = read
        }
        VideoNotes.learnHeard(theirs.filter { ids.contains($0.key) })
        // (One this device doesn't know the profile has yet is left for the devices that do.)
        let all = VideoNotes.waitingHeard(among: ids).merging(theirs.filter { !ids.contains($0.key) }) { mine, _ in mine }
        guard all != theirs else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = (try? encoder.encode(all)).flatMap({ try? ($0 as NSData).compressed(using: .lzfse) as Data }) else { return }
        put(data, TasteSync.heardPeriod, profile)
    }
    #endif

    /// The mix made for now on whichever device made it first: the same one on them all.
    func syncedMix(profile: String) -> MusicMix? {
        guard let mix = tasteNote(TasteSync.mixPeriod, profile).flatMap({ try? JSONDecoder().decode(MusicMix.self, from: $0.payload) }) else { return nil }
        if let erased = TasteSignals.load(profile).erased, mix.built < erased { return nil }
        return mix
    }

    func publishMix(_ mix: MusicMix, profile: String) {
        if let data = try? JSONEncoder().encode(mix) { put(data, TasteSync.mixPeriod, profile) }
    }

    /// The second mix made beside `first` (whichever device made it), so each shows the same pair.
    func syncedOtherMix(beside first: MusicMix, profile: String) -> MusicMix? {
        guard let other = tasteNote(TasteSync.otherMixPeriod, profile).flatMap({ try? JSONDecoder().decode(MusicMix.self, from: $0.payload) }),
              other.beside == first.built, other.angle != nil else { return nil }
        if let erased = TasteSignals.load(profile).erased, other.built < erased { return nil }
        return other
    }

    func publishOtherMix(_ mix: MusicMix, profile: String) {
        if let data = try? JSONEncoder().encode(mix) { put(data, TasteSync.otherMixPeriod, profile) }
    }

    /// The songs taken out of mixes on any device, and when: this device's and the others', the later of
    /// each song's dates, kept here and sent on. Nothing from before what's known was erased.
    func syncMixRemoved(_ mine: [String: Date], profile: String) -> [String: Date] {
        let erased = TasteSignals.load(profile).erased ?? .distantPast
        let row = tasteNote(TasteSync.mixRemovedPeriod, profile)
        let theirs = row.flatMap { try? JSONDecoder().decode([String: Date].self, from: $0.payload) } ?? [:]
        // (Left out for a month: older ones are let go, so the list stays small.)
        let all = mine.merging(theirs) { max($0, $1) }.filter { $0.value > erased && Date.now.timeIntervalSince($0.value) < 30 * 86_400 }
        if all != theirs, let data = try? JSONEncoder().encode(all) { put(data, TasteSync.mixRemovedPeriod, profile) }
        return all
    }

    /// Erased: from iCloud too, so no device puts it back.
    func eraseTaste(profile: String) {
        for period in TasteSync.periods {
            let id = "\(profile)/\(period)"
            try? modelContext.delete(model: RecapNote.self, where: #Predicate { $0.noteId == id })
        }
        keepChanges()
    }
}
