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
            ContentUnavailableView {
                Label("Your Library Isn't Syncing", systemImage: "exclamationmark.icloud")
            } description: {
                Text(cloud.summary)
            } actions: {
                Button("Check Again") { Task { await cloud.checkAccount() } }
            }
        } else {
            ContentUnavailableView {
                Label("Bringing In Your Library", systemImage: "icloud.and.arrow.down")
                    .symbolEffect(.pulse, options: .repeating)
            } description: {
                Text("Your channels, playlists and history are coming from iCloud. The first time on a new device can take a few minutes.")
            } actions: {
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

/// The welcome on a new device: the library coming back from iCloud as it arrives, and when it's all
/// there (or why it can't come).
struct WelcomeLibraryCard: View {
    /// How much of the library is here, for the title and the buttons around the card.
    @Binding var found: LibraryCount
    @Environment(\.modelContext) private var context
    private var cloud: CloudStatus { .shared }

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

    /// Everything iCloud had has been brought in, as far as can be told: an import has worked and
    /// none is running.
    private var done: Bool { cloud.filled && !cloud.busy }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Group {
                if cloud.needsAttention {
                    Image(systemName: "exclamationmark.icloud.fill").foregroundStyle(.orange)
                } else if done {
                    Image(systemName: found.isEmpty ? "icloud.fill" : "checkmark.icloud.fill").foregroundStyle(found.isEmpty ? Color.blue : Color.green)
                } else {
                    Image(systemName: "icloud.and.arrow.down.fill").foregroundStyle(.blue)
                        .symbolEffect(.pulse, options: .repeating)
                }
            }
            .font(.title2)
            .frame(width: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(headline).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.numericText())
                if !done && !cloud.needsAttention {
                    ProgressView().progressViewStyle(.linear).padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .background(.fill.quaternary, in: .rect(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .combine)
        .animation(.smooth, value: found)
        .animation(.smooth, value: done)
        .task {
            // Counted every second while it shows: a count is a quick question, and the numbers rise
            // as iCloud brings the library in.
            while !Task.isCancelled {
                let counted = count()
                if counted != found { found = counted }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var headline: String {
        if cloud.needsAttention { return "Your Library Isn't Syncing" }
        if done { return found.isEmpty ? "Nothing in iCloud Yet" : "Your Library Is Back" }
        return found.isEmpty ? "Looking for Your Library" : "Bringing Back Your Library"
    }

    private var detail: String {
        if cloud.needsAttention { return cloud.summary }
        if done {
            return found.isEmpty ? "What you subscribe to and save syncs to your other devices with iCloud."
                : "From iCloud: \(found.words)."
        }
        return found.isEmpty ? "Checking iCloud for what you saved on your other devices…" : "So far: \(found.words)…"
    }

    private func count() -> LibraryCount { Self.count(in: context) }

    /// How much library there is, across every profile: channels, your own playlists, and History.
    static func count(in context: ModelContext) -> LibraryCount {
        // (By ID: whether a list is built in is worked out from it, and isn't stored to ask about.)
        let watchLater = Playlist.watchLaterId, liked = Playlist.likedId, music = Playlist.musicLibraryId
        let lists = FetchDescriptor<Playlist>(predicate: #Predicate { $0.playlistId != watchLater && $0.playlistId != liked && $0.playlistId != music })
        return LibraryCount(channels: (try? context.fetchCount(FetchDescriptor<Subscription>())) ?? 0,
                            playlists: (try? context.fetchCount(lists)) ?? 0,
                            history: (try? context.fetchCount(FetchDescriptor<WatchRecord>())) ?? 0)
    }
}
