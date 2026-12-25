#if os(tvOS)
import SwiftUI

/// The tabs of the player's panel (swipe down while watching): what's next, the chapters, and the comments.
@MainActor
enum TVPlayerPanel {
    static let height = TVCommentsShelf.playerPanelHeight

    static func tabs(for session: PlaybackSession) -> [UIViewController] {
        var tabs = [tab("Up Next", TVNextShelf(session: session))]
        if !session.chapters.isEmpty { tabs.append(tab("Chapters", TVChapterShelf(session: session))) }
        if session.details.isLive != true { tabs.append(tab("Comments", TVCommentsShelf(videoId: session.details.id, showsHeader: false, inPlayer: true))) }
        return tabs
    }

    private static func tab(_ title: String, _ shelf: some View) -> UIViewController {
        let host = TVInfoPanelHost(rootView: shelf)
        host.title = title
        // One height for all of them: the panel is as tall as its tallest tab, and a taller one lifted the whole panel
        // (Info too) up the screen.
        host.preferredContentSize = CGSize(width: 1920, height: height)
        host.view.backgroundColor = .clear
        return host
    }
}

/// A picture and a few words under it, in the player's panel.
private struct TVPanelCard<Picture: View>: View {
    let title: String
    let detail: String
    var isCurrent = false
    let choose: () -> Void
    @ViewBuilder let picture: Picture
    @FocusState private var isFocused: Bool
    static var width: CGFloat { 320 }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Button(action: choose) { picture.frame(width: Self.width, height: Self.width * 9 / 16) }
                .buttonStyle(.card)
                .focused($isFocused)
                .accessibilityLabel("\(title), \(detail)")
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
            VStack(alignment: .leading, spacing: 2) {
                TVCardTitle(text: title, isFocused: isFocused, font: .caption.weight(.semibold))
                Text(detail).font(.caption2.monospacedDigit()).foregroundStyle(isCurrent ? AnyShapeStyle(.white) : AnyShapeStyle(.muted)).lineLimit(1)
            }
            .accessibilityHidden(true)
        }
        .frame(width: Self.width, alignment: .leading)
        .dynamicTypeSize(...DynamicTypeSize.large)
    }
}

private struct TVPanelShelf<Cards: View>: View {
    @ViewBuilder let cards: Cards
    var body: some View {
        ScrollView(.horizontal) { LazyHStack(alignment: .top, spacing: 36) { cards }.padding(.vertical, 30) }
            .scrollIndicators(.hidden)
            .shelfScrolling()
            .foregroundStyle(.white)
            .environment(\.colorScheme, .dark)
    }
}

private struct TVNextShelf: View {
    let session: PlaybackSession

    var body: some View {
        if session.nextVideos.isEmpty {
            Text("Nothing up next yet.").font(.body).foregroundStyle(.muted).frame(maxWidth: .infinity, minHeight: 200)
        } else {
            TVPanelShelf {
                ForEach(session.nextVideos) { video in
                    TVPanelCard(title: video.displayTitle, detail: [video.author, video.duration].compactMap { $0 }.joined(separator: " · ")) {
                        session.playFromPanel(video)
                    } picture: {
                        VideoThumbnail(video: video, showsDuration: false, maxPixels: 640)
                    }
                }
            }
        }
    }
}

private struct TVChapterShelf: View {
    let session: PlaybackSession
    @FocusState private var focused: Double?

    var body: some View {
        let current = session.currentChapter
        ScrollViewReader { proxy in
            TVPanelShelf {
                ForEach(session.chapters) { chapter in
                    TVPanelCard(title: chapter.title, detail: chapter == current ? "\(formatDuration(Int(chapter.start))) · Now" : formatDuration(Int(chapter.start)),
                                isCurrent: chapter == current) {
                        session.jumpFromPanel(to: chapter)
                    } picture: {
                        RemoteImage(url: chapter.thumbnail.flatMap(URL.init(string:)) ?? URL(string: thumbnailURL(for: session.details.id)), maxPixels: 640) { Rectangle().fill(.quaternary) }
                            .scaledToFill()
                            .frame(width: 320, height: 180)
                            .clipShape(.rect(cornerRadius: Layout.thumbnailRadius, style: .continuous))
                    }
                    .focused($focused, equals: chapter.start)
                    .id(chapter.start)
                }
            }
            .defaultFocus($focused, current?.start, priority: .userInitiated)
            .focusSection()
            .onAppear { if let current { proxy.scrollTo(current.start, anchor: .center) } }
        }
    }
}
#endif
