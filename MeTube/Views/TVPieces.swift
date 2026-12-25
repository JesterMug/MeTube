#if os(tvOS)
import SwiftUI

// MARK: - The light

/// What lights a page: whatever the remote is on, or the page's own light until something is.
@MainActor @Observable
final class RoomLamp {
    private(set) var light: Light?
    @ObservationIgnored private var next: Task<Void, Never>?

    /// Once the remote rests there: passing along a row would send the page through every colour of it.
    func shine(_ light: Light) {
        next?.cancel()
        guard light != self.light else { return }
        next = Task {
            try? await Task.sleep(for: .milliseconds(170))
            if !Task.isCancelled { self.light = light }
        }
    }
}

extension EnvironmentValues {
    @Entry var roomLamp: RoomLamp?
    /// Where the remote is as the page opens (see `startsHere`).
    @Entry var pageStart: FocusState<Bool>.Binding?
}

private struct LightsRoom: ViewModifier {
    let light: Light?
    @Environment(\.roomLamp) private var lamp
    @FocusState private var isOn: Bool

    func body(content: Content) -> some View {
        content.focused($isOn).onChange(of: isOn) { _, isOn in if isOn, let light { lamp?.shine(light) } }
    }
}

extension View {
    /// The page takes this light while the remote is here.
    func lightsRoom(_ light: Light?) -> some View { modifier(LightsRoom(light: light)) }

    /// Where the remote is as a page in two parts opens.
    func startsHere() -> some View { modifier(StartsHere()) }
}

private struct StartsHere: ViewModifier {
    @Environment(\.pageStart) private var start

    func body(content: Content) -> some View {
        if let start { content.focused(start) } else { content }
    }
}

// MARK: - Pages in two parts

/// What a page is about on the left, which stays put, and its list on the right.
struct TVSidePage<About: View, List: View>: View {
    @ViewBuilder let about: About
    @ViewBuilder let list: List
    @FocusState private var isAtStart: Bool

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) { about }
                .frame(width: 660, alignment: .leading)
                .frame(maxHeight: .infinity)
                .focusSection()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) { list }
                    .padding(.horizontal, 36)
                    .padding(.vertical, 90)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            .focusSection()
            .padding(.leading, 54)
        }
        .padding(.horizontal, Layout.sidePadding)
        .toolbar(.hidden, for: .navigationBar)
        .environment(\.pageStart, $isAtStart)
        .defaultFocus($isAtStart, true, priority: .userInitiated)
    }
}

/// The picture at the top of what such a page is about. With large text it's smaller, for the words' sake.
struct TVSideArt<Art: View>: View {
    let side: CGFloat
    @ViewBuilder let art: (CGFloat) -> Art
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View { art(side * (typeSize.isAccessibilitySize ? 0.55 : typeSize >= .xLarge ? 0.78 : 1)) }
}

/// The name of such a page, and what's under it.
struct TVSideTitle: View {
    let title: String
    let detail: String
    var about: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).tvFont(64, weight: .bold, like: .title2, most: 1.3).tracking(-1.6).lineLimit(2).minimumScaleFactor(0.7)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(detail).font(.body.monospacedDigit()).foregroundStyle(.muted).contentTransition(.numericText())
            if let about { DescriptionText(text: about, lines: typeSize >= .xLarge ? 2 : 3) }
        }
    }
}

/// A video of a list, as a row.
struct TVVideoRow: View {
    let video: VideoSummary
    let progress: Double?
    var isDimmed = false

