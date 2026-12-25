import SwiftUI

/// Which videos of a list fit in the time there is: together as close to it as they come, and the ones nearer the
/// top of the list where it makes no difference.
enum TimeFit {
    /// Places in `lengths` (in seconds, nil where it isn't known). Half a minute over still counts.
    static func fitting(_ lengths: [Int?], minutes: Int, among most: Int = 400) -> [Int] {
        // In half minutes: fine enough for a dial of five-minute steps, and few enough to work out as it's turned.
        let room = minutes * 2 + 1
        var best = [Int](repeating: 0, count: room + 1)
        var taken: [(place: Int, size: Int, at: [Bool])] = []
        for (place, length) in lengths.prefix(most).enumerated() {
            guard let length, length > 0 else { continue }
            let size = (length + 29) / 30
            guard size <= room else { continue }
            // (Its length counts first, then a little for being near the top.)
            let worth = size * 1_000 + max(1, 400 - place)
            var at = [Bool](repeating: false, count: room + 1)
            for space in stride(from: room, through: size, by: -1) where best[space - size] + worth > best[space] {
                best[space] = best[space - size] + worth
                at[space] = true
            }
            taken.append((place, size, at))
        }
        var space = room, chosen: [Int] = []
        for item in taken.reversed() where item.at[space] {
            chosen.append(item.place)
            space -= item.size
        }
        return chosen.reversed()
    }
}

/// The first few videos, fanned out like cards in a hand.
struct PictureFan: View {
    let videos: [VideoSummary]
    var width: CGFloat = 220

    private static let poses: [(x: CGFloat, y: CGFloat, turn: Double)] = [(0, 0, -3), (0.064, 0.064, 3.5), (-0.027, 0.136, -8)]

    var body: some View {
        ZStack {
            ForEach(videos.prefix(3).enumerated(), id: \.element.id) { place, video in
                let pose = Self.poses[place]
                Color.clear
                    .frame(width: width, height: width * 9 / 16)
                    .overlay {
                        RemoteImage(url: URL(string: "https://i.ytimg.com/vi/\(video.id)/hq720.jpg"), maxPixels: 720,
                                    fallback: URL(string: thumbnailURL(for: video.id))) { Rectangle().fill(.quaternary) }
                            .scaledToFill()
                    }
                    .clipShape(.rect(cornerRadius: Corner.card, style: .continuous))
                    .shadow(color: .black.opacity(0.4), radius: 18, y: 12)
                    .rotationEffect(.degrees(pose.turn))
                    .offset(x: pose.x * width, y: pose.y * width)
                    .zIndex(Double(-place))
                    .transition(.scale(scale: 0.7).combined(with: .opacity))
            }
        }
        .frame(width: width * 1.14, height: width * 0.82)
        .animation(.click, value: videos.prefix(3).map(\.id))
        .accessibilityHidden(true)
    }
}

// MARK: - The dial

/// The dial's steps: five minutes each to two hours, then any length.
enum DialStep {
    static let minutes = 5, most = 120
    static let count = most / minutes + 1
    static func place(of minutes: Int?) -> Int { minutes.map { $0 / Self.minutes } ?? count }
    static func minutes(at place: Int) -> Int? { place >= count ? nil : max(1, place) * minutes }
}

/// The marks, the dot and the time in the middle.
struct DialFace: View {
    let minutes: Int?
    let size: CGFloat
    /// Under a finger: the dot keeps up with it.
    var isTurning = false
    private var place: Int { DialStep.place(of: minutes) }
    private var turn: Double { Double(place) / Double(DialStep.count) }

    var body: some View {
        ZStack {
            DialTicks(turn: turn, size: size)
            Circle()
                .fill(Color.metubeRed)
                .frame(width: size * 0.078, height: size * 0.078)
                .shadow(color: .metubeRed.opacity(0.55), radius: 7, y: 4)
                .offset(y: -size * 0.32)
                .rotationEffect(.degrees(turn * 360))
                .animation(isTurning ? .press : .click, value: turn)
            VStack(spacing: 3) {
                Text(minutes.map(String.init) ?? "Any")
                    .font(.system(size: size * (minutes == nil ? 0.19 : 0.235), weight: .bold).monospacedDigit())
                    .tracking(-size * 0.008)
                    .contentTransition(.numericText(value: Double(place)))
                    .animation(.press, value: minutes)
                Text(minutes == nil ? "length" : "minutes").font(.system(size: max(13, size * 0.058), weight: .semibold)).foregroundStyle(.muted)
            }
        }
        .frame(width: size, height: size)
    }
}

/// The marks round the dial: lit as far as it's turned, and longest where it points.
private struct DialTicks: View {
    let turn: Double
    let size: CGFloat
    private static let count = 48

