#if !os(tvOS)
import SwiftUI

/// What the panel beside the video shows.
enum WatchTab: String, CaseIterable, Identifiable {
    case next = "Up Next", chapters = "Chapters", comments = "Comments"
    var id: String { rawValue }
}

/// The names of the panel's lists.
struct WatchTabBar: View {
    let tabs: [WatchTab]
    @Binding var tab: WatchTab

    var body: some View {
        PillTabs(tabs.map { ($0, $0.rawValue) }, selection: $tab).accessibilityLabel("Beside the video")
    }
}

/// Whether what's next plays by itself, in the playlist being played or from Up Next: filled with the app's colour while it does.
struct AutoplayButton: View {
    private let queue = PlayQueue.shared

    var body: some View {
        let isOn = queue.playsOn
        Button { withAnimation(.press) { queue.toggleAutoplay() } } label: {
            HStack(spacing: 6) {
                Image(systemName: isOn ? "play.circle.fill" : "play.circle").contentTransition(.symbolEffect(.replace)).symbolEffect(.bounce, value: isOn)
                Text("Autoplay")
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.muted))
            .padding(.leading, 10).padding(.trailing, 13)
            .frame(minHeight: 36)
            .glassCapsule(tint: isOn ? Color.accentFill : nil)
            // (Drawn at 36, pressed anywhere in 44.)
            .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.plain)
        .fixedSize()
        .feels(.tick, trigger: isOn)
        .help(!isOn ? "Autoplay is off" : queue.list.map { "Autoplay is on: “\($0.name)” carries on when this video ends" } ?? "Autoplay is on: the next video plays when this one ends")
        .accessibilityLabel("Autoplay")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .accessibilityHint(queue.list.map { "Carries on with \($0.name) when this video ends" } ?? "Plays the next video when this one ends")
    }
}

extension View {
    /// In a bar, whose height is fixed: its words grow only as far as they fit, as in the system's own bars.
    func barTextSize() -> some View { dynamicTypeSize(...DynamicTypeSize.xxLarge) }

    /// And held down, with larger text, it's shown large in the middle of the screen.
    @ViewBuilder func largeOnHold(_ name: String) -> some View {
        #if os(iOS)
        accessibilityShowsLargeContentViewer { Text(name) }
        #else
        self
        #endif
    }
}

/// A few names, the one chosen marked by a shape that slides between them.
struct PillTabs<Value: Hashable>: View {
    let choices: [(value: Value, name: String)]
    @Binding var selection: Value
    @Namespace private var space

    init(_ choices: [(Value, String)], selection: Binding<Value>) {
        self.choices = choices
        _selection = selection
    }

    var body: some View {
        HStack(spacing: 0) {
            ForEach(choices, id: \.value) { value, name in
                let isChosen = selection == value
                Button { withAnimation(.click) { selection = value } } label: {
                    Text(name)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .foregroundStyle(isChosen ? AnyShapeStyle(.primary) : AnyShapeStyle(.muted))
                        .padding(.horizontal, choices.count > 3 ? 4 : 8)
                        .frame(maxWidth: .infinity, minHeight: Self.height - 6)
                        .background {
                            if isChosen { Capsule().fill(.primary.opacity(0.14)).matchedGeometryEffect(id: "chosen", in: space) }
                        }
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
                .largeOnHold(name)
            }
        }
        .barTextSize()
        .padding(3)
        .background(.fill.quaternary, in: .capsule)
        .feels(.tick, trigger: selection)
        .accessibilityElement(children: .contain)
    }

    #if os(macOS)
    private static var height: CGFloat { 38 }
    #else
    private static var height: CGFloat { 44 }
    #endif
}

/// Every chapter down the panel, the one playing marked and kept in sight.
struct ChapterRows: View {
    let session: PlaybackSession
    /// Scrolls to a chapter, by where it starts (where the list scrolls by itself).
    var show: ((Double) -> Void)?

