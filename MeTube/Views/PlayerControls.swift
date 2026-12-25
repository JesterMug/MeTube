import SwiftData
import SwiftUI

#if !os(tvOS)
/// "Skipped Sponsor · Undo", floating over the bottom of the player for a few seconds.
/// It's a control over the video, so it uses glass (HIG: Liquid Glass belongs to the control layer).
struct SkipNotice: View {
    let session: PlaybackSession

    var body: some View {
        if session.lastSkip == nil, let from = session.jumpedFrom {
            // A scrub that went far: one tap puts it back.
            Button { session.undoJump() } label: {
                Label("Back to \(formatDuration(Int(from)))", systemImage: "arrow.uturn.backward")
                    .font(.callout.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .glassEffect(.overPicture.interactive(), in: .capsule)
            .padding(14)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        } else if let skip = session.lastSkip {
            HStack(spacing: 10) {
                Image(systemName: "forward.end.fill").foregroundStyle(.muted)
                Text("Skipped \(skip.category.label)").font(.callout.weight(.semibold))
                Button { session.undoSkip() } label: {
                    Text("Undo").frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .font(.callout.weight(.semibold))
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .glassEffect(.overPicture, in: .capsule)
            .padding(14)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: "Undo") { session.undoSkip() }
        }
    }
}

/// "More like this?" in a corner of the picture for the video's last ten seconds.
struct TastePrompt: View {
    let session: PlaybackSession
    var compact = false
    @Environment(AppState.self) private var appState

    var body: some View {
        if session.asksTaste, session.lastSkip == nil, session.jumpedFrom == nil {
            HStack(spacing: compact ? 2 : 6) {
                Text("More like this?").font((compact ? Font.footnote : .callout).weight(.semibold)).padding(.leading, 4)
                button("plus.circle", "More Like This") { answer(true) }
                button("minus.circle", "Less Like This") { answer(false) }
                button("xmark", "Close") { session.answerTaste(more: nil) }
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .frame(minHeight: compact ? 38 : 44)
            .glassEffect(.overPicture, in: .capsule)
            .padding(compact ? 10 : 14)
            .transition(.move(edge: .leading).combined(with: .opacity))
            .accessibilityElement(children: .contain)
        }
    }

    private func answer(_ more: Bool) {
        session.answerTaste(more: more)
        appState.announce(more ? "You'll See More Like This" : "You'll See Less Like This")
    }

    private func button(_ symbol: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                // (The cross a little smaller than the circles, not half their size: the row reads evenly.)
                .font(.system(size: symbol == "xmark" ? 14 : 17, weight: .semibold))
                .frame(width: compact ? 34 : 38, height: compact ? 38 : 44)
                .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        #if os(macOS)
        .help(label)
        #endif
    }
}

/// Chapters as a scrolling row of cards under the player; the playing chapter is highlighted
/// and scrolled into view.
struct ChaptersRow: View {
    let session: PlaybackSession
    /// More chapters wait past the right end: the row fades out there instead of stopping at a hard edge.
    @State private var moreAfter = false
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    /// Where cards stop on the right, past the row's own edge: the gap before Up Next beside it on
    /// iPad and Mac. On iPhone the row runs on to the screen's edge, and past it.
    private var reachAfter: CGFloat? {
        #if os(iOS)
        sizeClass == .regular ? 40 : nil
        #else
        40
        #endif
    }

    /// A long list of chapters: each card is made as it's scrolled to, all of one height.
    private var isLong: Bool { session.chapters.count > 16 }

    /// The row's mask: everything shows, with room above and below for lifted cards and to the left
    /// for cards scrolled past, and the right end fades out over the last stretch when more follow.
    @ViewBuilder private var fadedEnd: some View {
        if let reach = reachAfter {
            HStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, moreAfter ? .clear : .black], startPoint: .leading, endPoint: .trailing)
                    .frame(width: 72)
            }
            .padding(EdgeInsets(top: -60, leading: -2000, bottom: -60, trailing: -reach))
        } else {
            Rectangle().padding(-2000)
        }
    }

    var body: some View {
        if !session.chapters.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Chapters").font(.headline)
                    if let current = session.currentChapter {
                        Text("· \(current.title)").foregroundStyle(.muted).lineLimit(1)
                    }
                }
                .accessibilityAddTraits(.isHeader)
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        let layout = Group {
                            ForEach(session.chapters) { chapter in
                                ChapterCard(chapter: chapter, isCurrent: chapter == session.currentChapter, evenHeight: isLong) {
                                    session.jump(to: chapter)
                                }
                                .id(chapter.start)
                            }
                        }
                        Group {
                            if isLong {
                                LazyHStack(alignment: .top, spacing: 12) { layout }
                            } else {
                                HStack(alignment: .top, spacing: 12) { layout }
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollIndicators(.hidden)
                    #if os(iOS)
                    // Cards run on past the text's margins: to the screen's edges, or into the fade.
                    .scrollClipDisabled()
                    #endif
                    .onScrollGeometryChange(for: Bool.self) { geo in
                        geo.contentOffset.x + geo.containerSize.width < geo.contentSize.width - 1
                    } action: { _, more in
                        withAnimation(.press) { moreAfter = more }
                    }
                    #if os(macOS)
                    .shelfScrolling()
                    #endif
                    #if !os(tvOS)
                    .mask { fadedEnd }
                    #endif
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: session.currentChapter?.start) { _, start in
                        guard let start else { return }
                        withAnimation(.soft) { proxy.scrollTo(start, anchor: .center) }
                    }
                }
            }
        }
    }
}