    var body: some View {
        let at = turn * Double(Self.count)
        ForEach(0..<Self.count, id: \.self) { tick in
            let near = max(0, 1 - abs(Double(tick) - at) / 2.2)
            Capsule()
                .fill(.primary)
                .opacity(Double(tick) <= at ? 1 : 0.28)
                .frame(width: 3, height: size * 0.09)
                .scaleEffect(y: 0.47 + 0.38 * near + (tick % 4 == 0 ? 0.13 : 0), anchor: .bottom)
                .offset(y: -size * 0.453)
                .rotationEffect(.degrees(Double(tick) * 360 / Double(Self.count)))
        }
        .animation(.click, value: turn)
        .accessibilityHidden(true)
    }
}

#if !os(tvOS)

/// How long have you got? Turned like a kitchen timer: five minutes a step to two hours, then any length.
struct TimeDial: View {
    /// Nil: any length.
    @Binding var minutes: Int?
    var size: CGFloat = 232

    @State private var isTurning = false
    @FocusState private var isFocused: Bool
    /// Last turned by hand: no ring round it then.
    @State private var isByHand = false
    /// Where the finger came down, and whether it has turned the dial yet.
    @State private var began: CGPoint?
    @State private var hasTurned = false

    private var place: Int { DialStep.place(of: minutes) }
    private var turn: Double { Double(place) / Double(DialStep.count) }

    var body: some View {
        DialFace(minutes: minutes, size: size, isTurning: isTurning)
        // (Its middle isn't part of what turns, so a page can be scrolled from there.)
        .contentShape(DialRing(), eoFill: true)
        .highPriorityGesture(DragGesture(minimumDistance: 0)
            .onChanged { touch in
                if began != touch.startLocation { began = touch.startLocation; hasTurned = false }
                isTurning = true
                isByHand = true
                turn(to: touch.location)
            }
            .onEnded { _ in isTurning = false; began = nil })
        .feels(.tick, trigger: place)
        .focusable()
        .focused($isFocused)
        .focusEffectDisabled()
        .overlay { if isFocused, !isByHand { Circle().strokeBorder(.primary.opacity(0.35), lineWidth: 2).padding(-6) } }
        .onKeyPress(keys: [.leftArrow, .downArrow, .rightArrow, .upArrow], phases: [.down, .repeat]) { press in
            isByHand = false
            move([.rightArrow, .upArrow].contains(press.key) ? 1 : -1)
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("How long have you got?")
        .accessibilityValue(minutes.map { "\($0) minutes" } ?? "Any length")
        .accessibilityAdjustableAction { direction in
            if direction == .increment { move(1) } else if direction == .decrement { move(-1) }
        }
    }

    private func turn(to point: CGPoint) {
        var angle = atan2(point.x - size / 2, size / 2 - point.y) * 180 / .pi
        if angle < 0 { angle += 360 }
        let now = turn * 360
        if hasTurned {
            // (Turned past the top, either way, it stops there rather than starting round again.)
            if now > 300, angle < 60 { angle = 360 }
            if now < 60, angle > 300 { angle = 0 }
        } else {
            // (Pressed where it already points: nothing until it's moved. Anywhere else, it goes there.)
            let apart = abs((angle - now).truncatingRemainder(dividingBy: 360))
            guard min(apart, 360 - apart) > 8 else { return }
            hasTurned = true
        }
        set(Int((angle / 360 * Double(DialStep.count)).rounded()))
    }

    private func move(_ by: Int) { set(place + by) }

    private func set(_ new: Int) {
        let new = max(1, min(DialStep.count, new))
        guard new != place else { return }
        minutes = DialStep.minutes(at: new)
    }
}

private struct DialRing: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path(ellipseIn: rect)
        path.addEllipse(in: rect.insetBy(dx: rect.width * 0.28, dy: rect.height * 0.28))
        return path
    }
}

#endif

// MARK: - The strip

/// Every video of a list in one line, each as wide as it is long.
struct LengthStrip: View {
    struct Item: Identifiable, Equatable {
        let id: String
        let title: String
        /// What it's as wide as: its length, or the room it takes.
        let weight: Int
        let detail: String
        /// Kept with it, where it's a download.
        var picture: URL? = nil

        init(id: String, title: String, weight: Int, detail: String, picture: URL? = nil) {
            (self.id, self.title, self.weight, self.detail, self.picture) = (id, title, weight, detail, picture)
        }

        init(id: String, title: String, seconds: Int) {
            self.init(id: id, title: title, weight: seconds, detail: formatDuration(seconds))
        }

        var seconds: Int { weight }
    }

    let items: [Item]
    /// The ones lit (nil: all of them).
    var lit: Set<String>?
    var picked: String?
    var height: CGFloat = 52
    let choose: (Item) -> Void

