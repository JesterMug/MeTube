#if !os(tvOS)
import SwiftData
import SwiftUI

/// Where a palette choice takes you; RootView carries it out.
enum PaletteAction: Hashable {
    case tab(AppTab)
    case feedGroup(String)
    case route(Route)
    case search(String)
}

/// ⌘K: type to jump to a tab, playlist, group, channel or recent video, or search YouTube.
/// Arrow keys move the selection, Return opens it, Escape closes.
struct CommandPalette: View {
    let perform: (PaletteAction) -> Void
    @Environment(\.dismiss) private var dismiss
    @Query(filter: Subscription.inProfile, sort: \Subscription.name) private var subscriptions: [Subscription]
    @Query(filter: Playlist.inProfile, sort: \Playlist.name) private var playlists: [Playlist]
    @Query(filter: ChannelGroup.inProfile, sort: \ChannelGroup.name) private var groups: [ChannelGroup]
    @Environment(\.modelContext) private var context
    /// The few recent videos that match what's typed, asked of the library as you type (not the whole
    /// history loaded to filter here).
    @State private var recentVideos: [WatchRecord] = []
    @State private var query = ""
    @State private var selection = 0
    @FocusState private var fieldFocused: Bool

    struct Item: Identifiable {
        let id: String
        let title: String
        let subtitle: String?
        let symbol: String
        let action: PaletteAction
    }

    private var items: [Item] {
        let q = query.trimmingCharacters(in: .whitespaces)
        func matches(_ text: String) -> Bool { q.isEmpty || text.localizedStandardContains(q) }
        var result: [Item] = []
        if !q.isEmpty {
            result.append(Item(id: "search", title: "Search YouTube for “\(q)”", subtitle: nil, symbol: "magnifyingglass", action: .search(q)))
        }
        let places: [(String, String, AppTab)] = {
            #if os(macOS)
            return [("Home", "play.square.stack", .feed), ("Watch Later", "clock", .watchLater), ("Liked Videos", "hand.thumbsup", .liked), ("History", "clock.arrow.circlepath", .history)]
            #else
            return [("Home", "play.square.stack", .feed), ("Library", "books.vertical", .library), ("Channels", "person.2", .channels)]
            #endif
        }()
        for (title, symbol, tab) in places where matches(title) {
            result.append(Item(id: "tab-\(title)", title: title, subtitle: nil, symbol: symbol, action: .tab(tab)))
        }
        #if os(iOS)
        if matches("Settings") {
            result.append(Item(id: "settings", title: "Settings", subtitle: nil, symbol: "gearshape", action: .route(.settings)))
        }
        #endif
        for list in playlists where !list.isBuiltIn && matches(list.name) {
            #if os(macOS)
            let action = PaletteAction.tab(.playlist(list.playlistId))
            #else
            let action = PaletteAction.route(.playlist(list.playlistId))
            #endif
            result.append(Item(id: "pl-\(list.playlistId)", title: list.name, subtitle: "Playlist", symbol: "list.and.film", action: action))
        }
        for group in groups where matches(group.name) {
            result.append(Item(id: "gr-\(group.groupId)", title: group.name, subtitle: "Group · \(group.channelIds.count) channels", symbol: "folder", action: .feedGroup(group.groupId)))
        }
        for sub in subscriptions where !q.isEmpty && matches(sub.name) {
            #if os(macOS)
            let action = PaletteAction.tab(.channel(sub.channelId))
            #else
            let action = PaletteAction.route(.channel(id: sub.channelId, name: sub.name))
            #endif
            result.append(Item(id: "ch-\(sub.channelId)", title: sub.name, subtitle: "Channel", symbol: "person.crop.circle", action: action))
        }
        for record in recentVideos {
            result.append(Item(id: "v-\(record.videoId)", title: record.title, subtitle: record.author, symbol: "play.rectangle", action: .route(.video(record.summary))))
        }
        // (Each once: a row's place in the list is known by what it is.)
        var seen = Set<String>()
        return Array(result.filter { seen.insert($0.id).inserted }.prefix(40))
    }

    var body: some View {
        let list = items
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.muted)
                TextField("Go to channel, playlist, group, video, or search YouTube", text: $query)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($fieldFocused)
                    .onSubmit { activate(list) }
            }
            .padding(16)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    // A plain stack: results are capped, and LazyVStack left stale rows behind while filtering.
                    VStack(spacing: 2) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { index, item in
                            Button { finish(item.action) } label: { row(item, selected: index == selection) }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(index == selection ? .isSelected : [])
                                .id(index)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: selection) { _, value in proxy.scrollTo(value) }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 620, minHeight: 360, idealHeight: 440)
        #endif
        .onAppear {
            fieldFocused = true
            #if DEBUG
            if let demo = DemoLaunch.value("--demo-palette") { query = demo }
            #endif
        }
        .onChange(of: query) { selection = 0 }
        .task(id: query) {
            // (Typing: asked of the library once it pauses, not for every letter.)
            if !query.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            recentVideos = fetchRecent()
        }
        .onKeyPress(.downArrow) { selection = min(selection + 1, max(list.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { selection = max(selection - 1, 0); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
    }

    /// The five videos watched last, or the eight most recent whose titles match what's typed.
    private func fetchRecent() -> [WatchRecord] {
        let q = query.trimmingCharacters(in: .whitespaces)
        let profile = Profiles.currentId
        var descriptor = FetchDescriptor<WatchRecord>(
            predicate: q.isEmpty ? #Predicate { $0.profileId == profile }
                                 : #Predicate { $0.profileId == profile && $0.title.localizedStandardContains(q) },
            sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        descriptor.fetchLimit = q.isEmpty ? 5 : 8
        return (try? context.fetch(descriptor)) ?? []
    }

    private func row(_ item: Item, selected: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.symbol).frame(width: 22).foregroundStyle(selected ? .white : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).lineLimit(1)
                if let subtitle = item.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(selected ? .white.opacity(0.8) : .secondary).lineLimit(1)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .foregroundStyle(selected ? .white : .primary)
        .background(selected ? Color.accentFill : .clear, in: .rect(cornerRadius: 8))
        .contentShape(Rectangle())
    }

    private func activate(_ list: [Item]) {
        guard list.indices.contains(selection) else { return }
        finish(list[selection].action)
    }

    private func finish(_ action: PaletteAction) {
        dismiss()
        perform(action)
    }
}
#endif
