#if !os(tvOS)
import SwiftUI

/// The head of Home: what you've started, as a stack of cards. The front one is dragged aside (or stepped past with
/// the button, or the arrow keys) and the next comes forward. Its words, Resume and Watch Later are beside it, or
/// under it where it's narrow.
struct CardStack: View {
    let records: [WatchRecord]
    let lamp: HomeLamp
    @State private var place = 0
    /// Which way the last card went: its words leave that way.
    @State private var isForward = true
    @State private var width: CGFloat = 0
    /// How far the front card is dragged: only the cards' places follow it, not their pictures or the words.
    @State private var drag = StackDrag()
    @Environment(\.dynamicTypeSize) private var typeSize

    private var front: Int { records.indices.contains(place) ? place : 0 }
    private var isWide: Bool { width >= 560 && !typeSize.isAccessibilitySize }
    /// (Leaving room for the cards behind it and the buttons.)
    private var cardWidth: CGFloat { max(200, min(604, (width * 0.555).rounded(), ((width - 226) / 1.24).rounded())) }

    var body: some View {
        Group {
            if records.isEmpty {
                // Empty for a moment while its last card animates away.
                EmptyView()
            } else if isWide {
                HStack(alignment: .bottom, spacing: 0) {
                    cards.frame(width: cardWidth, height: cardWidth * 9 / 16)
                    // (Room for the cards behind, which show to the right of the front one. From the foot up, so the
                    // buttons stay where they are whatever the title's length.)
                    words.padding(.leading, cardWidth * 0.24).padding(.bottom, cardWidth * 0.1)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear.aspectRatio(16 / 9, contentMode: .fit).overlay { cards }
                    words.padding(.top, records.count > 2 ? 50 : records.count > 1 ? 34 : 18)
                }
            }
        }
        // (As wide as there's room for, whatever is in it: measured with its own cards, it couldn't get narrower again.)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onChange(of: records.indices.contains(front) ? records[front].videoId : nil, initial: true) { _, id in lamp.videoId = id }
        .onChange(of: records.count) { if place >= records.count { place = 0 } }
        // A video just watched comes first, and is the one shown.
        .onChange(of: records.first?.videoId) { if place != 0 { withAnimation(.soft) { place = 0 } } }
        .feels(.tick, trigger: place)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Continue Watching")
    }

    private var cards: some View {
        StackCards(records: records, front: front, isWide: isWide, reach: cardWidth / 604, drag: drag, step: step) { chosen in
            isForward = true
            withAnimation(.soft) { place = chosen }
        }
    }

    private var words: some View {
        StackWords(record: records[front], place: records.count > 1 ? "\(front + 1) of \(records.count)" : nil,
                   isWide: isWide, isRoomy: width >= 900, isForward: isForward, step: step)
    }

    private func step(_ by: Int) {
        guard records.count > 1 else { return }
        isForward = by > 0
        withAnimation(.soft) {
            place = (front + by + records.count) % records.count
            drag.offset = 0
        }
    }
}

@MainActor @Observable
final class StackDrag {
    var offset: CGFloat = 0
}

// MARK: - Cards

private struct StackCards: View {
    let records: [WatchRecord]
    let front: Int
    let isWide: Bool
    /// How far the cards behind stand out beside the front one: less with smaller cards.
    let reach: CGFloat
    let drag: StackDrag
    let step: (Int) -> Void
    let bringForward: (Int) -> Void

    var body: some View {
        ZStack {
            ForEach(records.enumerated(), id: \.element.videoId) { place, record in
                let rank = (place - front + records.count) % records.count
                // (Only the ones that can be seen, the next in line, and the one leaving.)
                if rank < 4 || rank == records.count - 1 {
                    StackCard(record: record, isFront: rank == 0, loadsStill: rank < 3) { bringForward(place) }
                        .overlay { StackShade(rank: rank, isWide: isWide, drag: drag) }
                        .modifier(StackPose(rank: rank, isLeaving: rank == records.count - 1 && rank > 2, isWide: isWide, reach: reach, drag: drag))
                        .zIndex(Double(records.count - rank))
                }
            }
        }
        .modifier(StackDragging(drag: drag, isOn: records.count > 1, far: isWide ? 90 : 80, step: step))
    }
}

/// One card: the video's picture, and how much of it has been watched.
private struct StackCard: View {
    let record: WatchRecord
    let isFront: Bool
    let loadsStill: Bool
    let bringForward: () -> Void

    @AppStorage(HeroPicture.stillKey) private var showsStill = false
    /// The still chosen for the video (0: none was good enough).
    @State private var still: Int?

    private static let shape = RoundedRectangle(cornerRadius: Corner.panel, style: .continuous)

