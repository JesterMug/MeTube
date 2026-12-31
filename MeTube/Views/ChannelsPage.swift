#if !os(tvOS)
import SwiftData
import SwiftUI

/// The Mac's and iPad's Channels: the ones with something new big and ringed at the top, the rest under them, and the page in
/// the light of the one pointed at.
struct ChannelWall: View {
    let subscriptions: [Subscription]
    let query: String

    @Environment(FeedModel.self) private var feed
    @Environment(\.watchProgress) private var progress
    @Query(filter: ChannelGroup.inProfile, sort: \ChannelGroup.name) private var groups: [ChannelGroup]
    @State private var groupId = ""
    @State private var pointed = PointedChannel()
    @State private var editingGroups = false

    private var shown: [Subscription] {
        // (A search is through all of them.)
        let group = query.isEmpty ? groups.first { $0.groupId == groupId }.map { Set($0.channelIds) } : nil
        return subscriptions.filter { sub in
            (group?.contains(sub.channelId) ?? true) && (query.isEmpty || sub.name.localizedStandardContains(query))
        }
    }

    var body: some View {
        let shown = shown, fresh = ChannelNews.fresh(in: feed.videos, progress: progress)
        let new = shown.filter { fresh.contains($0.channelId) }, rest = shown.filter { !fresh.contains($0.channelId) }
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .lastTextBaseline, spacing: 18) {
                    Text("Channels")
                        #if os(macOS)
                        .font(.system(size: 44, weight: .bold)).tracking(-1.2)
                        #else
                        .font(.largeTitle.weight(.bold)).tracking(-0.8)
                        #endif
                        .lineLimit(1).fixedSize()
                        .accessibilityAddTraits(.isHeader)
                    ChannelWallLine(pointed: pointed, subscriptions: subscriptions, shown: shown.count, new: new.count)
                }
                if query.isEmpty { GroupChips(groups: groups, groupId: $groupId) { editingGroups = true } }
                if shown.isEmpty {
                    EmptyPage(query.isEmpty ? "No Channels in This Group" : "No Results for “\(query)”", symbol: query.isEmpty ? "folder" : "magnifyingglass",
                              query.isEmpty ? "Add some with Edit Groups." : "Check the spelling, or try another name.")
                        .frame(maxWidth: .infinity, minHeight: 300)
                }
                if !new.isEmpty { bubbles(new, size: 134, isNew: true) }
                if !rest.isEmpty { bubbles(rest, size: 92, isNew: false) }
            }
            .padding(.horizontal, Layout.sidePadding).padding(.top, 14).padding(.bottom, Layout.pagePadding)
        }
        .houseLights(.picture(pointed.lit ?? new.first?.avatarURL ?? subscriptions.first?.avatarURL))
        .sheet(isPresented: $editingGroups.clearOfVideo()) { GroupsEditor(startsNewGroup: groups.isEmpty) }
        .feels(.tick, trigger: groupId)
    }

    private func bubbles(_ channels: [Subscription], size: CGFloat, isNew: Bool) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 144, maximum: 190), spacing: 14, alignment: .top)], spacing: 24) {
            ForEach(channels) { sub in
                NavigationLink(value: Route.channel(id: sub.channelId, name: sub.name)) {
                    VStack(spacing: 12) {
                        ChannelBubble(sub: sub, size: size, isNew: isNew)
                        Text(sub.name).font(.callout.weight(.semibold)).lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(.rect)
                }
                .buttonStyle(BubbleStyle())
                .onHover { over in if over { pointed.id = sub.channelId } else if pointed.id == sub.channelId { pointed.id = nil } }
                .contextMenu { UnsubscribeButton(sub) }
                .accessibilityLabel(isNew ? "\(sub.name), new videos" : sub.name)
                .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
        }
    }
}

/// The channel under the pointer. (Apart from the wall, which isn't drawn again as the pointer passes over it.)
@MainActor @Observable
private final class PointedChannel {
    var id: String?
    /// The picture lighting the page.
    var lit: String?
}

/// How many channels there are, or what the one pointed at last posted.
private struct ChannelWallLine: View {
    let pointed: PointedChannel
    let subscriptions: [Subscription]
    let shown: Int
    let new: Int
    @Environment(FeedModel.self) private var feed

    /// (Looked up, not kept: one unsubscribed from while it's pointed at can't be read.)
    private var named: Subscription? { pointed.id.flatMap { id in subscriptions.first { $0.channelId == id } } }

