#if !os(tvOS)
import Accessibility
import SwiftData
import SwiftUI

/// Where a choice in the finder takes you; RootView carries it out.
enum PaletteAction: Hashable {
    case tab(AppTab)
    case feedGroup(String)
    case route(Route)
    case search(String)
    case settings
}

/// What you type to go somewhere: a page, a playlist, a group, a channel, a video you have, or a search of
/// YouTube. The same list is behind the Mac's search field, on every page, and Go To (⌘K) on iPad.
enum Finder {
    /// Something with a name to go to.
    struct Place: Equatable, Sendable {
        enum Kind: Int, Sendable { case page, playlist, group, channel }
        let id: String
        let name: String
        var detail: String?
        let kind: Kind
        var symbol = "magnifyingglass"
        var picture: String?
        let action: PaletteAction
    }

    /// A video you have, and where.
    struct Have: Equatable, Sendable {
        let video: VideoSummary
        let place: String
    }

    struct Item: Identifiable, Equatable {
        enum Look: Equatable {
            case symbol(String)
            case channel(String?)
            case video(VideoSummary)
        }
        let id: String
        let title: String
        var detail: String?
        let look: Look
        let action: PaletteAction
        /// The heading it's the first under.
        var heading: String?
    }

    /// How well a name answers what's typed: 0 it's the name, 1 it starts the name, 2 it starts one of its words,
    /// 3 it's somewhere in it. Nil: it isn't there. (Capitals and accents don't matter.)
    static func rank(_ name: String, for text: String) -> Int? {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        guard let found = name.range(of: text, options: options) else { return nil }
        if found == name.startIndex..<name.endIndex { return 0 }
        if found.lowerBound == name.startIndex { return 1 }
        var from = found.lowerBound
        while true {
            if !name[name.index(before: from)].isLetter, !name[name.index(before: from)].isNumber { return 2 }
            guard let next = name.range(of: text, options: options, range: name.index(after: from)..<name.endIndex) else { return 3 }
            from = next.lowerBound
        }
    }

    static let mostPlaces = 5, mostVideos = 5, mostSuggestions = 4, mostRecents = 5

    /// The list for `typed`. The first is what Return does: a search of YouTube, unless what's typed is the very
    /// name of something you have. Then what you have, then what YouTube suggests.
    @MainActor static func items(for typed: String, places: [Place], have: [Have], recents: [String], unfinished: [Have], suggestions: [String]) -> [Item] {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        func item(_ place: Place) -> Item {
            Item(id: place.id, title: place.name, detail: place.detail, look: place.kind == .channel ? .channel(place.picture) : .symbol(place.symbol), action: place.action)
        }
        func item(_ have: Have) -> Item {
            Item(id: "v-\(have.video.id)", title: have.video.displayTitle, detail: have.place, look: .video(have.video), action: .route(.video(have.video)))
        }
        var all: [Item] = []
        func add(_ items: [Item], under heading: String?) {
            var seen = Set(all.map(\.id))
            var fresh = items.filter { seen.insert($0.id).inserted }
            guard !fresh.isEmpty else { return }
            fresh[0].heading = heading
            all += fresh
        }
        guard !text.isEmpty else {
            add(recents.prefix(mostRecents).map { Item(id: "r-\($0)", title: $0, look: .symbol("clock.arrow.circlepath"), action: .search($0)) }, under: "Recent")
            add(unfinished.prefix(3).map(item), under: "Pick Up Where You Left Off")
            // Nothing searched or started yet: the pages themselves.
            if all.isEmpty { add(places.filter { $0.kind == .page }.map(item), under: "Go To") }
            return all
        }
        let named = places.enumerated().compactMap { index, place in rank(place.name, for: text).map { (rank: $0, index: index, place: place) } }
            .sorted { ($0.rank, $0.place.kind.rawValue, $0.index) < ($1.rank, $1.place.kind.rawValue, $1.index) }
        let ask = Item(id: "search", title: "Search YouTube for “\(text)”", look: .symbol("magnifyingglass"), action: .search(text))
        if let exact = named.first, exact.rank == 0 { add([item(exact.place), ask], under: nil) } else { add([ask], under: nil) }
        add(named.prefix(mostPlaces).map { item($0.place) }, under: "Go To")
        add(have.prefix(mostVideos).map(item), under: "In Your Library")
        add(suggestions.filter { $0.caseInsensitiveCompare(text) != .orderedSame }.prefix(mostSuggestions)
            .map { Item(id: "s-\($0)", title: $0, look: .symbol("magnifyingglass"), action: .search($0)) }, under: "On YouTube")
        return all
    }

