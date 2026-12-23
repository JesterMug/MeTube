import SwiftUI

/// Why the Recap gave the personality it did, opened from the personality card, in the Recap's own
/// look: the card's colours, big figures, and a panel for each thing worth knowing. From the top: the
/// title, the traits behind it (each with its figure, something that goes with it, and how far past
/// the mark it went), the period in numbers, what was watched, the other traits that applied, and
/// the ones that nearly did.
///
/// Everything shown was already worked out for the Recap; nothing new is read or computed, and the
/// background is still (the story's drifts; a page being read doesn't need to).
struct RecapPersonalityDetails: View {
    let recap: Recap
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    /// The personality card's colours.
    private static let theme = RecapTheme(1, 0.75, 0.2, 0.95, 0.35, 0.3, 0.4, 0.1, 0.35)
    private var scale: CGFloat { RecapMetrics.scale }

    /// The traits in the title (one or two), the others past their mark, and the near misses.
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
        ZStack(alignment: .topTrailing) {
            RecapBackground(theme: Self.theme, animated: false)
                .ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 34 * scale) {
                    hero
                        #if os(tvOS)
                        // Where the remote starts, so the page opens at its top.
                        .focusable()
                        #endif
                        .rise(0, appeared)
                    section("Behind the title", order: 1) {
                        ForEach(named, id: \.self) { TraitPanel(trait: $0, recap: recap, prominent: true) }
                    }
                    section(recap.period.isYear ? "Your year in numbers" : "Your month in numbers", order: 2) {
                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 12 * scale), GridItem(.flexible(), spacing: 12 * scale)], spacing: 12 * scale) {
                            ForEach(RecapLines.figures(in: recap), id: \.label) { FigureTile(value: $0.value, label: $0.label) }
                        }
                    }
                    section("What you watched", order: 3) { watched }
                    if !others.isEmpty {
                        section("Also you", order: 4) {
                            ForEach(others, id: \.self) { TraitPanel(trait: $0, recap: recap, prominent: false) }
                        }
                    }
                    if !nearly.isEmpty {
                        section("Nearly", order: 5) {
                            ForEach(nearly, id: \.self) { TraitPanel(trait: $0, recap: recap, prominent: false) }
                        }
                    }
                }
                .frame(maxWidth: RecapMetrics.columnWidth, alignment: .leading)
                .padding(.horizontal, RecapMetrics.sidePadding)
                .padding(.top, 72 * scale)
                .padding(.bottom, 48 * scale)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            #if !os(tvOS)
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: 38, height: 38)
                    .background(.white.opacity(0.2), in: .circle)
                    .contentShape(Rectangle().inset(by: -3))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close")
            .padding(.top, 18)
            .padding(.trailing, 20)
            #endif
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        #if os(tvOS)
        .onExitCommand { dismiss() }
        #endif
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .smooth(duration: 0.6)) { appeared = true }
        }
        #if os(iOS)
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        // A page, not a small form: on iPad it's read like the cards behind it.
        .presentationSizing(.page)
        #elseif os(macOS)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 640, idealHeight: 760)
        #endif
    }

    // MARK: Pieces

    private var hero: some View {
        VStack(alignment: .leading, spacing: 18 * scale) {
            ZStack {
                Circle().fill(.white.opacity(0.1)).frame(width: 150 * scale, height: 150 * scale)
                Circle().fill(.white.opacity(0.16)).frame(width: 112 * scale, height: 112 * scale)
                Image(systemName: recap.personality.symbol)
                    .font(.system(size: 50 * scale, weight: .bold))
                    .symbolRenderingMode(.hierarchical)
            }
            .accessibilityHidden(true)
            Text("Why you're".uppercased())
                .font(RecapMetrics.font(13, .bold))
                .tracking(1.6)
                .opacity(0.78)
            Text(recap.personalityTitle)
                .font(RecapMetrics.font(38, .black))
                .minimumScaleFactor(0.6)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(summary)
                .font(RecapMetrics.font(18, .semibold))
                .opacity(0.9)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func section<Content: View>(_ title: String, order: Int, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14 * scale) {
            Text(title.uppercased())
                .font(RecapMetrics.font(13, .bold))
                .tracking(1.6)
                .opacity(0.78)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .rise(order, appeared)
    }

    @ViewBuilder private var watched: some View {
        let music = recap.music.flatMap { $0.share >= 0.03 ? $0 : nil }
        let podcasts = recap.podcasts.flatMap { $0.share >= 0.03 ? $0 : nil }
        if subjects.isEmpty && music == nil && podcasts == nil {
            Text("The subjects of your videos are still being looked up. They fill in as you use KoTube, and your title follows.")
                .font(RecapMetrics.font(16))
                .opacity(0.9)
                .recapPanel()
        } else {
            VStack(alignment: .leading, spacing: 16 * scale) {
                ForEach(subjects, id: \.name) { ShareBar(name: $0.name, share: $0.share) }
                if let music { ShareBar(name: "Music", share: music.share, note: music.topArtists.first.map { "mostly \($0.name)" }) }
                if let podcasts { ShareBar(name: "Podcasts", share: podcasts.share, note: podcasts.topShows.first.map { "mostly \($0.name)" }) }
                if subjects.isEmpty {
                    Text("Subjects for the rest are still being looked up.")
                        .font(RecapMetrics.font(13))
                        .opacity(0.7)
                } else {
                    Text("Videos by YouTube's own category. Music and podcasts as a share of everything.")
                        .font(RecapMetrics.font(13))
                        .opacity(0.7)
                }
            }
            .recapPanel()
        }
    }

    /// One line on how the title is put together.
    private var summary: String {
        if recap.personality == .regular { return "Nothing stood far out \(recap.periodPhrase): a steady mix." }
        guard let second = recap.runnerUp else { return "Your strongest trait \(recap.periodPhrase)." }
        return recap.personality.isAboutContent != second.isAboutContent
            ? "What you watch, described by how you watch it."
            : "Your two strongest traits \(recap.periodPhrase), put together."
    }
}

/// A trait: its figure, what it is, the sentence behind it, something that goes with it, and a bar
/// against its mark.
private struct TraitPanel: View {
    let trait: RecapPersonality
    let recap: Recap
    /// The traits in the title are shown large; the rest more quietly.
    let prominent: Bool

    var body: some View {
        let score = recap.traits?.score(trait) ?? 0
        let figure = RecapLines.figure(for: trait, in: recap)
        VStack(alignment: .leading, spacing: 12 * RecapMetrics.scale) {
            HStack(alignment: .center, spacing: 12 * RecapMetrics.scale) {
                Image(systemName: trait.symbol)
                    .font(.system(size: (prominent ? 20 : 17) * RecapMetrics.scale, weight: .bold))
                    .frame(width: (prominent ? 44 : 38) * RecapMetrics.scale, height: (prominent ? 44 : 38) * RecapMetrics.scale)
                    .background(.white.opacity(0.18), in: .circle)
                    .accessibilityHidden(true)
                Text(trait.noun)
                    .font(RecapMetrics.font(prominent ? 22 : 19, .bold))
                Spacer(minLength: 8)
                if !prominent, let figure {
                    Text(figure.value)
                        .font(RecapMetrics.font(22, .black, rounded: true))
                }
            }
            if prominent, let figure {
                HStack(alignment: .firstTextBaseline, spacing: 8 * RecapMetrics.scale) {
                    Text(figure.value)
                        .font(RecapMetrics.font(52, .black, rounded: true))
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                    Text(figure.label)
                        .font(RecapMetrics.font(17, .semibold))
                        .opacity(0.85)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Text(RecapLines.evidence(for: trait, in: recap))
                .font(RecapMetrics.font(prominent ? 17 : 15, prominent ? .semibold : .regular))
                .opacity(prominent ? 1 : 0.9)
                .fixedSize(horizontal: false, vertical: true)
            if prominent, let context = RecapLines.context(for: trait, in: recap) {
                Text(context)
                    .font(RecapMetrics.font(15))
                    .opacity(0.82)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if trait != .regular {
                MarkBar(score: score)
                Text(Self.standing(score))
                    .font(RecapMetrics.font(13, .semibold))
                    .opacity(0.75)
            }
        }
        .recapPanel()
        .accessibilityElement(children: .combine)
    }

    /// "1.8× what it takes", or how close a near miss came.
    private static func standing(_ score: Double) -> String {
        if score >= 1.05 { return "\(score.formatted(.number.precision(.fractionLength(1))))× what it takes" }
        if score >= 1 { return "Just past the mark" }
        return "\(RecapFormat.percent(score)) of the way there"
    }
}

/// A bar that fills as a trait's measure grows, with a tick at the mark where it starts to count
/// (halfway along; twice the mark fills the bar).
private struct MarkBar: View {
    let score: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule().fill(.white.opacity(score >= 1 ? 1 : 0.6))
                    .frame(width: max(geometry.size.height, geometry.size.width * min(max(score, 0), 2) / 2))
                // The mark: taller than the bar, and dark where the bar has filled past it.
                Capsule().fill(score >= 1 ? Color.black.opacity(0.55) : Color.white)
                    .frame(width: 3, height: geometry.size.height + 8)
                    .offset(x: geometry.size.width / 2 - 1.5)
            }
        }
        .frame(height: 8 * RecapMetrics.scale)
        .padding(.vertical, 4)
        .accessibilityHidden(true)
    }
}

/// One of the period's figures: the number large, what it is beneath.
private struct FigureTile: View {
    let value: String
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4 * RecapMetrics.scale) {
            Text(value)
                .font(RecapMetrics.font(30, .black, rounded: true))
                .minimumScaleFactor(0.5)
                .lineLimit(1)
            Text(label)
                .font(RecapMetrics.font(14, .semibold))
                .opacity(0.82)
                .lineLimit(2, reservesSpace: true)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .recapPanel(padding: 16)
        .accessibilityElement(children: .combine)
    }
}