    var body: some View {
        let current = session.currentChapter
        LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(session.chapters) { chapter in
                let isCurrent = chapter == current
                Button { session.jump(to: chapter) } label: {
                    HStack(spacing: 12) {
                        Color.clear
                            .frame(width: 104, height: 58)
                            .overlay {
                                if let url = chapter.thumbnail.flatMap(URL.init(string:)) {
                                    RemoteImage(url: url, maxPixels: 320) { Rectangle().fill(.quaternary) }
                                } else {
                                    Rectangle().fill(.quaternary).overlay { Image(systemName: "list.bullet").foregroundStyle(.tertiary) }
                                }
                            }
                            .clipShape(.rect(cornerRadius: Corner.picture, style: .continuous))
                        VStack(alignment: .leading, spacing: 3) {
                            Text(chapter.title)
                                .font(.callout.weight(isCurrent ? .semibold : .regular))
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            Text(formatDuration(Int(chapter.start)))
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(isCurrent ? AnyShapeStyle(.accentWords) : AnyShapeStyle(.muted))
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(6)
                    .background(.primary.opacity(isCurrent ? 0.08 : 0), in: .rect(cornerRadius: Corner.card, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
                .id(chapter.start)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
            }
        }
        .animation(.soft, value: current?.start)
        .onAppear { if let current { show?(current.start) } }
        .onChange(of: current?.start) { _, start in if let start { withAnimation(.soft) { show?(start) } } }
    }
}

/// What can be done with the video, in one row: Like, Watch Later, Share, and everything else under More.
struct WatchActions: View {
    let video: VideoSummary
    let details: VideoDetails?
    let watchURL: URL
    /// Across the page, each as wide as the next (iPhone).
    var fills = false
    @Environment(AppState.self) private var appState
    @AppStorage(PlaybackPreferences.showDislikesKey) private var showDislikes = true
    @State private var said: Bool?
    @State private var sizes: [Int: Int64] = [:]
    @State private var dislikes: Int?
    private let downloads = DownloadManager.shared
    private var height: CGFloat { fills ? 52 : 44 }
    private var place: ActionPlace { ActionPlace(fills: fills, height: height, isTight: isTight) }
    private var isShared: Bool { SharePlayModel.shared.isActive }
    /// Its download is in the row. (iPhone has no room for that beside SharePlay: it stays under More.)
    private var showsDownload: Bool { downloads.item(video.id) != nil && !(fills && isShared) }
    /// A sixth button in iPhone's row.
    private var isTight: Bool { showsDownload || isShared }
    /// Likes and dislikes, side by side however wide the row is.
    private var counted: ActionPlace { ActionPlace(fills: fills, height: height, isNumber: true, isTight: isTight) }

    var body: some View {
        HStack(spacing: 0) {
            LikeButton(video: video, style: .symbol).modifier(counted)
            // (There from the start, with its number once that's known.)
            if showDislikes {
                HStack(spacing: 6) {
                    Image(systemName: "hand.thumbsdown")
                    if let dislikes { Text(compactCount(dislikes)).font(.subheadline.weight(.semibold).monospacedDigit()) }
                }
                .foregroundStyle(.muted)
                .padding(.horizontal, fills ? ActionPlace.beside(isTight) : 0)
                .modifier(counted)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(dislikes.map { compactCount($0, of: "dislike") } ?? "")
                .accessibilityHidden(dislikes == nil)
                .help("Dislikes, estimated by Return YouTube Dislike")
                .transition(.opacity)
            }
            WatchLaterButton(video: video).modifier(place)
                .help("Save to Watch Later, or take it out again")
            // (Its ring while it downloads, and its tick after. Before that it's under More.)
            if showsDownload {
                DownloadButton(video: video, details: details, known: sizes).menuStyle(.button).modifier(place)
                    .transition(.scale.combined(with: .opacity))
            }
            // (Watching together: there to see, and to leave. Otherwise it's under More.)
            if isShared {
                SharePlayButton(video: video).menuStyle(.button).menuIndicator(.hidden).foregroundStyle(.green).modifier(place)
                    .transition(.scale.combined(with: .opacity))
            }
            // (Its box is the heavy part, and hangs low under the arrow: lifted, it's level with the others.)
            ShareLink(item: watchURL) { Label { Text("Share") } icon: { Image(systemName: "square.and.arrow.up").offset(y: fills ? -2 : -1.5) } }
                .simultaneousGesture(TapGesture().onEnded { TasteSignals.note(.shared, videoId: video.id, text: video.title) })
                .modifier(place)
                .help("Share")
            Menu { more } label: { Label("More", systemImage: "ellipsis").modifier(place) }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .help("Playlists, downloads, SharePlay and more")
        }
        .barTextSize()
        .padding(.horizontal, 4)
        // (The first is as far from the row's round end as the last.)
        .padding(.leading, fills ? 6 : 0)
        .frame(height: height)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Video actions")
        .animation(.pop, value: showsDownload)
        .animation(.press, value: dislikes)
        .task(id: "\(video.id)|\(appState.notice ?? "")") { said = TasteFeedback.said(video.id) }
        .task(id: "\(video.id)|\(showDislikes)") {
            dislikes = nil
            guard showDislikes else { return }
            let found = await ReturnYouTubeDislike.votes(for: video.id)?.dislikes
            if !Task.isCancelled { dislikes = found }
        }
        // How big each quality would be, once the video has loaded.
        .task(id: details?.id) {
            sizes = [:]
            if let details { sizes = await DownloadManager.estimatedSizes(for: details) }
        }
    }

    @ViewBuilder private var more: some View {
        SaveMenuItems(video: video)
        Divider()
        if !showsDownload { DownloadButton(video: video, details: details, known: sizes) }
        if !isShared { SharePlayButton(video: video) }
        if TasteProfile.isEnabled {
            Divider()
            taste(more: true)
            taste(more: false)
        }
    }

    private func taste(more: Bool) -> some View {
        Toggle(more ? "More Like This" : "Less Like This", systemImage: more ? "plus.circle" : "minus.circle",
               isOn: Binding(get: { said == more }, set: { _ in said = TasteFeedback.toggle(more: more, video, was: said, appState: appState) }))
            .toggleStyle(.automatic)
    }
}

/// One symbol's place in the row of actions.
private struct ActionPlace: ViewModifier {
    let fills: Bool
    let height: CGFloat
    /// Likes or dislikes, with its count beside its symbol: as wide as that, where the others share out the rest of the row.
    var isNumber = false
    /// With one more button than usual.
    var isTight = false
    private var least: CGFloat { isTight && fills && !isNumber ? 40 : 44 }
    private var most: CGFloat? { fills && !isNumber ? .infinity : nil }

    /// The room at each side of a count.
    static func beside(_ isTight: Bool) -> CGFloat { isTight ? 6 : 9 }

    func body(content: Content) -> some View {
        content
            .labelStyle(.iconOnly)
            .buttonStyle(ActionPress(height: height, pad: fills ? isNumber ? Self.beside(isTight) : 0 : 10, least: least, most: most))
            .font(.system(size: fills ? 20 : 17, weight: .medium))
            .frame(minWidth: least, maxWidth: most, minHeight: height)
            // (A count is never squeezed for the others' sake.)
            .fixedSize(horizontal: isNumber, vertical: false)
            .contentShape(Rectangle())
    }
}

/// (The whole place takes the press, not only the symbol.)
private struct ActionPress: ButtonStyle {
    let height: CGFloat
    /// (Room beside a count, which is wider than a symbol.)
    var pad: CGFloat = 0
    var least: CGFloat = 44
    var most: CGFloat?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, pad)
            .frame(minWidth: least, maxWidth: most, minHeight: height)
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed ? 0.86 : 1)
            .animation(.pop, value: configuration.isPressed)
    }
}

/// What the video is about: two quiet lines with More at their end, and the rest when it's asked for.
struct QuietDescription: View {
    /// "1,234,567 views · Dec 1, 2026", over the whole of it.
    let stats: String
    let text: String?
    @State private var expanded = false
    @Environment(\.seekInVideo) private var seek
    private static let short = 190

