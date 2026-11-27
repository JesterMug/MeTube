import SwiftUI

/// Why the Recap gave the personality it did, opened from the personality card: what was watched,
/// the habits behind the title with the figure for each, the ones that also applied, and the ones
/// that nearly did. Everything shown is already worked out for the Recap; nothing new is computed.
struct RecapPersonalityDetails: View {
    let recap: Recap
    @Environment(\.dismiss) private var dismiss

    /// The traits in the title (one or two), the others past their threshold, and the near misses.
    private var named: [RecapPersonality] { [recap.personality] + (recap.runnerUp.map { [$0] } ?? []) }
    private var others: [RecapPersonality] {
        guard let traits = recap.traits else { return [] }
        return traits.ranked().filter { !named.contains($0) && $0 != .regular }
    }
    private var nearly: [RecapPersonality] {
        guard let traits = recap.traits else { return [] }
        return RecapPersonality.allCases
            .filter { $0 != .regular && !named.contains($0) }
            .map { ($0, traits.score($0)) }
            .filter { $0.1 >= 0.6 && $0.1 < 1 }
            .sorted { ($0.1, $1.0.rawValue) > ($1.1, $0.0.rawValue) }
            .prefix(3).map(\.0)
    }
    /// Subjects with a share worth showing, biggest first.
    private var subjects: [(name: String, share: Double)] {
        recap.categories.filter { $0.value >= 0.03 }.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(6).map { ($0.key, $0.value) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 10) {
                        Image(systemName: recap.personality.symbol)
                            .font(.system(size: 44, weight: .bold))
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(.tint)
                            .accessibilityHidden(true)
                        Text(recap.personalityTitle)
                            .font(.title2.weight(.bold))
                            .multilineTextAlignment(.center)
                        Text(summary)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .accessibilityElement(children: .combine)
                }

                Section {
                    ForEach(named, id: \.self) { TraitRow(trait: $0, recap: recap) }
                } header: {
                    Text("Behind the Title")
                } footer: {
                    Text("Each bar shows how far past its mark you went. The mark is where a habit becomes a trait.")
                }

                if !subjects.isEmpty || recap.music != nil || recap.podcasts != nil {
                    Section {
                        ForEach(subjects, id: \.name) { subject in
                            ShareRow(name: subject.name, share: subject.share)
                        }
                        if let music = recap.music, music.share >= 0.03 {
                            LabeledContent("Music", value: "\(RecapFormat.percent(music.share)) of everything played")
                        }
                        if let podcasts = recap.podcasts, podcasts.share >= 0.03 {
                            LabeledContent("Podcasts", value: "\(RecapFormat.percent(podcasts.share)) of your time")
                        }
                    } header: {
                        Text("What You Watched")
                    } footer: {
                        if !subjects.isEmpty { Text("By YouTube's own category for each video, music and podcasts aside.") }
                    }
                } else {
                    Section("What You Watched") {
                        Text("The subjects of your videos are still being looked up. They fill in as you use KoTube, and your title follows.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }

                if !others.isEmpty {
                    Section("Also You") {
                        ForEach(others, id: \.self) { TraitRow(trait: $0, recap: recap) }
                    }
                }

                if !nearly.isEmpty {
                    Section {
                        ForEach(nearly, id: \.self) { TraitRow(trait: $0, recap: recap) }
                    } header: {
                        Text("Nearly")
                    } footer: {
                        Text("Not quite past the mark \(recap.periodPhrase).")
                    }
                }
            }
            .navigationTitle("Your Personality")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        // KoTube's own colour: the story behind it paints everything white.
        .tint(Color.metubeRed)
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 560)
        #endif
    }

    /// One line on how the title is put together.
    private var summary: String {
        if recap.personality == .regular { return "Nothing stood far out \(recap.periodPhrase): a steady mix." }
        guard let second = recap.runnerUp else { return "Your strongest trait \(recap.periodPhrase)." }
        return recap.personality.isAboutContent != second.isAboutContent
            ? "What you watch, described by how you watch it."
            : "Your two strongest traits \(recap.periodPhrase)."
    }
}

/// A trait: what it is, the figure behind it, and how far past (or short of) its mark that is.
private struct TraitRow: View {
    let trait: RecapPersonality
    let recap: Recap

    var body: some View {
        let score = recap.traits?.score(trait) ?? 0
        VStack(alignment: .leading, spacing: 8) {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text(trait.noun).font(.headline)
                    Text(RecapLines.evidence(for: trait, in: recap))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: trait.symbol).foregroundStyle(.tint)
            }
            if trait != .regular { MarkBar(score: score) }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityValue(score >= 1 ? "Past the mark" : "Short of the mark")
    }
}

/// A bar that fills as a trait's measure grows, with a tick at the mark where it starts to count
/// (halfway along; twice the mark fills the bar).
private struct MarkBar: View {
    let score: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(score >= 1 ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    .frame(width: geometry.size.width * min(max(score, 0), 2) / 2)
                // The mark: taller than the bar and in the page's own colour, so it reads on the
                // filled part and the empty part alike.
                Capsule().fill(.primary)
                    .frame(width: 3, height: geometry.size.height + 10)
                    .offset(x: geometry.size.width / 2 - 1.5)
            }
        }
        .frame(height: 6)
        .padding(.vertical, 6)
        .accessibilityHidden(true)
    }
}

/// A subject and its share of the watching.
private struct ShareRow: View {
    let name: String
    let share: Double

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent(name, value: RecapFormat.percent(share))
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(.tint).frame(width: geometry.size.width * min(max(share, 0), 1))
                }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
        }
        .padding(.vertical, 2)
    }
}
