import SwiftData
import SwiftUI
#if !os(tvOS)
import FoundationModels
#endif

/// Pick for Me: three videos from Watch Later that fit the time you have, favouring channels you
/// watch most and things saved longest ago. With Apple Intelligence, say what you're in the mood for.
enum PickForMe {
    struct Pick: Identifiable, Hashable {
        let video: VideoSummary
        let reason: String
        let isWritten: Bool
        var id: String { video.id }
    }

    struct Candidate: Sendable {
        let video: VideoSummary
        let length: Int?
        let addedAt: Date
    }

    /// Time budgets offered, in minutes (nil: any length).
    static let budgets: [Int?] = [10, 20, 45, 90, nil]

    /// Short enough for five to share a phone's width: "20 min", "1½ hr", "Any".
    static func budgetLabel(_ minutes: Int?) -> String {
        guard let minutes else { return "Any" }
        if minutes < 60 { return "\(minutes) min" }
        let hours = minutes / 60
        return minutes % 60 == 30 ? "\(hours)½ hr" : "\(hours) hr"
    }

    /// Fitting candidates, best first.
    static func ranked(_ candidates: [Candidate], minutes: Int?, taste: Taste, progress: [String: Double], now: Date = .now) -> [Candidate] {
        let budget = minutes.map { Double($0 * 60) }
        let oldest = candidates.map(\.addedAt).min() ?? now
        let span = max(now.timeIntervalSince(oldest), 1)
        return candidates.filter { candidate in
            guard !Watched.isFinished(progress: progress[candidate.video.id], length: nil) else { return false }
            guard let budget else { return true }
            guard let length = candidate.length else { return false }
            return Double(length) <= budget
        }
        .map { candidate -> (Candidate, Double) in
            // Fills the time well, from a channel you like, waiting a while: in that order.
            let fit = budget.map { budget in Double(candidate.length ?? 0) / budget } ?? 0.5
            let waited = now.timeIntervalSince(candidate.addedAt) / span
            return (candidate, fit * 0.4 + taste.affinity(candidate.video.channelId) * 0.4 + waited * 0.2)
        }
        .sorted { $0.1 > $1.1 }
        .map(\.0)
    }

    /// The top three, no two from the same channel when it can be helped.
    static func picks(from ranked: [Candidate], taste: Taste) -> [Pick] {
        var chosen: [Candidate] = []
        var channels: Set<String> = []
        for candidate in ranked where chosen.count < 3 {
            let channel = candidate.video.channelId ?? candidate.video.author ?? candidate.video.id
            if channels.insert(channel).inserted { chosen.append(candidate) }
        }
        for candidate in ranked where chosen.count < 3 && !chosen.contains(where: { $0.video.id == candidate.video.id }) {
            chosen.append(candidate)
        }
        return chosen.map { candidate in
            let reason = taste.affinity(candidate.video.channelId) >= 0.5
                ? "From a channel you love"
                : "Saved \(relativeDate(candidate.addedAt))"
            return Pick(video: candidate.video, reason: reason, isWritten: false)
        }
    }

    #if !os(tvOS)
    @Generable
    struct MoodPicks {
        @Guide(description: "The best videos for the mood, best first", .count(1...3))
        var picks: [MoodPick]
    }

    @Generable
    struct MoodPick {
        @Guide(description: "The number of the chosen video in the list")
        var number: Int
        @Guide(description: "Why it suits the mood, in under 12 words, speaking to the viewer as you")
        var reason: String
    }

    /// Apple Intelligence chooses among the best-fitting candidates for the mood described.
    static func picks(from ranked: [Candidate], mood: String) async throws -> [Pick] {
        let shortlist = Array(ranked.prefix(40))
        let list = shortlist.enumerated().map { index, candidate in
            "\(index + 1). \(candidate.video.title)" + (candidate.video.author.map { " (\($0))" } ?? "")
        }.joined(separator: "\n")
        let session = LanguageModelSession(instructions: """
            You help someone choose what to watch from videos they saved for later. Pick the videos whose \
            titles best fit what they're in the mood for. Only choose from the numbered list. Write in \
            \(AppleIntelligence.outputLanguage).
            """)
        let response = try await session.respond(to: "In the mood for: \(mood)\n\nSaved videos:\n\(list)",
                                                 generating: MoodPicks.self, options: GenerationOptions(temperature: 0.2))
        var seen = Set<Int>()
        return response.content.picks.compactMap { pick in
            let index = pick.number - 1
            guard shortlist.indices.contains(index), seen.insert(index).inserted else { return nil }
            let reason = pick.reason.trimmingCharacters(in: .whitespacesAndNewlines)
            return Pick(video: shortlist[index].video, reason: reason.isEmpty || reason.count > 90 ? "Fits the mood" : reason, isWritten: true)
        }
    }
    #endif
}

