import SwiftData
import SwiftUI

/// An empty page's own words, unless iCloud hasn't filled this new library yet: then what iCloud is
/// doing (bringing the library in, or why it can't), since the page is likely empty only for now.
struct LibraryEmptyState<Otherwise: View>: View {
    @ViewBuilder var otherwise: () -> Otherwise
    private var cloud: CloudStatus { .shared }

    var body: some View {
        if cloud.isFilling {
            CloudFillingNotice()
        } else {
            otherwise()
        }
    }
}

/// iCloud's first delivery into a new library, or what's stopping it.
struct CloudFillingNotice: View {
    private var cloud: CloudStatus { .shared }

    var body: some View {
        if cloud.needsAttention {
            EmptyPage("Your Library Isn't Syncing", symbol: "exclamationmark.icloud", cloud.summary) {
                Button("Check Again") { Task { await cloud.checkAccount() } }.actionButtonStyle(prominent: .metubeRed)
            }
        } else {
            EmptyPage("Bringing In Your Library", symbol: "icloud.and.arrow.down",
                      "Your channels, playlists and history are coming from iCloud. The first time on a new device can take a few minutes.") {
                ProgressView()
            }
        }
    }
}

/// One line for a page that already shows part of the library while iCloud is still bringing in the
/// rest the first time.
struct CloudFillingLine: View {
    private var cloud: CloudStatus { .shared }

    var body: some View {
        if cloud.isFilling {
            HStack(spacing: 10) {
                if cloud.needsAttention {
                    Image(systemName: "exclamationmark.icloud").foregroundStyle(.orange)
                } else {
                    ProgressView().controlSize(.small)
                }
                Text(cloud.needsAttention ? cloud.summary : "Bringing in the rest of your library from iCloud…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}

/// How much library there is, across every profile: what iCloud has brought back so far, on a new device.
struct LibraryCount: Equatable {
    var channels = 0, playlists = 0, history = 0
    var isEmpty: Bool { channels + playlists + history == 0 }

    /// "42 channels, 6 playlists and 310 videos in History".
    var words: String {
        var parts: [String] = []
        if channels > 0 { parts.append(channels == 1 ? "1 channel" : "\(channels.formatted()) channels") }
        if playlists > 0 { parts.append(playlists == 1 ? "1 playlist" : "\(playlists.formatted()) playlists") }
        if history > 0 { parts.append(history == 1 ? "1 video in History" : "\(history.formatted()) videos in History") }
        return parts.formatted(.list(type: .and))
    }
}

extension LibraryCount {
    /// Channels, your own playlists, and History.
    @MainActor init(in context: ModelContext) {
        // (By ID: whether a list is built in is worked out from it, and isn't stored to ask about.)
        let watchLater = Playlist.watchLaterId, liked = Playlist.likedId, music = Playlist.musicLibraryId
        let lists = FetchDescriptor<Playlist>(predicate: #Predicate { $0.playlistId != watchLater && $0.playlistId != liked && $0.playlistId != music })
        self.init(channels: (try? context.fetchCount(FetchDescriptor<Subscription>())) ?? 0,
                  playlists: (try? context.fetchCount(lists)) ?? 0,
                  history: (try? context.fetchCount(FetchDescriptor<WatchRecord>())) ?? 0)
    }
}