    var body: some View {
        if let text = text.map(RichText.tidied), !text.isEmpty {
            let line = text.replacingOccurrences(of: #"\s*\n\s*"#, with: " ", options: .regularExpression)
            Group {
                if expanded {
                    VStack(alignment: .leading, spacing: 8) {
                        if !stats.isEmpty { Text(stats).fontWeight(.semibold) }
                        let tags = RichText.hashtags(in: text)
                        if !tags.isEmpty { HashtagRow(tags: tags) }
                        Text(RichText.attributed(text, timestamps: seek != nil)).lineSpacing(3).selectableText()
                        Button { withAnimation(.soft) { expanded = false } } label: { Text("Less").fontWeight(.semibold).contentShape(Rectangle().inset(by: -12)) }
                            .buttonStyle(.plain)
                    }
                } else if line.count > Self.short || text.contains("\n") || !RichText.hashtags(in: text).isEmpty {
                    Button { withAnimation(.soft) { expanded = true } } label: {
                        Text("\(Self.cut(line))  \(Text("More").fontWeight(.semibold).foregroundStyle(.primary))")
                            .lineSpacing(3)
                            .foregroundStyle(.muted)
                            .multilineTextAlignment(.leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows the whole description")
                } else {
                    // (All of it shows, so there's no More for the views and the date to be under.)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(RichText.attributed(line, timestamps: seek != nil)).lineSpacing(3).foregroundStyle(.muted).selectableText()
                        if !stats.isEmpty { Text(stats).font(.footnote).foregroundStyle(.muted) }
                    }
                }
            }
            .font(.callout)
            .richTextLinks()
            .frame(maxWidth: 700, alignment: .leading)
            .collapsesInPlace(isOpen: expanded)
        } else if !stats.isEmpty {
            Text(stats).font(.footnote).foregroundStyle(.muted)
        }
    }

    /// Two lines' worth, ending at a word.
    private static func cut(_ line: String) -> String {
        guard line.count > short else { return line }
        let part = line.prefix(short)
        return (part.lastIndex(of: " ").map { String(part[..<$0]) } ?? String(part)).trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)) + "…"
    }
}
#endif