/// The Pick for Me sheet: how long, (with Apple Intelligence) what mood, then three picks to play.
struct PickForMeView: View {
    /// A pick was chosen: the sheet closes and the caller plays it.
    var onPlay: (VideoSummary) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.watchProgress) private var progress
    @Query private var items: [PlaylistItem]
    @AppStorage("pickForMe.minutes") private var savedMinutes = 20
    @State private var minutes: Int? = 20
    @State private var mood = ""
    @State private var picks: [PickForMe.Pick]?
    @State private var working = false
    @State private var message: String?

    init(onPlay: @escaping (VideoSummary) -> Void) {
        self.onPlay = onPlay
        let profile = Profiles.currentId, later = Playlist.watchLaterId
        _items = Query(filter: #Predicate<PlaylistItem> { $0.playlistId == later && $0.profileId == profile })
    }

    private var canUseMood: Bool { AppleIntelligence.isReady }

    var body: some View {
        NavigationStack {
            Form {
                Section("How much time do you have?") {
                    Picker("Time", selection: $minutes) {
                        ForEach(PickForMe.budgets, id: \.self) { budget in
                            Text(PickForMe.budgetLabel(budget)).tag(budget)
                        }
                    }
                    #if os(tvOS)
                    .pickerStyle(.automatic)
                    #else
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    #endif
                }
                #if !os(tvOS)
                if canUseMood {
                    Section {
                        TextField("Mood", text: $mood, prompt: Text("Something funny, something to learn…"))
                            .labelsHidden()
                            .submitLabel(.go)
                            .onSubmit { Task { await pick() } }
                    } header: {
                        Label("In the Mood For", systemImage: "apple.intelligence")
                    } footer: {
                        Text("Optional. Apple Intelligence matches it to your saved videos, on this device.")
                    }
                }
                #endif
                Section {
                    Button {
                        Task { await pick() }
                    } label: {
                        HStack {
                            Label(picks == nil ? "Pick for Me" : "Pick Again", systemImage: "wand.and.stars")
                            Spacer()
                            if working { ProgressView() }
                        }
                    }
                    .disabled(working || items.isEmpty)
                }
                if let message {
                    Section { Text(message).foregroundStyle(.muted) }
                }
                if let picks, !picks.isEmpty {
                    Section("Picked for You") {
                        ForEach(picks) { pick in row(pick) }
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Pick for Me")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .animation(.smooth, value: picks)
            #if os(iOS)
            .sensoryFeedback(.success, trigger: picks) { _, new in new?.isEmpty == false }
            #endif
        }
        .onAppear { minutes = savedMinutes == 0 ? nil : savedMinutes }
        .onChange(of: minutes) { _, new in savedMinutes = new ?? 0 }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
    }

    private func row(_ pick: PickForMe.Pick) -> some View {
        Button {
            onPlay(pick.video)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VideoThumbnail(video: pick.video, cornerRadius: 10)
                    .frame(width: Self.thumbWidth)
                VStack(alignment: .leading, spacing: 4) {
                    Text(pick.video.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .foregroundStyle(.primary)
                    Label(pick.reason, systemImage: pick.isWritten ? "sparkles" : "clock")
                        .font(.caption).foregroundStyle(.muted).lineLimit(2)
                }
            }
        }
        #if !os(tvOS)
        .buttonStyle(.plain)
        #endif
        .accessibilityHint("Plays the video")
    }

    #if os(tvOS)
    private static let thumbWidth: CGFloat = 240
    #else
    private static let thumbWidth: CGFloat = 120
    #endif

    private func pick() async {
        working = true
        message = nil
        defer { working = false }
        let taste = await LibraryMaintenance.background().taste(profile: Profiles.currentId)
        let candidates = items.map { PickForMe.Candidate(video: $0.summary, length: $0.lengthSeconds, addedAt: $0.addedAt) }
        var ranked = PickForMe.ranked(candidates, minutes: minutes, taste: taste, progress: progress)
        // A second press offers different ones.
        if let previous = picks { ranked.removeAll { candidate in previous.contains { $0.video.id == candidate.video.id } } }
        guard !ranked.isEmpty else {
            picks = []
            message = minutes == nil ? "Nothing left to pick from Watch Later." : "Nothing in Watch Later fits in \(PickForMe.budgetLabel(minutes)). Try a longer time."
            return
        }
        let mood = mood.trimmingCharacters(in: .whitespacesAndNewlines)
        #if !os(tvOS)
        if canUseMood, !mood.isEmpty {
            do {
                let chosen = try await PickForMe.picks(from: ranked, mood: mood)
                if !chosen.isEmpty { picks = chosen; return }
            } catch {
                message = AppleIntelligence.message(for: error)
            }
        }
        #endif
        picks = PickForMe.picks(from: ranked, taste: taste)
    }
}