struct ChapterCard: View {
    #if os(iOS)
    static let width: CGFloat = 124
    #else
    static let width: CGFloat = 150
    #endif
    let chapter: Chapter
    let isCurrent: Bool
    var width: CGFloat = ChapterCard.width
    /// Room for a title of three lines whatever its own takes, so every card in a row is as tall.
    var evenHeight = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .frame(width: width, height: width * 9 / 16)
                    .overlay {
                        if let thumb = chapter.thumbnail, let url = URL(string: thumb) {
                            RemoteImage(url: url, maxPixels: 400) { Rectangle().fill(.quaternary) }
                        } else {
                            Rectangle().fill(.quaternary)
                                .overlay { Image(systemName: "list.bullet.rectangle").foregroundStyle(.tertiary) }
                        }
                    }
                    .clipShape(.rect(cornerRadius: Corner.small, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Corner.small, style: .continuous)
                            .strokeBorder(isCurrent ? Color.metubeRed : .clear, lineWidth: 2.5)
                    }
                Text(formatDuration(Int(chapter.start)))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(isCurrent ? AnyShapeStyle(.accentWords) : AnyShapeStyle(.muted))
                Text(chapter.title)
                    .font(.caption)
                    .lineLimit(3, reservesSpace: evenHeight)
                    .multilineTextAlignment(.leading)
            }
            .frame(width: width, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.bouncy)
        .hoverLift()
        .accessibilityLabel("\(chapter.title), \(formatDuration(Int(chapter.start)))")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

/// Every chapter over the player, opened from its chapter line: pick one to go there, or close it.
struct ChapterPanel: View {
    let session: PlaybackSession
    var compact = false
    var insets = EdgeInsets()
    let onPick: (Chapter) -> Void
    let onClose: () -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            // Dims the picture, and a tap on it closes the panel.
            LinearGradient(colors: [.black.opacity(0.3), .black.opacity(0.88)], startPoint: .top, endPoint: .bottom)
                .contentShape(Rectangle())
                .onTapGesture(perform: onClose)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: compact ? 8 : 14) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Chapters").font(compact ? .headline : .title3.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    if let current = session.currentChapter, let index = session.chapters.firstIndex(of: current) {
                        Text("\(index + 1) of \(session.chapters.count)")
                            .font(compact ? .subheadline : .callout)
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    Spacer()
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.body.weight(.semibold))
                            .frame(width: 40, height: 40)
                            .contentShape(.circle)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.overPicture.interactive(), in: .circle)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel("Close Chapters")
                }
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: compact ? 10 : 16) {
                            ForEach(session.chapters) { chapter in
                                ChapterCard(chapter: chapter, isCurrent: chapter == session.currentChapter,
                                            width: compact ? 120 : 200, evenHeight: true) { onPick(chapter) }
                                    .id(chapter.start)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .scrollIndicators(.hidden)
                    .fixedSize(horizontal: false, vertical: true)
                    .onAppear {
                        if let start = session.currentChapter?.start { proxy.scrollTo(start, anchor: .center) }
                    }
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, compact ? 16 : 32)
            .padding(.bottom, compact ? 12 : 24)
            .padding(insets)
        }
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - Up next

/// When a video ends: the next one with a five-second countdown ring, Play Now and Cancel
/// (YouTube's autoplay card). Glass, because it's a control floating over the video.
struct UpNextOverlay: View {
    let video: VideoSummary
    var compact = false
    let onPlay: () -> Void
    let onCancel: () -> Void

