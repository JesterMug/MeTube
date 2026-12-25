import SwiftUI

/// Why a video was picked: the video, its reasons, and more or less like it.
struct WhyThis: Identifiable {
    let video: VideoSummary
    let reasons: [Reason]
    var id: String { video.id }

    struct Reason: Codable, Sendable, Hashable, Identifiable {
        let symbol: String
        let text: String
        var id: String { text }
    }

    /// Why it was picked, then what else says so; each thing once.
    init(video: VideoSummary, note: String, others: [String]) {
        self.video = video
        var told = Set<String>()
        reasons = ([note] + others).compactMap { text in
            guard told.insert(Self.subject(of: text, author: video.author)).inserted else { return nil }
            let tidy = text.prefix(1).uppercased() + text.dropFirst()
            return Reason(symbol: Self.symbol(for: text), text: tidy)
        }
    }

    /// What a reason is about: "Because you watch X" and "You watch X" are one.
    static func subject(of text: String, author: String?) -> String {
        let lowered = text.lowercased()
        if let author, !author.isEmpty, lowered.contains(author.lowercased()) || lowered.contains(WatchKind.artistName(fromChannel: author).lowercased()) { return "channel" }
        for start in ["you've been watching more about ", "you watch videos about ", "more "] where lowered.hasPrefix(start) {
            return String(lowered.dropFirst(start.count)).replacingOccurrences(of: ", beyond your channels", with: "")
        }
        return lowered
    }

    private static func symbol(for text: String) -> String {
        let text = text.lowercased()
        if text.contains("saved in") { return "clock" }
        if text.contains("missed") { return "clock.arrow.circlepath" }
        if text.contains("like ") && text.hasPrefix("because") { return "hand.thumbsup" }
        if text.contains("been watching more") { return "chart.line.uptrend.xyaxis" }
        if text.contains("listen") { return "music.note" }
        if text.contains("beyond your channels") || text.contains("don't follow") { return "safari" }
        if text.contains("new from") || text.contains("your channels") { return "sparkles" }
        if text.contains("about") || text.hasPrefix("more ") { return "text.magnifyingglass" }
        if text.contains("kind of video") { return "film.stack" }
        return "play.rectangle"
    }
}

struct WhyThisSheet: View {
    let why: WhyThis
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var said: Bool?
    #if os(iOS)
    @State private var height: CGFloat = 420
    #endif

    var body: some View {
        #if os(iOS)
        // (At the largest text sizes it's taller than the screen.)
        ScrollView { content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 } }
            .scrollBounceBehavior(.basedOnSize)
            .task { said = TasteFeedback.said(why.video.id) }
            // As tall as what it says.
            .presentationDetents([.height(height)])
            .presentationDragIndicator(.visible)
        #else
        content
            .task { said = TasteFeedback.said(why.video.id) }
            #if os(macOS)
            .frame(width: 400)
            #endif
        #endif
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: Self.spacing) {
            HStack {
                Text("Why This?").font(Self.titleFont).accessibilityAddTraits(.isHeader)
                Spacer()
                #if !os(tvOS)
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .keyboardShortcut(.cancelAction)
                #endif
            }
            HStack(spacing: 14) {
                VideoThumbnail(video: why.video, cornerRadius: Corner.picture, showsDuration: false, maxPixels: 400).frame(width: Self.picture)
                VStack(alignment: .leading, spacing: 3) {
                    Text(why.video.displayTitle).font(.headline).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if let author = why.video.author { Text(author).font(.subheadline).foregroundStyle(.muted).lineLimit(1) }
                }
            }
            .accessibilityElement(children: .combine)
            VStack(alignment: .leading, spacing: Self.spacing * 0.7) {
                ForEach(why.reasons) { reason in
                    Label {
                        Text(reason.text).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: reason.symbol).foregroundStyle(Color.metubeRed).frame(width: 26)
                    }
                }
            }
            if TasteProfile.isEnabled {
                // Side by side where both fit whole, else one above the other: never one shrunk beside the other.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) {
                        button(more: true)
                        button(more: false)
                    }
                    VStack(spacing: 10) {
                        button(more: true)
                        button(more: false)
                    }
                }
                .controlSize(.large)
            }
        }
        .padding(Self.padding)
        .frame(maxWidth: Self.width, alignment: .leading)
    }

    private func button(more: Bool) -> some View {
        Button {
            TasteFeedback.say(more: more, why.video, appState: appState)
            dismiss()
        } label: {
            Label(more ? "More Like This" : "Less Like This", systemImage: (more ? "plus.circle" : "minus.circle") + (said == more ? ".fill" : ""))
                .noSquish()
                .frame(maxWidth: .infinity)
        }
        .actionButtonStyle()
    }

    #if os(tvOS)
    private static let spacing: CGFloat = 36, picture: CGFloat = 280, padding: CGFloat = 70
    private static let width: CGFloat? = 1000
    private static let titleFont = Font.title2.weight(.bold)
    #else
    private static let spacing: CGFloat = 20, picture: CGFloat = 124, padding: CGFloat = 22
    private static let width: CGFloat? = nil
    private static let titleFont = Font.title2.weight(.bold)
    #endif
}
