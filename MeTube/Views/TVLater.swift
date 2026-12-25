#if os(tvOS)
import SwiftUI

/// Watch Later on Apple TV: the dial on the left, turned with the remote, and what fits on the right.
struct TVLaterPage<Options: View>: View {
    @Binding var minutes: Int?
    let fan: [VideoSummary]
    let summary: String
    let strip: [LengthStrip.Item]
    let fitting: Set<String>?
    let playTitle: String
    let videos: [VideoSummary]
    let progress: [String: Double]
    let play: (_ shuffled: Bool) -> Void
    let pick: () -> Void
    @ViewBuilder let options: Options

    @FocusState private var onPlay: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(alignment: .top, spacing: 96) {
            // (No lengths known yet: nothing to turn it for.)
            if !strip.isEmpty { TVDial(minutes: $minutes) { onPlay = true }.padding(.top, 130) }
            ScrollView {
                VStack(alignment: .leading, spacing: 38) {
                    HStack(spacing: 66) {
                        PictureFan(videos: fan, width: 380)
                        Text(summary).tvFont(41, weight: .bold, like: .title3, most: 1.4).tracking(-0.8).lineLimit(3)
                            .contentTransition(.numericText())
                            .accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                    }
                    if strip.count > 1 { LengthStrip(items: strip, lit: fitting, height: 104) { _ in } }
                    TVButtonRow(spacing: 22) {
                        Button { play(false) } label: { Label(playTitle, systemImage: "play.fill").lineLimit(1).fixedSize().contentTransition(.numericText()) }
                            .actionButtonStyle(prominent: .metubeRed)
                            .focused($onPlay)
                        Group {
                            Button("Shuffle", systemImage: "shuffle") { play(true) }
                            Button("Pick for Me", systemImage: "wand.and.stars", action: pick)
                            options
                        }
                        .buttonStyle(TVActionButtonStyle(round: true))
                    }
                    .reachableRow()
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 34, alignment: .top), count: typeSize.isAccessibilitySize ? 2 : 3), alignment: .leading, spacing: 44) {
                        ForEach(videos) { video in
                            VideoCard(video: video, progress: progress[video.id]).opacity(fitting?.contains(video.id) == false ? 0.42 : 1)
                        }
                    }
                    .focusSection()
                }
                .padding(.top, 72)
                .padding(.bottom, 90)
                .animation(.soft, value: fitting)
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
        }
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// How long have you got? Left and right turn it five minutes at a time. Down, or a press, goes on to Play.
struct TVDial: View {
    @Binding var minutes: Int?
    let done: () -> Void

    @State private var isOn = false
    @State private var isPressed = false
    /// Just under it, where a move down lands on its way to Play.
    @FocusState private var isBelow: Bool

    var body: some View {
        VStack(spacing: 28) {
            Text("How long have you got?").font(.callout.weight(.semibold)).foregroundStyle(.muted)
            DialFace(minutes: minutes, size: 470)
        }
        .padding(.top, 44).padding(.bottom, 40)
        .frame(width: 600)
        .accessibilityHidden(true)
        .background(.white.opacity(isOn ? 0.18 : 0.08), in: .rect(cornerRadius: 63, style: .continuous))
        .scaleEffect(isPressed ? 0.98 : isOn ? 1.025 : 1)
        .animation(.press, value: isOn)
        .animation(.press, value: isPressed)
        .overlay { DialRemote(minutes: $minutes, isOn: $isOn, isPressed: $isPressed, done: done) }
        .overlay(alignment: .bottom) {
            // (Only for a move made from the dial, so nothing coming from elsewhere on the page lands here.)
            Color.clear.frame(width: 520, height: 12).focusable(isOn).focused($isBelow).offset(y: 26).accessibilityHidden(true)
        }
        .onChange(of: isBelow) { _, isBelow in if isBelow { done() } }
    }
}