    @State private var progress: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let seconds = 5.0

    var body: some View {
        ZStack {
            Rectangle().fill(.black.opacity(0.86)).ignoresSafeArea()
            VStack(spacing: compact ? 10 : 18) {
                Text("Up Next").font(compact ? .caption.weight(.bold) : .callout.weight(.bold))
                    .foregroundStyle(.white.opacity(0.7)).textCase(.uppercase)
                if !compact {
                    VideoThumbnail(video: video, cornerRadius: Corner.card, showsDuration: true)
                        .frame(width: 240)
                }
                Text(video.displayTitle).font(compact ? .subheadline.weight(.semibold) : .title3.weight(.semibold))
                    .lineLimit(2).multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                if let author = video.author, !compact {
                    Text(author).font(.callout).foregroundStyle(.white.opacity(0.7))
                }
                HStack(spacing: 12) {
                    Button(action: onCancel) { Text("Cancel").noSquish() }
                        .buttonStyle(.glass)
                    Button(action: onPlay) {
                        HStack(spacing: 8) {
                            ZStack {
                                Circle().stroke(.white.opacity(0.3), lineWidth: 2.5)
                                Circle().trim(from: 0, to: progress)
                                    .stroke(.white, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                    .rotationEffect(.degrees(-90))
                                Image(systemName: "play.fill").font(.system(size: 8, weight: .bold))
                            }
                            .frame(width: 20, height: 20)
                            Text("Play Now")
                        }
                        .noSquish()
                    }
                    .buttonStyle(.glassProminent)
                    .tint(.accentFill)
                }
                .controlSize(compact ? .regular : .large)
            }
            .foregroundStyle(.white)
            .padding()
        }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 1.04)))
        // (Counted again for whichever video the card now shows: never the one it showed before.)
        .task(id: video.id) {
            progress = 0
            withAnimation(.linear(duration: seconds)) { progress = 1 }
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            onPlay()
        }
    }
}

// MARK: - Queue

/// A list of videos inside the watch page. A few are simply there. More scroll up and down in a space of
/// their own, so a long playlist doesn't bury the rest of the page, with the one playing kept in view.
private struct ScrollingVideoRows<Follow: Equatable, Rows: View>: View {
    let count: Int
    /// The row to keep in view: on opening, and whenever `follow` changes.
    var current: String?
    let follow: Follow
    @ViewBuilder let rows: Rows

    /// Five and a half rows: the half says there's more.
    private static var height: CGFloat { 400 }
    private static var most: Int { 5 }

    var body: some View {
        if count <= Self.most {
            VStack(alignment: .leading, spacing: 12) { rows }
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    // (Made as they're scrolled to: each carries a picture, and a playlist can hold thousands.)
                    LazyVStack(alignment: .leading, spacing: 12) { rows }
                }
                .frame(height: Self.height)
                .clipShape(.rect(cornerRadius: Corner.picture, style: .continuous))
                .onAppear { show(with: proxy) }
                .onChange(of: follow) { withAnimation(.soft) { show(with: proxy) } }
            }
        }
    }

    /// A little below the top, so the one before it shows too.
    private func show(with proxy: ScrollViewProxy) {
        if let current { proxy.scrollTo(current, anchor: UnitPoint(x: 0.5, y: 0.2)) }
    }
}

/// The playlist being played, on the watch page: its name, where you are in it, shuffle and repeat,
/// and its videos (the one playing marked), each a tap away.
struct PlayingListSection: View {
    let current: String
    let onPlay: (VideoSummary) -> Void
    @Environment(\.modelContext) private var context
    private let queue = PlayQueue.shared