    @State private var width: CGFloat = 0
    private static let gap: CGFloat = 5, least: CGFloat = 24
    #if os(macOS)
    private static let thinnest: CGFloat = 8
    #else
    private static let thinnest: CGFloat = 24
    #endif

    /// How wide each is: its share of the room, with none thinner than `least`. The wider ones give up what those take,
    /// so the list still ends where the page does. Too many for that, it goes on past it (and scrolls).
    static func widths(_ weights: [Int], room: CGFloat, least: CGFloat) -> [CGFloat] {
        let weights = weights.map { CGFloat(max(0, $0)) }, total = max(1, weights.reduce(0, +))
        guard least * CGFloat(weights.count) < room else { return weights.map { max(least, $0 / total * room) } }
        var thin = Set<Int>()
        while true {
            let rest = weights.indices.filter { !thin.contains($0) }
            let share = (room - least * CGFloat(thin.count)) / max(1, rest.reduce(0) { $0 + weights[$1] })
            let more = rest.filter { weights[$0] * share < least }
            if more.isEmpty { return weights.indices.map { thin.contains($0) ? least : weights[$0] * share } }
            thin.formUnion(more)
        }
    }

    var body: some View {
        // The whole list across the page where that leaves each wide enough to see, else as long as it needs to be.
        let widths = Self.widths(items.map(\.weight), room: max(0, width - Self.gap * CGFloat(items.count - 1)), least: items.count > 24 ? Self.least : Self.thinnest)
        ScrollView(.horizontal) {
            LazyHStack(spacing: Self.gap) {
                ForEach(items.enumerated(), id: \.element.id) { place, item in
                    StripPiece(item: item, height: height, isLit: lit?.contains(item.id) ?? true, isPicked: picked == item.id) { choose(item) }
                        .frame(width: widths[place])
                }
            }
            .frame(height: height * 1.16)
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .scrollClipDisabled()
        .frame(height: height * 1.16)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Every video, as wide as it is long or large")
    }
}

private struct StripPiece: View {
    let item: LengthStrip.Item
    let height: CGFloat
    let isLit: Bool
    let isPicked: Bool
    let choose: () -> Void
    @State private var isOver = false

    var body: some View {
        #if os(tvOS)
        // (Only to look at: the dial is what the remote turns.)
        piece.accessibilityElement().accessibilityLabel("\(item.title), \(item.detail)")
        #else
        Button(action: choose) { piece }
            .buttonStyle(.plain)
            .onHover { isOver = $0 }
            .help("\(item.title), \(item.detail)")
            .accessibilityLabel("\(item.title), \(item.detail)")
        #endif
    }

    private var piece: some View {
        Color.clear
            .overlay {
                RemoteImage(url: item.picture ?? URL(string: thumbnailURL(for: item.id)), maxPixels: 320, fallback: item.picture == nil ? nil : URL(string: thumbnailURL(for: item.id)), trimsBars: true) { Rectangle().fill(.quaternary) }
                    .scaledToFill()
            }
            .clipShape(.rect(cornerRadius: Corner.picture, style: .continuous))
            .contentShape(.rect)
        .frame(height: height)
        .scaleEffect(y: isLit ? (isOver || isPicked ? 1.12 : 1) : 0.46)
        .opacity(isLit ? (isPicked || isOver ? 1 : 0.86) : 0.38)
        .animation(.click, value: isLit)
        .animation(.pop, value: isOver)
    }
}

#if !os(tvOS)
// MARK: - The top of a list

extension View {
    /// The page's own heading says what it is, so the bar over it doesn't as well. (The Mac's search stays at the end
    /// of the bar without the title that kept it there, and so do the page's own buttons where this comes after them:
    /// a bar has an outer view's items before an inner one's.)
    @ViewBuilder func namesItself(_ isOn: Bool = true) -> some View {
        #if os(macOS)
        toolbar(removing: isOn ? .title : nil)
            .toolbar { if isOn { ToolbarSpacer(.flexible, placement: .navigation) } }
        #else
        navigationBarTitleDisplayMode(isOn ? .inline : .automatic)
            .toolbar(removing: isOn ? .title : nil)
        #endif
    }
}

/// A list's cover, pressed to choose another where it can have one.
struct CoverButton: View {
    let videos: [VideoSummary]
    let image: Data?
    var size: CGFloat = 196
    /// Nil: only a picture.
    let change: (() -> Void)?
    @State private var isOver = false

    var body: some View {
        if let change {
            Button(action: change) {
                cover.overlay(alignment: .bottomTrailing) {
                    Image(systemName: "photo")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 38, height: 38)
                        .background(.black.opacity(0.5), in: .circle)
                        .padding(12)
                        #if os(macOS)
                        .opacity(isOver ? 1 : 0)
                        #endif
                }
                .contentShape(.rect(cornerRadius: Corner.panel, style: .continuous))
            }
            .buttonStyle(.pressable)
            .animation(.press, value: isOver)
            .onHover { isOver = $0 }
            .help(image == nil ? "Choose a cover image" : "Change the cover image")
            .accessibilityLabel(image == nil ? "Choose Cover Image" : "Change Cover Image")
        } else {
            cover
        }
    }