    /// The videos of `have` that answer `text`, the best first: in the title before in the channel's name, and the
    /// start of a word before the middle of one. Each once.
    static func matching(_ text: String, in have: [Have]) -> [Have] {
        var seen = Set<String>()
        return have.enumerated().compactMap { index, one -> (Int, Int, Have)? in
            let title = rank(one.video.title, for: text), author = one.video.author.flatMap { rank($0, for: text) }
            guard let best = [title, author.map { $0 + 4 }].compactMap({ $0 }).min() else { return nil }
            return (best, index, one)
        }
        .sorted { ($0.0, $0.1) < ($1.0, $1.1) }
        .map(\.2)
        .filter { seen.insert($0.video.id).inserted }
    }
}

extension LibraryMaintenance {
    /// Videos of the library with `text` in the title or the channel's name, off the main thread: what's been
    /// watched, then what's saved.
    func have(_ text: String, profile: String, limit: Int = 30) -> [Finder.Have] {
        var history = FetchDescriptor<WatchRecord>(
            predicate: #Predicate { $0.profileId == profile && ($0.title.localizedStandardContains(text) || $0.author?.localizedStandardContains(text) == true) },
            sortBy: [SortDescriptor(\.lastWatched, order: .reverse)])
        history.fetchLimit = limit
        var saved = FetchDescriptor<PlaylistItem>(
            predicate: #Predicate { $0.profileId == profile && ($0.title.localizedStandardContains(text) || $0.author?.localizedStandardContains(text) == true) },
            sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
        saved.fetchLimit = limit
        let lists = (try? modelContext.fetch(FetchDescriptor<Playlist>(predicate: #Predicate { $0.profileId == profile }))) ?? []
        let names = Dictionary(lists.map { ($0.playlistId, $0.name) }, uniquingKeysWith: { first, _ in first })
        let items = ((try? modelContext.fetch(saved)) ?? []).map { item in
            Finder.Have(video: item.summary, place: item.playlistId == Playlist.watchLaterId ? "Watch Later" : item.playlistId == Playlist.likedId ? "Liked" : names[item.playlistId] ?? "Playlist")
        }
        let watched = ((try? modelContext.fetch(history)) ?? []).map { Finder.Have(video: $0.summary, place: Self.placeInHistory($0)) }
        // (Saved to watch later says more than having been opened once.)
        return Finder.matching(text, in: items.filter { $0.place == "Watch Later" } + watched + items)
    }

    /// Started and not finished, the latest first (songs among them: see `FinderModel.open`).
    func unfinished() -> [Finder.Have] {
        modelContext.inProgressRecords(limit: 12).map { Finder.Have(video: $0.summary, place: Self.placeInHistory($0)) }
    }

    private static func placeInHistory(_ record: WatchRecord) -> String {
        guard record.isResumable, let progress = record.progress, let length = record.lengthSeconds else { return "History" }
        return "\(max(1, Int((Double(length) * (1 - progress) / 60).rounded()))) min left"
    }
}

/// What's typed, what it finds and which row is picked. Changing what's typed changes the list at once with
/// what's known; the library's videos and YouTube's suggestions join it as they come.
@MainActor @Observable
final class FinderModel {
    private(set) var items: [Finder.Item] = []
    private(set) var selection = 0
    var text = "" { didSet { if text != oldValue { typed() } } }

    @ObservationIgnored private var places: [Finder.Place] = []
    @ObservationIgnored private var have: [Finder.Have] = []
    @ObservationIgnored private var unfinished: [Finder.Have] = []
    @ObservationIgnored private var suggestions: [String] = []
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var asking: Task<Void, Never>?
    /// The row was moved to by hand: it stays the one picked as more joins the list.
    @ObservationIgnored private var moved = false
    /// Counts the arrow keys' moves (the list scrolls to those, not to what the pointer is already on).
    private(set) var steps = 0
    @ObservationIgnored private var pointer: CGPoint?
    /// New uploads not in the library yet.
    @ObservationIgnored var feed: () -> [VideoSummary] = { [] }

    /// Opened: the names to go to are read afresh (a playlist made since, another profile).
    func open(_ context: ModelContext) {
        places = Self.places(context)
        moved = false
        pointer = nil
        arrange(keeping: nil)
        // (Words already there, on a page of results: looked for again, as closing stopped it.)
        guard text.trimmingCharacters(in: .whitespaces).isEmpty else { return look() }
        let profile = Profiles.currentId
        Task {
            let started = await LibraryMaintenance.background().unfinished()
            // (A song isn't something left off, here as on Home.)
            let ids = started.map(\.video.id)
            let learned = Dictionary(ids.compactMap { id in VideoKinds.tag(for: id).map { (id, $0) } }, uniquingKeysWith: { first, _ in first })
            let music = await LibraryMaintenance.background().musicVideos(among: ids, learned: learned, profile: profile)
            let videos = Array(started.filter { !music.contains($0.video.id) }.prefix(3))
            guard videos != unfinished else { return }
            unfinished = videos
            if text.isEmpty { arrange(keeping: picked) }
        }
    }

    func close() {
        looking?.cancel()
        asking?.cancel()
    }

    var picked: Finder.Item? { items.indices.contains(selection) ? items[selection] : nil }

    func move(by step: Int) {
        guard !items.isEmpty else { return }
        selection = min(max(selection + step, 0), items.count - 1)
        moved = true
        steps += 1
        // (The keys stay in the field, so VoiceOver is told which row they're on.)
        if let picked { AccessibilityNotification.Announcement([picked.title, picked.detail].compactMap { $0 }.joined(separator: ", ")).post() }
    }

    /// The pointer over a row picks it, once it has moved: a list opening or changing under a resting pointer
    /// leaves the picked row alone.
    func point(at id: String, from place: CGPoint) {
        defer { pointer = place }
        guard let pointer, hypot(place.x - pointer.x, place.y - pointer.y) > 0.5,
              let index = items.firstIndex(where: { $0.id == id }) else { return }
        moved = true
        if index != selection { selection = index }
    }

    private func typed() {
        looking?.cancel()
        asking?.cancel()
        moved = false
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // What was found already and still fits stays, so the list doesn't empty between letters.
        have = text.isEmpty ? [] : Finder.matching(text, in: have)
        suggestions = text.isEmpty ? [] : suggestions.filter { $0.localizedCaseInsensitiveContains(text) }
        arrange(keeping: nil)
        look()
    }

    /// The library's videos and YouTube's suggestions for what's typed.
    private func look() {
        looking?.cancel()
        asking?.cancel()
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let profile = Profiles.currentId, fresh = feed()
        looking = Task {
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }
            let mine = await LibraryMaintenance.background().have(text, profile: profile)
            let new = await Task.detached(priority: .userInitiated) { Finder.matching(text, in: fresh.map { Finder.Have(video: $0, place: "New") }) }.value
            guard !Task.isCancelled else { return }
            have = Finder.matching(text, in: mine + new)
            arrange(keeping: picked)
        }
        asking = Task {
            try? await Task.sleep(for: .milliseconds(220))  // (A pause in typing: each ask is a request.)
            guard !Task.isCancelled else { return }
            let list = (try? await YouTubeEngine.shared.searchSuggestions(text)) ?? []
            guard !Task.isCancelled else { return }
            suggestions = list
            arrange(keeping: picked)
        }
    }

    private func arrange(keeping kept: Finder.Item?) {
        let new = Finder.items(for: text, places: places, have: have, recents: RecentSearches.shared.items, unfinished: unfinished, suggestions: suggestions)
        if new != items { items = new }
        let index = moved ? kept.flatMap { kept in new.firstIndex { $0.id == kept.id } } ?? 0 : 0
        if selection != index { selection = index }
    }

    /// A recent search taken off the list.
    func forget(_ item: Finder.Item) {
        guard case .search(let text) = item.action, item.id.hasPrefix("r-") else { return }
        RecentSearches.shared.remove(text)
        arrange(keeping: picked)
    }

    private static func places(_ context: ModelContext) -> [Finder.Place] {
        typealias Place = Finder.Place
        #if os(macOS)
        func page(_ name: String, _ symbol: String, _ tab: AppTab) -> Place { Place(id: "tab-\(name)", name: name, kind: .page, symbol: symbol, action: .tab(tab)) }
        var all = [page("Home", "house", .feed), page("Browse", "square.grid.2x2", .browse), page("Watch Later", "clock", .watchLater), page("Liked Videos", "hand.thumbsup", .liked),
                   page("History", "clock.arrow.circlepath", .history), page("Downloads", "arrow.down.circle", .downloads), page("Recap", "sparkles", .recap), page("All Channels", "person.2", .channels)]
        #else
        func page(_ name: String, _ symbol: String, _ action: PaletteAction) -> Place { Place(id: "tab-\(name)", name: name, kind: .page, symbol: symbol, action: action) }
        var all = [page("Home", "house", .tab(.feed)), page("Library", "books.vertical", .tab(.library)), page("Channels", "person.2", .tab(.channels)),
                   page("Watch Later", "clock", .route(.playlist(Playlist.watchLaterId))), page("Liked Videos", "hand.thumbsup", .route(.playlist(Playlist.likedId))),
                   page("History", "clock.arrow.circlepath", .route(.history)), page("Downloads", "arrow.down.circle", .route(.downloads)), page("Recap", "sparkles", .route(.recap))]
        #endif
        all.append(Place(id: "settings", name: "Settings", kind: .page, symbol: "gearshape", action: .settings))
        let lists = (try? context.fetch(FetchDescriptor(predicate: Playlist.inProfile, sortBy: [SortDescriptor(\Playlist.name)]))) ?? []
        all += lists.filter { !$0.isBuiltIn }.map { list in
            #if os(macOS)
            let action = PaletteAction.tab(.playlist(list.playlistId))
            #else
            let action = PaletteAction.route(.playlist(list.playlistId))
            #endif
            return Place(id: "pl-\(list.playlistId)", name: list.name, detail: "Playlist", kind: .playlist, symbol: "list.and.film", action: action)
        }
        all += SharedPlaylists.shared.shown.map { list in
            #if os(macOS)
            let action = PaletteAction.tab(.sharedPlaylist(list.id))
            #else
            let action = PaletteAction.route(.sharedPlaylist(list.id))
            #endif
            return Place(id: "sh-\(list.id)", name: list.name, detail: "Shared Playlist", kind: .playlist, symbol: "person.2", action: action)
        }
        let groups = (try? context.fetch(FetchDescriptor(predicate: ChannelGroup.inProfile, sortBy: [SortDescriptor(\ChannelGroup.name)]))) ?? []
        all += groups.map { Place(id: "gr-\($0.groupId)", name: $0.name, detail: $0.channelIds.count == 1 ? "Group · 1 channel" : "Group · \($0.channelIds.count) channels", kind: .group, symbol: "folder", action: .feedGroup($0.groupId)) }
        let channels = (try? context.fetch(FetchDescriptor(predicate: Subscription.inProfile, sortBy: [SortDescriptor(\Subscription.name)]))) ?? []
        all += channels.map { sub in
            #if os(macOS)
            let action = PaletteAction.tab(.channel(sub.channelId))
            #else
            let action = PaletteAction.route(.channel(id: sub.channelId, name: sub.name))
            #endif
            return Place(id: "ch-\(sub.channelId)", name: sub.name, detail: "Channel", kind: .channel, picture: sub.avatarURL, action: action)
        }
        return all
    }
}

/// The finder's rows: under the Mac's search field, and in Go To.
struct FinderList: View {
    let model: FinderModel
    let choose: (PaletteAction) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(model.items.enumerated()), id: \.element.id) { index, item in
                        if let heading = item.heading {
                            Text(heading)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.muted)
                                .padding(.leading, 12)
                                .padding(.top, index == 0 ? 6 : 14)
                                .padding(.bottom, 3)
                                .accessibilityAddTraits(.isHeader)
                        }
                        row(item, selected: index == model.selection)
                    }
                }
                .padding(8)
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: model.steps) { _, _ in if let id = model.picked?.id { proxy.scrollTo(id) } }
            .onChange(of: model.text) { _, _ in if let id = model.items.first?.id { proxy.scrollTo(id, anchor: .top) } }
        }
    }

    private func row(_ item: Finder.Item, selected: Bool) -> some View {
        Button { choose(item.action) } label: {
            HStack(spacing: 12) {
                picture(item)
                Text(item.title).lineLimit(1)
                Spacer(minLength: 8)
                if let detail = item.detail { Text(detail).font(.subheadline).foregroundStyle(.muted).lineLimit(1).layoutPriority(1) }
                // (Its room is kept, so nothing shifts as the pointer moves down the list.)
                Image(systemName: "return").font(.footnote.weight(.semibold)).foregroundStyle(.muted)
                    .opacity(selected ? 1 : 0)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: Self.rowHeight, alignment: .leading)
            .background(Color.primary.opacity(selected ? Self.pickedOpacity : 0), in: .rect(cornerRadius: Corner.card, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(item.id)
        .onContinuousHover(coordinateSpace: .global) { if case .active(let place) = $0 { model.point(at: item.id, from: place) } }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            if item.id.hasPrefix("r-") {
                Button("Remove from Recent Searches", systemImage: "trash", role: .destructive) { withAnimation(.soft) { model.forget(item) } }
            }
        }
    }

    #if os(macOS)
    private static let rowHeight: CGFloat = 38
    private static let pickedOpacity = 0.2  // (On glass, which softens it.)
    #else
    private static let rowHeight: CGFloat = 44
    private static let pickedOpacity = 0.1
    #endif

    @ViewBuilder private func picture(_ item: Finder.Item) -> some View {
        switch item.look {
        case .symbol(let name):
            Image(systemName: name).font(.system(size: 15)).foregroundStyle(.secondary).frame(width: Self.pictureWidth)
        case .channel(let url):
            AvatarView(url: url, name: item.title, size: 28).frame(width: Self.pictureWidth)
        case .video(let video):
            VideoThumbnail(video: video, cornerRadius: Corner.small, showsDuration: false, maxPixels: 240).frame(width: Self.pictureWidth)
        }
    }
    /// The same for every kind of row, so the titles line up.
    private static let pictureWidth: CGFloat = 54
}
#endif
