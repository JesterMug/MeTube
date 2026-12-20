#if !os(tvOS)
import SwiftUI

/// Inside the player's box, when the video can't play: what's wrong, in a size that fits a phone's
/// 16:9 player, with Try Again and Open in YouTube side by side where they can help.
struct PlaybackProblemView: View {
    let problem: PlaybackProblem
    let videoId: String
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: problem.symbol)
                .font(.title2.weight(.semibold))
                .symbolRenderingMode(.hierarchical)
                .accessibilityHidden(true)
            Text(problem.title)
                .font(.headline)
            Text(problem.message)
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.8))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .minimumScaleFactor(0.9)
            if problem.canRetry || problem.opensOnYouTube {
                // Side by side where they fit, else one above the other: never a label cut short.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { problemButtons }
                    VStack(spacing: 8) { problemButtons }
                }
                .buttonStyle(.glass)
                .controlSize(.regular)
                .font(.footnote.weight(.semibold))
                .padding(.top, 4)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 32)
        .frame(maxWidth: 520)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private var problemButtons: some View {
        if problem.canRetry {
            Button("Try Again", systemImage: "arrow.clockwise", action: retry).noSquish()
        }
        if problem.opensOnYouTube, let url = URL(string: "https://www.youtube.com/watch?v=\(videoId)") {
            Link(destination: url) { Label("Open in YouTube", systemImage: "arrow.up.forward.app").noSquish() }
        }
    }
}
#endif