    private var words: String {
        if let named {
            guard let video = feed.videos.first(where: { $0.channelId == named.channelId }) else { return "\(named.name), nothing lately" }
            return [video.displayTitle, video.age].compactMap { $0 }.joined(separator: ", ")
        }
        return (shown == 1 ? "1 channel" : "\(shown) channels") + (new > 0 ? ", \(new) with something new" : "")
    }

    var body: some View {
        Text(words).font(.subheadline).foregroundStyle(.muted).lineLimit(1).contentTransition(.opacity)
            .animation(.press, value: pointed.id)
            // (Once the pointer rests: passing over a row of them would send the light through every colour.)
            .task(id: pointed.id) {
                try? await Task.sleep(for: .milliseconds(180))
                guard !Task.isCancelled, let picture = named?.avatarURL else { return }
                pointed.lit = picture
            }
    }
}

/// A channel's picture, with a ring where there's something new.
struct ChannelBubble: View {
    let sub: Subscription
    let size: CGFloat
    let isNew: Bool

    var body: some View {
        AvatarView(url: sub.avatarURL, name: sub.name, size: isNew ? size - 14 : size).onScreenItem(channel: sub.channelId)
            .padding(isNew ? 7 : 0)
            .overlay { if isNew { Circle().strokeBorder(Color.metubeRed, lineWidth: size > 100 ? 3 : 2.5) } }
    }
}

/// All, each group, and a way to change them.
struct GroupChips: View {
    let groups: [ChannelGroup]
    @Binding var groupId: String
    let edit: () -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                if !groups.isEmpty {
                    chip("All", isOn: !groups.contains { $0.groupId == groupId }) { groupId = "" }
                    ForEach(groups) { group in chip(group.name, isOn: groupId == group.groupId) { groupId = group.groupId } }
                }
                Button(action: edit) { ChipLabel(title: groups.isEmpty ? "New Group" : "", symbol: groups.isEmpty ? "folder.badge.plus" : "pencil") }
                    .chipButton()
                    .accessibilityLabel(groups.isEmpty ? "New Group" : "Edit Groups")
                    .help(groups.isEmpty ? "Make a group of channels" : "Edit the groups")
            }
        }
        .scrollIndicators(.hidden)
        .shelfScrolling()
    }

    private func chip(_ name: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button { withAnimation(.soft, action) } label: { ChipLabel(title: name, selected: isOn) }
            .chipButton()
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

#if os(iOS)
/// The letters down the side of iPhone's Channels: slide along them, and the one under the finger stands out large.
struct LetterSlider: View {
    let letters: [String]
    let go: (String) -> Void
    @State private var at: Int?
    /// Under a finger, rather than stepped through with VoiceOver.
    @State private var isSliding = false
    @State private var height: CGFloat = 1

    var body: some View {
        VStack(spacing: 0) {
            ForEach(letters.enumerated(), id: \.element) { place, letter in
                let near = isSliding ? at.map { max(0, 1 - abs(CGFloat(place - $0)) / 3) } ?? 0 : 0
                Text(letter)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(at == place ? AnyShapeStyle(.primary) : AnyShapeStyle(.muted))
                    .scaleEffect(1 + 0.5 * near)
                    .offset(x: -18 * near)
                    .frame(width: 30)
                    .frame(maxHeight: 26)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = max(1, $0) }
        .animation(.pop, value: at)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { touch in
                isSliding = true
                let place = max(0, min(letters.count - 1, Int(touch.location.y / height * CGFloat(letters.count))))
                guard place != at else { return }
                at = place
                go(letters[place])
            }
            .onEnded { _ in at = nil; isSliding = false })
        .overlay(alignment: .top) {
            if let at, isSliding, letters.indices.contains(at) {
                Text(letters[at])
                    .font(.system(size: 34, weight: .bold))
                    .frame(width: 72, height: 72)
                    .glassEffect(.regular, in: .circle)
                    .offset(x: -74, y: height * (CGFloat(at) + 0.5) / CGFloat(letters.count) - 36)
                    .fixedSize()
                    .glassEffectTransition(.materialize)
                    .allowsHitTesting(false)
            }
        }
        .feels(.tick, trigger: at)
        .accessibilityElement()
        .accessibilityLabel("Jump to a letter")
        .accessibilityValue(at.flatMap { letters.indices.contains($0) ? letters[$0] : nil } ?? "")
        .accessibilityAdjustableAction { direction in
            let next = (at ?? -1) + (direction == .increment ? 1 : -1)
            guard letters.indices.contains(next) else { return }
            at = next
            go(letters[next])
        }
    }
}
#endif
#endif
