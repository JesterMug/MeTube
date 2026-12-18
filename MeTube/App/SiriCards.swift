// The cards Siri shows for KoTube's own things (iOS, iPadOS and macOS 27.3): a video, a playlist and a
// channel. The system draws each card ahead of time and keeps the picture, so a card is made of what
// the entity already holds: words and a symbol, no thumbnail fetched from the network.
#if compiler(>=6.4.4) && (os(iOS) || os(macOS))
import AppIntents
import SwiftUI

/// One card's layout: a symbol on KoTube's red, the name, a line beneath, and its buttons.
private struct EntityCard<Actions: View>: View {
    let symbol: String
    let headline: String
    var detail: String? = nil
    let isCompact: Bool
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Color(red: 1.0, green: 0.27, blue: 0.23), in: .rect(cornerRadius: 11, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(headline).font(.headline).lineLimit(isCompact ? 1 : 3)
                    if let detail, !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
            }
            if !isCompact {
                HStack(spacing: 10) { actions }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
            }
        }
        .padding(16)
    }
}

@available(iOS 27.3, macOS 27.3, *)
extension VideoEntity: SnippetRepresentableEntity {
    static var snippet: some Snippet {
        CardSnippet(supportedFamilies: [.compact, .standard]) { video, context in
            EntityCard(symbol: "play.rectangle.fill", headline: video.title, detail: video.author, isCompact: context.family == .compact) {
                Button(intent: SiriCardIntents.play(video)) { Label("Play", systemImage: "play.fill") }
                    .tint(Color(red: 1.0, green: 0.27, blue: 0.23))
                Button(intent: SiriCardIntents.watchLater(video)) { Label("Watch Later", systemImage: "clock") }
            }
        }
    }
}

@available(iOS 27.3, macOS 27.3, *)
extension PlaylistEntity: SnippetRepresentableEntity {
    static var snippet: some Snippet {
        CardSnippet(supportedFamilies: [.compact, .standard]) { list, context in
            EntityCard(symbol: "list.and.film", headline: list.name, detail: videoCount(list.count), isCompact: context.family == .compact) {
                Button(intent: SiriCardIntents.play(list, shuffled: false)) { Label("Play", systemImage: "play.fill") }
                    .tint(Color(red: 1.0, green: 0.27, blue: 0.23))
                Button(intent: SiriCardIntents.play(list, shuffled: true)) { Label("Shuffle", systemImage: "shuffle") }
            }
        }
    }
}

@available(iOS 27.3, macOS 27.3, *)
extension ChannelEntity: SnippetRepresentableEntity {
    static var snippet: some Snippet {
        CardSnippet(supportedFamilies: [.compact, .standard]) { channel, context in
            EntityCard(symbol: "person.crop.rectangle.fill", headline: channel.name, detail: "Channel", isCompact: context.family == .compact) {
                Button(intent: SiriCardIntents.newest(channel)) { Label("Play Newest", systemImage: "play.fill") }
                    .tint(Color(red: 1.0, green: 0.27, blue: 0.23))
                Button(intent: SiriCardIntents.open(channel)) { Label("Open", systemImage: "arrow.up.forward.app") }
            }
        }
    }
}

/// The actions behind the cards' buttons: the same ones Siri and Shortcuts run.
enum SiriCardIntents {
    static func play(_ video: VideoEntity) -> PlayVideoIntent {
        let intent = PlayVideoIntent()
        intent.target = video
        return intent
    }

    static func watchLater(_ video: VideoEntity) -> AddVideoToPlaylistIntent {
        let intent = AddVideoToPlaylistIntent()
        intent.video = video
        intent.playlist = PlaylistEntity(id: Playlist.watchLaterId, name: "Watch Later", count: 0)
        return intent
    }

    static func play(_ list: PlaylistEntity, shuffled: Bool) -> PlayPlaylistIntent {
        let intent = PlayPlaylistIntent()
        intent.playlist = list
        intent.shuffle = shuffled
        return intent
    }

    static func newest(_ channel: ChannelEntity) -> PlayNewestFromChannelIntent {
        let intent = PlayNewestFromChannelIntent()
        intent.channel = channel
        return intent
    }

    static func open(_ channel: ChannelEntity) -> OpenChannelIntent {
        let intent = OpenChannelIntent()
        intent.target = channel
        return intent
    }
}
#endif