/// The remote, for the dial: one unseen column for each of its steps, side by side, so moving across them turns it as fast
/// as the hand goes. From elsewhere only the column of the time that's set can be reached, so coming to it changes nothing.
private struct DialRemote: UIViewRepresentable {
    @Binding var minutes: Int?
    @Binding var isOn: Bool
    @Binding var isPressed: Bool
    let done: () -> Void

    func makeUIView(context: Context) -> Remote { Remote() }

    func updateUIView(_ remote: Remote, context: Context) {
        remote.place = DialStep.place(of: minutes)
        remote.turned = { minutes = DialStep.minutes(at: $0) }
        remote.focusChanged = { if isOn != $0 { isOn = $0 } }
        remote.pressChanged = { isPressed = $0 }
        remote.done = done
    }

    final class Remote: UIView {
        var place = 1
        var turned: (Int) -> Void = { _ in }
        var focusChanged: (Bool) -> Void = { _ in }
        var pressChanged: (Bool) -> Void = { _ in }
        var done: () -> Void = {}
        private var columns: [Column] = []
        private var turnedAt = Date.distantPast
        fileprivate var isIn = false
        /// More columns at each end than there are steps: a quick run of moves stops there rather than going on past it.
        private static let spare = 3

        override init(frame: CGRect) {
            super.init(frame: frame)
            for index in (1 - Self.spare)...(DialStep.count + Self.spare) {
                let column = Column(place: min(max(index, 1), DialStep.count), isSpare: !(1...DialStep.count).contains(index))
                column.remote = self
                columns.append(column)
                addSubview(column)
            }
        }

        required init?(coder: NSCoder) { nil }

        override func layoutSubviews() {
            super.layoutSubviews()
            let width = bounds.width / CGFloat(columns.count)
            for (index, column) in columns.enumerated() { column.frame = CGRect(x: width * CGFloat(index), y: 0, width: width, height: bounds.height) }
        }

        fileprivate func canFocus(_ column: Column) -> Bool {
            guard isIn else { return !column.isSpare && column.place == place }
            return !column.isSpare || column.isFocused || Date.now.timeIntervalSince(turnedAt) < 0.5
        }

        fileprivate func focused(_ column: Column) {
            if !isIn { isIn = true; focusChanged(true) }
            guard column.place != place else { return }
            place = column.place
            turnedAt = .now
            turned(place)
        }

        fileprivate func left(for next: UIView?) {
            guard !(next is Column) else { return }
            isIn = false
            focusChanged(false)
        }
    }

    final class Column: UIView {
        let place: Int
        let isSpare: Bool
        weak var remote: Remote?

        init(place: Int, isSpare: Bool) {
            self.place = place
            self.isSpare = isSpare
            super.init(frame: .zero)
            isAccessibilityElement = true
            // (The time first: it's all that's worth hearing at each step.)
            accessibilityLabel = DialStep.minutes(at: place).map { "\($0) minutes" } ?? "Any length"
            accessibilityHint = "How long have you got? Left and right to change"
            accessibilityTraits = .button
        }

        required init?(coder: NSCoder) { nil }

        override var canBecomeFocused: Bool { remote?.canFocus(self) ?? false }

        override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
            super.didUpdateFocus(in: context, with: coordinator)
            if context.nextFocusedView === self { remote?.focused(self) } else if context.previouslyFocusedView === self { remote?.left(for: context.nextFocusedView) }
        }

        override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            guard presses.contains(where: { $0.type == .select }) else { return super.pressesBegan(presses, with: event) }
            remote?.pressChanged(true)
        }

        override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            guard presses.contains(where: { $0.type == .select }) else { return super.pressesEnded(presses, with: event) }
            remote?.pressChanged(false)
            remote?.done()
        }

        override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
            remote?.pressChanged(false)
            super.pressesCancelled(presses, with: event)
        }

        override func accessibilityActivate() -> Bool { remote?.done(); return true }
    }
}
#endif
