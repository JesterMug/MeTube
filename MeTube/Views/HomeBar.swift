#if !os(tvOS)
import SwiftData
import SwiftUI

/// Under the stack: what the timeline shows (everything, what's unwatched, a group) and the channels with something
/// new. One line where there's room, two where there isn't.
struct HomeBar: View {
    let subscriptions: [Subscription]
    let videos: [VideoSummary]
    let watched: Set<String>
    let onEditGroups: () -> Void

    var body: some View {
        #if os(macOS)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 20) {
                HomeChips(onEditGroups: onEditGroups).fixedSize()
                bubbles.frame(minWidth: 260, idealWidth: 330, maxWidth: .infinity)
            }
            VStack(alignment: .leading, spacing: 14) {
                ScrollView(.horizontal) { HomeChips(onEditGroups: onEditGroups) }.scrollIndicators(.hidden)
                bubbles
            }
        }
        #else
        bubbles
        #endif
    }

    private var bubbles: some View { ChannelBubbles(subscriptions: subscriptions, videos: videos, watched: watched) }
}

/// All, Unwatched, each group, and a way to change the groups.
struct HomeChips: View {
    let onEditGroups: () -> Void
    @Query(filter: ChannelGroup.inProfile, sort: \ChannelGroup.name) private var groups: [ChannelGroup]
    private let filters = FeedFilters.shared

    private var group: ChannelGroup? { groups.first { $0.groupId == filters.groupId } }

    var body: some View {
        HStack(spacing: 8) {
            chip("All", isOn: group == nil && !filters.hideWatched && filters.channelId == nil) {
                filters.groupId = ""; filters.hideWatched = false; filters.channelId = nil
            }
            // (With a group or a channel too: what's unwatched in it.)
            chip("Unwatched", isOn: filters.hideWatched) { filters.hideWatched.toggle() }
            ForEach(groups) { group in
                chip(group.name, isOn: filters.groupId == group.groupId) {
                    filters.groupId = filters.groupId == group.groupId ? "" : group.groupId
                    filters.channelId = nil
                }
            }
            Button(action: onEditGroups) { ChipLabel(symbol: groups.isEmpty ? "folder.badge.plus" : "pencil") }
                .chipButton()
                .accessibilityLabel(groups.isEmpty ? "New Group" : "Edit Groups")
                .help(groups.isEmpty ? "Make a group of channels" : "Edit the groups")
        }
        .feels(.tick, trigger: filters.groupId)
        .feels(.tick, trigger: filters.hideWatched)
    }

    private func chip(_ title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.soft, action)
        } label: { ChipLabel(title: title, selected: isOn) }
            .chipButton()
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The channels you follow, the latest to post first, with a ring round those with something new. One pressed shows
/// its videos in the timeline, and pressed again, everyone's.
struct ChannelBubbles: View {
    let subscriptions: [Subscription]
    let videos: [VideoSummary]
    let watched: Set<String>
    private let filters = FeedFilters.shared

    #if os(macOS)
    static let size: CGFloat = 44, gap: CGFloat = 6, room: CGFloat = 4, line: CGFloat = 2.2
    #else
    static let size: CGFloat = 60, gap: CGFloat = 10, room: CGFloat = 5, line: CGFloat = 2.5
    #endif

    var body: some View {
        // (Worked out once for the row, not for each picture in it.)
        let fresh = fresh, posted = Set(videos.compactMap(\.channelId))
        ScrollView(.horizontal) {
            LazyHStack(spacing: Self.gap) {
                ForEach(ordered) { sub in
                    let isNew = fresh.contains(sub.channelId), isPicked = filters.channelId == sub.channelId
                    Button {
                        // (Nothing of its own in the timeline: its page has the rest.)
                        guard posted.contains(sub.channelId) else { return open(sub) }
                        withAnimation(.soft) {
                            filters.channelId = isPicked ? nil : sub.channelId
                            filters.groupId = ""
                        }
                    } label: {
                        AvatarView(url: sub.avatarURL, name: sub.name, size: Self.size - 2 * Self.room).onScreenItem(channel: sub.channelId)
                            .padding(Self.room)
                            .overlay {
                                Circle().strokeBorder(isPicked ? AnyShapeStyle(.primary)
                                                      : isNew && filters.channelId == nil ? AnyShapeStyle(Color.metubeRed) : AnyShapeStyle(.primary.opacity(0.16)),
                                                      lineWidth: Self.line)
                            }
                            .contentShape(.circle)
                    }
                    .buttonStyle(BubbleStyle())
                    .contextMenu { Button("Go to Channel", systemImage: "person.crop.circle") { open(sub) } }
                    .help(sub.name)
                    .accessibilityLabel(isNew ? "\(sub.name), new videos" : sub.name)
                    .accessibilityAddTraits(isPicked ? .isSelected : [])
                }
            }
            .padding(.vertical, 6)
        }
        .scrollIndicators(.hidden)
        #if os(macOS)
        .defaultScrollAnchor(.trailing, for: .alignment)
        #else
        .shelfScrolling()
        #endif
        .frame(height: Self.size + 12)
        .feels(.tick, trigger: filters.channelId)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Your Channels")
    }

    private func open(_ sub: Subscription) { DeepLinkRouter.shared.open(.channel(id: sub.channelId, name: sub.name)) }

    /// Channels with an unwatched upload in the last 24 hours.
    private var fresh: Set<String> {
        let cutoff = Date.now.addingTimeInterval(-86_400)
        return Set(videos.filter { ($0.publishedDate ?? .distantPast) > cutoff && !watched.contains($0.id) }.compactMap(\.channelId))
    }

    /// Most recent uploader first; channels without recent uploads keep alphabetical order after them.
    private var ordered: [Subscription] {
        var rank: [String: Int] = [:]
        for (index, video) in videos.enumerated() {
            if let id = video.channelId, rank[id] == nil { rank[id] = index }
        }
        return subscriptions.sorted { (rank[$0.channelId] ?? .max, $0.name) < (rank[$1.channelId] ?? .max, $1.name) }
    }
}

struct BubbleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Bubble(label: configuration.label, isPressed: configuration.isPressed) }

    private struct Bubble<Label: View>: View {
        let label: Label
        let isPressed: Bool
        @State private var isOver = false

        var body: some View {
            label
                .scaleEffect(isPressed ? 0.93 : isOver ? 1.1 : 1)
                .animation(.pop, value: isPressed)
                .animation(.pop, value: isOver)
                .onHover { isOver = $0 }
        }
    }
}

/// Whose videos the timeline is showing, with the way to its page and back to everyone's.
struct PickedChannel: View {
    let channel: Subscription
    let count: Int

    var body: some View {
        HStack(spacing: 14) {
            AvatarView(url: channel.avatarURL, name: channel.name, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(channel.name).sectionTitle().lineLimit(1)
                Text(count == 1 ? "1 recent video" : "\(count) recent videos").font(.subheadline).foregroundStyle(.muted)
            }
            Spacer(minLength: 8)
            NavigationLink(value: Route.channel(id: channel.channelId, name: channel.name)) {
                Text("Go to Channel").lineLimit(1).fixedSize()
            }
            .actionButtonStyle()
            Button("Show All Channels", systemImage: "xmark") { withAnimation(.soft) { FeedFilters.shared.channelId = nil } }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.circle)
                .actionButtonStyle()
                .help("Show every channel")
        }
        .transition(.opacity.combined(with: .offset(y: 8)))
    }
}
#endif
