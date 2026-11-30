import Foundation
import SwiftData

/// The taste record and what was said outright ("More Like This", things removed), on every device of
/// the same Apple Account: kept end-to-end encrypted in iCloud beside Recap's notes, whose record it
/// shares (a period of its own). Apple TV, which can't read videos itself, uses what the others learned.
enum TasteSync {
    static let recordPeriod = "taste", signalsPeriod = "taste.signals"
    static let periods: Set<String> = [recordPeriod, signalsPeriod]
}

extension LibraryMaintenance {
    private func tasteNote(_ period: String, _ profile: String) -> RecapNote? {
        let id = "\(profile)/\(period)"
        var descriptor = FetchDescriptor<RecapNote>(predicate: #Predicate { $0.noteId == id }, sortBy: [SortDescriptor(\.writtenAt, order: .reverse)])
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }

    private func put(_ payload: Data, _ period: String, _ profile: String) {
        if let note = tasteNote(period, profile) {
            // Nothing new to say: no upload.
            guard note.payload != payload else { return }
            note.payload = payload
            note.writtenAt = .now
        } else {
            modelContext.insert(RecapNote(profileId: profile, periodId: period, fingerprint: "v\(TasteProfile.version)", payload: payload))
        }
        try? modelContext.save()
    }

    /// Another device's record, if it understands more than `mine` and isn't old.
    func syncedTaste(profile: String, over mine: TasteProfile, now: Date = .now) -> TasteProfile? {
        guard let note = tasteNote(TasteSync.recordPeriod, profile), now.timeIntervalSince(note.writtenAt) < 14 * 86_400,
              let theirs = try? JSONDecoder().decode(TasteProfile.self, from: note.payload), theirs.version == TasteProfile.version,
              theirs.understood > mine.understood else { return nil }
        return theirs
    }

    func publishTaste(_ record: TasteProfile, profile: String) {
        guard let data = try? JSONEncoder().encode(record) else { return }
        put(data, TasteSync.recordPeriod, profile)
    }

    /// Both ways: what other devices were told is learned here, and what was said here is told to them.
    func syncSignals(profile: String) {
        let theirs = tasteNote(TasteSync.signalsPeriod, profile).flatMap { try? JSONDecoder().decode(TasteSignals.Store.self, from: $0.payload) }
        let merged = TasteSignals.merge(theirs, profile: profile)
        guard !merged.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        if let data = try? encoder.encode(merged) { put(data, TasteSync.signalsPeriod, profile) }
    }

    /// Erased: from iCloud too, so no device puts it back.
    func eraseTaste(profile: String) {
        for period in TasteSync.periods {
            let id = "\(profile)/\(period)"
            try? modelContext.delete(model: RecapNote.self, where: #Predicate { $0.noteId == id })
        }
        try? modelContext.save()
    }
}
