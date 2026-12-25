#if !os(tvOS)
import SwiftUI

/// A mix as a record in its sleeve. While the mix plays, the record stands out of it and turns.
struct RecordSleeve: View {
    let cover: VideoSummary
    let side: CGFloat
    let isPlaying: Bool
    /// Up out of the sleeve (iPhone), rather than out of its side.
    var rises = false

    var body: some View {
        // (Turned by the clock rather than an animation that never ends: with the page away or the mix stopped, nothing runs.)
        let out = isPlaying ? (rises ? 0.34 : 0.56) : (rises ? 0.09 : 0.04)
        ZStack {
            Record(isTurning: isPlaying && !Motion.isReduced)
                .frame(width: side * 0.96, height: side * 0.96)
                .offset(x: rises ? 0 : side * out, y: rises ? -side * out : 0)
                .animation(.flight, value: isPlaying)
            SquareCover(video: cover, side: side, corner: Corner.panel)
                .shadow(color: .black.opacity(0.42), radius: 26, y: 18)
        }
        .frame(width: side, height: side)
        .accessibilityHidden(true)
    }
}

private struct Record: View {
    let isTurning: Bool
    /// How far it had turned when it last stopped, and when it started again.
    @State private var turned = 0.0
    @State private var since: Date?
    private static let seconds = 5.0

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !isTurning)) { time in
            Disc().rotationEffect(.degrees((turned + (since.map { time.date.timeIntervalSince($0) } ?? 0) / Self.seconds * 360).truncatingRemainder(dividingBy: 360)))
        }
        .onChange(of: isTurning, initial: true) { _, turning in
            if turning { since = .now } else if let start = since {
                turned += Date.now.timeIntervalSince(start) / Self.seconds * 360
                since = nil
            }
        }
        // (Its shadow stays still, so it isn't made again as the record turns.)
        .background { Circle().fill(.black).padding(1).shadow(color: .black.opacity(0.4), radius: 18, y: 10) }
    }
}

/// (Apart from its turning, which only turns the picture this draws once.)
private struct Disc: View {
    var body: some View {
        Canvas { context, size in
            let middle = CGPoint(x: size.width / 2, y: size.height / 2), radius = size.width / 2
            func circle(_ part: CGFloat) -> Path { Path(ellipseIn: CGRect(x: middle.x - radius * part, y: middle.y - radius * part, width: radius * part * 2, height: radius * part * 2)) }
            context.fill(circle(1), with: .color(Color(red: 0.137, green: 0.122, blue: 0.16)))
            // The grooves, and the light that catches on them.
            for groove in stride(from: 0.4, to: 0.98, by: 0.026) { context.stroke(circle(groove), with: .color(.white.opacity(0.06)), lineWidth: 0.8) }
            context.fill(circle(1), with: .conicGradient(Gradient(stops: [
                .init(color: .white.opacity(0.17), location: 0), .init(color: .clear, location: 0.12), .init(color: .clear, location: 0.38),
                .init(color: .white.opacity(0.13), location: 0.5), .init(color: .clear, location: 0.62), .init(color: .clear, location: 0.88),
                .init(color: .white.opacity(0.17), location: 1),
            ]), center: middle))
            context.fill(circle(0.35), with: .color(Color(red: 0.91, green: 0.63, blue: 0.42)))
            context.fill(circle(0.05), with: .color(.black))
        }
    }
}
#endif