    private var cover: some View {
        PlaylistCover(videos: videos, image: image, corner: Corner.panel)
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.34), radius: 24, y: 16)
    }
}
#endif

#if !os(tvOS)
/// The top of a list's page: its picture, name, how much there is, what it's about, and what can be done with it.
/// Beside each other where there's room, centred under the picture on iPhone.
struct ListHeading<Art: View, Line: View, Buttons: View>: View {
    let title: String
    let summary: String
    var about: String?
    var isCentred = false
    /// Where the window is short.
    var isTight = false
    @ViewBuilder let art: Art
    /// Who it's shared with, say.
    @ViewBuilder let line: Line
    @ViewBuilder let buttons: Buttons

    var body: some View {
        if isCentred {
            VStack(spacing: 7) {
                art.padding(.bottom, 10)
                words
                buttons.padding(.top, 12)
            }
            .frame(maxWidth: .infinity)
        } else {
            HStack(spacing: 28) {
                art
                VStack(alignment: .leading, spacing: 8) {
                    words
                    buttons.padding(.top, 8)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private var words: some View {
        Text(title)
            #if os(macOS)
            .font(.system(size: isTight ? 34 : 44, weight: .bold))
            .tracking(-1.2)
            #else
            .font(.largeTitle.weight(.bold))
            .tracking(-0.8)
            #endif
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .multilineTextAlignment(isCentred ? .center : .leading)
            .accessibilityAddTraits(.isHeader)
        Text(summary)
            .font(.subheadline.monospacedDigit())
            .foregroundStyle(.muted)
            .multilineTextAlignment(isCentred ? .center : .leading)
            .contentTransition(.numericText())
        line
        if let about {
            DescriptionText(text: about, alignment: isCentred ? .center : .leading, lines: isTight ? 1 : 2)
                .frame(maxWidth: 620, alignment: isCentred ? .center : .leading)
        }
    }
}

/// Play, and the round buttons beside it.
struct ListButtons<Play: View, More: View>: View {
    @ViewBuilder let play: Play
    @ViewBuilder let more: More
    @Environment(\.dynamicTypeSize) private var typeSize

    private var first: some View { play.labelStyle(.titleAndIcon).buttonStyle(InkButtonStyle()) }
    private var others: some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 10) { more }
                .menuStyle(.button)
                .buttonStyle(RoundGlassStyle())
                .menuIndicator(.hidden)
        }
    }

    var body: some View {
        // (The largest text: the round ones under Play, where they don't fit beside it.)
        Group {
            if typeSize.isAccessibilitySize {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { first; others }
                    VStack(spacing: 10) { first; others }
                }
            } else {
                HStack(spacing: 10) { first; others }
            }
        }
        #if os(macOS)
        .controlSize(.extraLarge)
        #else
        .controlSize(.large)
        #endif
    }
}

/// A video of a list as a row, with its place in it (iPad, beside the cover).
struct ListRow: View {
    let video: VideoSummary
    let place: Int
    let progress: Double?
    @State private var isOver = false

    var body: some View {
        HStack(spacing: 16) {
            NavigationLink(value: Route.video(video)) {
                HStack(spacing: 16) {
                    Text(place.formatted()).font(.subheadline.monospacedDigit()).foregroundStyle(.muted).frame(minWidth: 22)
                    VideoThumbnail(video: video, cornerRadius: Corner.picture, showsDuration: false, maxPixels: 420)
                        .frame(width: 132)
                        .overlay(alignment: .bottom) {
                            if let progress, progress > 0.01 { ProgressLine(progress: progress).frame(height: 4).padding(8) }
                        }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(video.displayTitle).font(.body.weight(.semibold)).lineLimit(2)
                        if let author = video.author { Text(author).font(.subheadline).foregroundStyle(.muted).lineLimit(1) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let duration = video.duration ?? DurationStore.shared.text(for: video.id) {
                        Text(duration).font(.subheadline.monospacedDigit()).foregroundStyle(.muted)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .speaksMarks(of: video)
            Menu { VideoContextMenu(video: video) } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .foregroundStyle(.muted)
            .accessibilityLabel("More actions")
        }
        .padding(.leading, 12).padding(.vertical, 8)
        .background(.primary.opacity(isOver ? 0.07 : 0), in: .rect(cornerRadius: Corner.card, style: .continuous))
        .onHover { isOver = $0 }
        .videoMenu(video)
    }
}
#endif