    var body: some View {
        NavigationLink(value: Route.video(video)) {
            HStack(spacing: 30) {
                VideoThumbnail(video: video, cornerRadius: Corner.card, showsDuration: false, maxPixels: 480)
                    .frame(width: 210)
                    .overlay(alignment: .bottom) {
                        if let progress, progress > 0.01 { ProgressLine(progress: progress).frame(height: 6).padding(.horizontal, 14).padding(.bottom, 12) }
                    }
                VStack(alignment: .leading, spacing: 4) {
                    Text(video.displayTitle).font(.body.weight(.semibold)).lineLimit(2)
                    if let author = video.author { Text(author).font(.caption).foregroundStyle(.muted).lineLimit(1) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let duration = video.duration ?? DurationStore.shared.text(for: video.id) {
                    Text(duration).font(.caption.monospacedDigit()).foregroundStyle(.muted)
                }
            }
        }
        .buttonStyle(.tvRow)
        .opacity(isDimmed ? 0.42 : 1)
        .lightsRoom(.video(video.id))
        .speaksMarks(of: video)
        .videoMenu(video)
        // Its length, if the list didn't give one: asked for once it has stayed on screen a moment.
        .task(id: video.id) {
            guard video.duration == nil else { return }
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { DurationStore.shared.request(video.id, channelId: video.channelId) }
        }
        .onDisappear { if video.duration == nil { DurationStore.shared.cancel(video.id) } }
    }
}

/// Buttons side by side, going on to another line where they don't all fit (with larger text).
struct TVButtonRow: SwiftUI.Layout {
    var spacing: CGFloat = 20

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(subviews, in: proposal.width ?? .infinity)
        return CGSize(width: lines.map(\.width).max() ?? 0, height: lines.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, lines.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, in: bounds.width) {
            var x = bounds.minX
            for index in line.range {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + line.height / 2), anchor: .leading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.height + spacing
        }
    }

    private struct Line {
        var range: Range<Int>
        var width: CGFloat
        var height: CGFloat
    }

    private func lines(_ subviews: Subviews, in width: CGFloat) -> [Line] {
        var lines: [Line] = []
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            // (A hair over, from rounding, still fits.)
            if let last = lines.last, last.width + spacing + size.width <= width + 0.5 {
                lines[lines.count - 1] = Line(range: last.range.lowerBound..<index + 1, width: last.width + spacing + size.width, height: max(last.height, size.height))
            } else {
                lines.append(Line(range: index..<index + 1, width: size.width, height: size.height))
            }
        }
        return lines
    }
}

// MARK: - Covers

/// A playlist as its cover, its name under it. Only the cover lifts.
struct TVCoverTile: View {
    let name: String
    let videos: [VideoSummary]
    let cover: Data?
    let route: Route
    let detail: String
    static var side: CGFloat { 312 }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            NavigationLink(value: route) {
                PlaylistCover(videos: videos, image: cover, corner: 40, seed: name).frame(width: Self.side, height: Self.side)
            }
            .buttonStyle(.tvTile)
            .lightsRoom(.list(cover: cover, first: videos.first?.id))
            .accessibilityLabel(name)
            .accessibilityValue(detail)
            .padding(.bottom, 22)
            Text(name).font(.body.weight(.semibold)).lineLimit(2)
            Text(detail).font(.caption.monospacedDigit()).foregroundStyle(.muted).lineLimit(2)
        }
        .frame(width: Self.side, alignment: .leading)
    }
}

/// Covers five to a line. Each line is a place for the remote as wide as the page, so Down from its far end reaches a
/// shorter one under it.
struct TVCoverRows<Item: Identifiable, Tile: View, Last: View>: View {
    let items: [Item]
    @ViewBuilder let tile: (Item) -> Tile
    /// After them all.
    @ViewBuilder let last: Last
    private static var across: Int { 5 }

    private struct Line: Identifiable {
        let id: Int
        let items: [Item]
    }

    private var lines: [Line] {
        // (One more, empty, where the last is full: what comes after goes there.)
        (0...items.count / Self.across).map { Line(id: $0, items: Array(items.dropFirst($0 * Self.across).prefix(Self.across))) }
    }

    var body: some View {
        let lines = lines
        VStack(alignment: .leading, spacing: 56) {
            ForEach(lines) { line in
                if !line.items.isEmpty || Last.self != EmptyView.self {
                    HStack(alignment: .top, spacing: 48) {
                        ForEach(line.items) { tile($0) }
                        if line.id == lines.count - 1 { last }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .focusSection()
                }
            }
        }
    }
}

struct TVNewPlaylistTile: View {
    let make: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 27) {
            Button(action: make) { Image(systemName: "plus").font(.system(size: 76, weight: .medium)) }
                .buttonStyle(Plate())
                .accessibilityLabel("New Playlist")
            Text("New Playlist").font(.body.weight(.semibold))
        }
        .accessibilityElement(children: .contain)
    }

    private struct Plate: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { Square(label: configuration.label, isPressed: configuration.isPressed) }

        private struct Square<Label: View>: View {
            let label: Label
            let isPressed: Bool
            @Environment(\.isFocused) private var isFocused

            var body: some View {
                label
                    .foregroundStyle(isFocused ? .black : .white)
                    .frame(width: 312, height: 312)
                    .background(.white.opacity(isFocused ? 0.94 : 0.12), in: .rect(cornerRadius: 40, style: .continuous))
                    .scaleEffect(isPressed ? 1.02 : isFocused ? 1.06 : 1)
                    .shadow(color: .black.opacity(isFocused ? 0.45 : 0), radius: 28, y: 18)
                    .animation(.press, value: isFocused)
                    .animation(.press, value: isPressed)
            }
        }
    }
}
#endif