/// A subject and its share of the watching.
private struct ShareBar: View {
    let name: String
    let share: Double
    var note: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 7 * RecapMetrics.scale) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(RecapMetrics.font(17, .bold))
                if let note {
                    Text(note).font(RecapMetrics.font(14)).opacity(0.75).lineLimit(1)
                }
                Spacer(minLength: 8)
                Text(RecapFormat.percent(share)).font(RecapMetrics.font(17, .black, rounded: true))
            }
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.2))
                    Capsule().fill(.white).frame(width: max(geometry.size.height, geometry.size.width * min(max(share, 0), 1)))
                }
            }
            .frame(height: 8 * RecapMetrics.scale)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

private extension View {
    /// A panel on the gradient: a soft white wash with generous corners, as on the Recap's cards.
    func recapPanel(padding: CGFloat = 20) -> some View {
        self.padding(padding * RecapMetrics.scale)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.14), in: .rect(cornerRadius: 26 * RecapMetrics.scale, style: .continuous))
            #if os(tvOS)
            // Something for the remote to land on, so the page scrolls.
            .focusable()
            #endif
    }

    /// Fades and rises into place, each section a beat after the one above.
    func rise(_ order: Int, _ appeared: Bool) -> some View {
        opacity(appeared ? 1 : 0)
            .offset(y: appeared ? 0 : 18)
            .animation(.smooth(duration: 0.55).delay(0.07 * Double(order)), value: appeared)
    }
}