    var body: some View {
        Group {
            if isFront {
                NavigationLink(value: Route.video(record.asPlayed)) { picture }
                    .buttonStyle(.pressable)
                    .accessibilityLabel("Resume \(record.summary.displayTitle)")
            } else {
                Button(action: bringForward) { picture }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Bring forward \(record.summary.displayTitle)")
            }
        }
        .contextMenu {
            ContinueMenuItems(record: record)
            Divider()
            VideoContextMenu(video: record.asPlayed)
        }
        .task(id: "\(record.videoId)|\(showsStill)|\(loadsStill)") {
            guard showsStill, loadsStill else { return }
            if let choice = await HeroFraming.shared.choice(for: record.videoId, preferred: HeroPicture.number(progress: record.progress)) { still = choice.still }
        }
    }

    /// The still to show, as a fraction of the way through (a good frame near where it was left).
    private var stillPlace: Double? {
        guard showsStill else { return nil }
        let number = still ?? HeroFraming.known(record.videoId, preferred: HeroPicture.number(progress: record.progress))?.still
        return number.map { [nil, 0.25, 0.5, 0.75][$0] } ?? record.progress ?? 0.5
    }

    private var picture: some View {
        VideoThumbnail(video: record.summary, cornerRadius: Corner.panel, showsDuration: false, maxPixels: 1200, stillAt: stillPlace)
            .overlay(alignment: .bottom) {
                if let progress = record.progress {
                    ProgressLine(progress: progress)
                        .frame(height: 5)
                        .padding(.horizontal, 18).padding(.bottom, 16)
                        .opacity(isFront ? 1 : 0)
                }
            }
            .background { Self.shape.fill(.black).padding(1).shadow(color: .black.opacity(0.42), radius: 26, y: 16) }
            .contentShape(Self.shape)
            #if os(iOS)
            .contentShape(.contextMenuPreview, Self.shape)
            #endif
    }
}

/// Where a card's place in the stack puts it, and how far it has come forward as the front one is dragged away.
private struct StackPose: ViewModifier {
    let rank: Int
    let isLeaving: Bool
    let isWide: Bool
    let reach: CGFloat
    let drag: StackDrag

    private struct Pose { var x: CGFloat = 0, y: CGFloat = 0, scale: CGFloat = 1, turn: Double = 0, isSeen = true }

    private var pose: Pose {
        // (Only the first three move with the drag, so only they follow it.)
        let near = rank < 3 ? drag.near(isWide: isWide) : 0
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * near }
        switch rank {
        case 0: return Pose(x: drag.offset, turn: drag.offset / (isWide ? 42 : 30))
        case 1: return isWide ? Pose(x: mix(68, 42) * reach, y: 2, scale: mix(0.9, 0.95), turn: mix(2.6, 1)) : Pose(y: mix(22, 8), scale: mix(0.92, 0.97))
        case 2: return isWide ? Pose(x: mix(124, 100) * reach, y: 5, scale: mix(0.8, 0.85), turn: mix(5.4, 4)) : Pose(y: mix(42, 30), scale: mix(0.84, 0.88))
        default:
            if isLeaving { return isWide ? Pose(x: -150, y: 6, scale: 0.9, turn: -7, isSeen: false) : Pose(x: -420, y: 30, scale: 0.9, turn: -14, isSeen: false) }
            return isWide ? Pose(x: 150 * reach, y: 8, scale: 0.72, turn: 7, isSeen: false) : Pose(y: 56, scale: 0.76, isSeen: false)
        }
    }

    func body(content: Content) -> some View {
        let pose = pose, anchor: UnitPoint = isWide ? .center : .bottom
        content
            .scaleEffect(pose.scale, anchor: anchor)
            .rotationEffect(.degrees(pose.turn), anchor: anchor)
            .offset(x: pose.x, y: pose.y)
            .opacity(pose.isSeen ? 1 : 0)
            .allowsHitTesting(pose.isSeen)
            .accessibilityHidden(!pose.isSeen)
    }
}

/// The cards behind are darker, and lighten as they come forward.
private struct StackShade: View {
    let rank: Int
    let isWide: Bool
    let drag: StackDrag

    private var shade: Double {
        switch rank {
        case 0: 0
        case 1: isWide ? 0.22 - 0.16 * drag.near(isWide: true) : 0.26 - 0.18 * drag.near(isWide: false)
        default: isWide ? 0.42 : 0.46
        }
    }

    var body: some View {
        RoundedRectangle(cornerRadius: Corner.panel, style: .continuous)
            .fill(.black.opacity(shade))
            .allowsHitTesting(false)
    }
}

extension StackDrag {
    /// 0 with the front card in place, 1 once it's far enough for the next to be nearly there.
    fileprivate func near(isWide: Bool) -> CGFloat { min(1, abs(offset) / (isWide ? 160 : 130)) }
}

// MARK: - Words

