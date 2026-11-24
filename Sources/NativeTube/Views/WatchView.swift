import AVKit
import SwiftUI

struct WatchView: View {
    let summary: VideoSummary

    @State private var details: VideoDetails?
    @State private var source: HLSSource?
    @State private var player: AVPlayer?
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ZStack {
                    Rectangle().fill(.black)
                    if let player {
                        PlayerView(player: player)
                    } else if let errorMessage {
                        ContentUnavailableView("Can't play this video", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
                            .foregroundStyle(.white)
                    } else {
                        ProgressView().controlSize(.large).tint(.white)
                    }
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                Text(details?.title ?? summary.title)
                    .font(.title2.weight(.semibold))
                    .textSelection(.enabled)

                HStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.fill").font(.title).foregroundStyle(.secondary)
                    Text(details?.author ?? summary.author ?? "").font(.headline)
                    Spacer()
                    if let views = details?.viewCount {
                        Text("\(views.formatted()) views").foregroundStyle(.secondary)
                    }
                }

                if let description = details?.description, !description.isEmpty {
                    Text(description)
                        .font(.body)
                        .textSelection(.enabled)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            .padding(24)
            .frame(maxWidth: 1280)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(details?.title ?? summary.title)
        .task(id: summary.id) { await load() }
        .onDisappear { player?.pause() }
    }

    private func load() async {
        do {
            let details = try await YouTubeEngine.shared.video(summary.id)
            let source = try HLSSource(details: details)
            let player = AVPlayer(playerItem: source.makePlayerItem())
            self.details = details
            self.source = source  // keeps the resource-loader delegate alive
            self.player = player
            player.play()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// AppKit's AVPlayerView: native controls, Picture in Picture, full screen, AirPlay.
struct PlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.allowsPictureInPicturePlayback = true
        view.showsFullScreenToggleButton = true
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}