    var body: some View {
        if let list = queue.list {
            let position = queue.position(of: current)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Label(list.name, systemImage: "list.and.film").font(.system(size: 17, weight: .semibold)).lineLimit(1)
                        Text(position.map { "\($0.index + 1) of \($0.count)" } ?? videoCount(list.videos.count))
                            .font(.callout.monospacedDigit()).foregroundStyle(.muted)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 8)
                    toggle("shuffle", "Shuffle", isOn: list.isShuffled) {
                        queue.setShuffled(!list.isShuffled, current: current, inOrder: context.playable(list.playlistId).videos)
                    }
                    toggle("repeat", "Repeat", isOn: queue.repeatsList) { queue.repeatsList.toggle() }
                }
                ScrollingVideoRows(count: list.videos.count, current: current, follow: "\(current)|\(list.isShuffled)") {
                    ForEach(Array(list.videos.enumerated()), id: \.element.id) { offset, video in
                        let isCurrent = video.id == current
                        Button { if !isCurrent { onPlay(video) } } label: {
                            HStack(spacing: 12) {
                                Group {
                                    if isCurrent {
                                        Image(systemName: "speaker.wave.2.fill").foregroundStyle(Color.metubeRed)
                                    } else {
                                        Text("\(offset + 1)").foregroundStyle(.muted)
                                    }
                                }
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .lineLimit(1).minimumScaleFactor(0.5)
                                .frame(width: 22)
                                VideoThumbnail(video: video, cornerRadius: Corner.picture, showsDuration: false, maxPixels: 320).frame(width: 96)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(video.displayTitle).font(.system(size: 13.5, weight: .semibold)).lineLimit(3)
                                    if let author = video.author {
                                        Text(author).font(.system(size: 12)).foregroundStyle(.muted).lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 4)
                            .padding(.horizontal, 6)
                            .background(isCurrent ? AnyShapeStyle(.primary.opacity(0.08)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: Corner.picture, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.bouncy)
                        .accessibilityAddTraits(isCurrent ? .isSelected : [])
                        .accessibilityRemoveTraits(isCurrent ? .isButton : [])
                        .videoMenu(video) {
                            // A mix playing: a song can be taken out of it as it plays.
                            if MusicMix.isMix(list.playlistId) {
                                Button("Remove from Mix", systemImage: "minus.circle") {
                                    // The one playing: the next song starts in its place.
                                    let next = isCurrent ? list.videos.drop { $0.id != video.id }.dropFirst().first : nil
                                    MusicMixModel.shared.remove(video.id, from: list.playlistId)
                                    if let next { onPlay(next) }
                                }
                                Divider()
                            }
                        }
                    }
                }
            }
            .padding(14)
            .background(.primary.opacity(0.05), in: .rect(cornerRadius: Corner.card, style: .continuous))
            .animation(.soft, value: queue.revision)
        }
    }

    private func toggle(_ symbol: String, _ label: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.soft) { action() } } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(isOn ? AnyShapeStyle(Color.metubeRed) : AnyShapeStyle(.secondary))
                .frame(width: 36, height: 36)
                .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.bouncy)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .feels(.tick, trigger: isOn)
    }
}

/// The queue above Up Next on the watch page: reorderable, removable, with Clear.
struct QueueSection: View {
    let onPlay: (VideoSummary) -> Void
    private let queue = PlayQueue.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Queue", systemImage: "list.bullet.rectangle.portrait")
                    .font(.system(size: 17, weight: .semibold))
                Text("\(queue.items.count)").font(.callout.monospacedDigit()).foregroundStyle(.muted)
                Spacer()
                Button("Clear") { withAnimation(.soft) { queue.clear() } }
                    .buttonStyle(.borderless)
                    .font(.callout.weight(.semibold))
            }
            .accessibilityAddTraits(.isHeader)
            ScrollingVideoRows(count: queue.items.count, follow: 0) {
                ForEach(Array(queue.items.enumerated()), id: \.element.id) { index, video in
                    HStack(spacing: 12) {
                        Text("\(index + 1)").font(.caption.monospacedDigit().weight(.semibold))
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .foregroundStyle(.muted).frame(width: 22)
                        Button { onPlay(video) } label: {
                            HStack(spacing: 12) {
                                VideoThumbnail(video: video, cornerRadius: Corner.picture, showsDuration: false, maxPixels: 320).frame(width: 96)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(video.displayTitle).font(.system(size: 13.5, weight: .semibold)).lineLimit(3)
                                    if let author = video.author {
                                        Text(author).font(.system(size: 12)).foregroundStyle(.muted).lineLimit(2)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.bouncy)
                        Button { withAnimation(.soft) { queue.remove(video.id) } } label: {
                            Image(systemName: "xmark").font(.caption.weight(.bold)).frame(width: 28, height: 28)
                                .contentShape(Rectangle().inset(by: -8))
                        }
                        .buttonStyle(.bouncy)
                        .foregroundStyle(.muted)
                        .accessibilityLabel("Remove from Queue")
                    }
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity))
                    .contextMenu {
                        if index > 0 {
                            Button("Move to Top", systemImage: "arrow.up.to.line") {
                                withAnimation(.soft) { queue.playNext(video) }
                            }
                        }
                        Button("Remove from Queue", systemImage: "minus.circle", role: .destructive) {
                            withAnimation(.soft) { queue.remove(video.id) }
                        }
                    }
                }
            }
        }
        .padding(14)
        .quietCard()
    }
}

#endif