/// What's left, its title and whose it is, with Resume, Watch Later and the next one.
private struct StackWords: View {
    let record: WatchRecord
    let place: String?
    let isWide: Bool
    let isRoomy: Bool
    let isForward: Bool
    let step: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: isWide ? 14 : 6) {
            StackTitle(record: record, place: place, isWide: isWide, isRoomy: isRoomy)
                .id(record.videoId)
                .transition(.asymmetric(insertion: .offset(x: isForward ? 26 : -26).combined(with: .opacity),
                                        removal: .offset(x: isForward ? -26 : 26).combined(with: .opacity)))
            // (The largest text: the round ones under Resume, where they don't fit beside it.)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { resume; others(goesBack: true) }
                HStack(spacing: 10) { resume; others(goesBack: false) }
                VStack(alignment: .leading, spacing: 10) { resume; others(goesBack: true) }
            }
            .controlSize(.large)
            .padding(.top, isWide ? 8 : 12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(macOS)
        .onMoveCommand { direction in
            if direction == .right { step(1) } else if direction == .left { step(-1) }
        }
        #endif
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Next") { step(1) }
        .accessibilityAction(named: "Previous") { step(-1) }
    }

    private var resume: some View {
        NavigationLink(value: Route.video(record.asPlayed)) {
            Label("Resume", systemImage: "play.fill").lineLimit(1).fixedSize().frame(maxWidth: isWide ? nil : .infinity)
        }
        .simultaneousGesture(TapGesture().onEnded { SiriLearning.continuedWatching() })
        .actionButtonStyle(prominent: .metubeRed)
    }

    /// `goesBack`: with room for the one before too (on the Mac, where nothing's dragged with a finger).
    private func others(goesBack: Bool) -> some View {
        GlassEffectContainer(spacing: 4) {
            HStack(spacing: 10) {
                WatchLaterButton(video: record.summary).help("Save to Watch Later")
                if place != nil {
                    #if os(macOS)
                    if goesBack { Button("Previous", systemImage: "chevron.left") { step(-1) }.help("Back in the stack") }
                    #endif
                    Button("Next", systemImage: "chevron.right") { step(1) }.help("Next in the stack")
                }
            }
            .buttonStyle(RoundGlassStyle())
        }
    }
}

private struct StackTitle: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let record: WatchRecord
    let place: String?
    let isWide: Bool
    let isRoomy: Bool
    @Environment(\.channelAvatars) private var avatars

    var body: some View {
        VStack(alignment: .leading, spacing: isWide ? 14 : 6) {
            Text([remaining, place].compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.muted)
            Text(record.summary.displayTitle)
                #if os(macOS)
                .font(.system(size: isRoomy ? 31 : 25, weight: .bold))
                #else
                .font(isWide ? .largeTitle.weight(.bold) : .title2.weight(.bold))
                #endif
                .tracking(-0.6)
                .lineLimit(isWide ? 3 : 2)
                .minimumScaleFactor(isWide ? 0.75 : 1)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: !isWide)
                .accessibilityAddTraits(.isHeader)
            if let author = record.author {
                HStack(spacing: 9) {
                    AvatarView(url: record.channelId.flatMap { avatars[$0] }, name: author, size: 24)
                    Text([author, record.lengthSeconds.map(formatDuration)].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.muted)
                        .lineLimit(typeSize.isAccessibilitySize ? 2 : 1)
                }
            }
            PlayingListNote(videoId: record.videoId).font(.subheadline.weight(.medium)).foregroundStyle(.muted)
        }
        .accessibilityElement(children: .combine)
    }

    private var remaining: String? {
        guard let length = record.lengthSeconds else { return nil }
        return "\(max(1, Int((Double(length) - record.position) / 60))) min left"
    }
}

// MARK: - Dragging

/// Sideways only, so the page still scrolls from anywhere on the stack.
private struct StackDragging: ViewModifier {
    let drag: StackDrag
    let isOn: Bool
    /// How far a card goes before it's let go of for good.
    let far: CGFloat
    let step: (Int) -> Void

    private func ended(_ moved: CGFloat, speed: CGFloat) {
        // (A flick counts as much as a long drag.)
        if moved < -far || (moved < -20 && speed < -500) { step(1) }
        else if moved > far || (moved > 20 && speed > 500) { step(-1) }
        else { withAnimation(.soft) { drag.offset = 0 } }
    }

    func body(content: Content) -> some View {
        #if os(iOS)
        content.gesture(SidewaysPan(isOn: isOn) { drag.offset = $0 } ended: { ended($0, speed: $1) })
        #else
        content.highPriorityGesture(DragGesture(minimumDistance: 6)
            .onChanged { drag.offset = $0.translation.width }
            .onEnded { ended($0.translation.width, speed: $0.velocity.width) }, isEnabled: isOn)
        #endif
    }
}

#if os(iOS)
/// A drag that begins only when it's more sideways than up or down.
private struct SidewaysPan: UIGestureRecognizerRepresentable {
    let isOn: Bool
    let moved: (CGFloat) -> Void
    let ended: (CGFloat, CGFloat) -> Void

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let speed = pan.velocity(in: pan.view)
            return abs(speed.x) > abs(speed.y) * 1.2
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.delegate = context.coordinator
        pan.maximumNumberOfTouches = 1
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) { pan.isEnabled = isOn }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let x = pan.translation(in: pan.view).x
        switch pan.state {
        case .changed: moved(x)
        case .ended: ended(x, pan.velocity(in: pan.view).x)
        case .cancelled, .failed: ended(0, 0)
        default: break
        }
    }
}
#endif
#endif
