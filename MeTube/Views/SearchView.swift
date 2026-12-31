import SwiftUI

/// Search YouTube: videos (Shorts are filtered out by the engine), or channels or playlists with the
/// Type filter.
struct SearchView: View {
    var initialQuery: String? = nil
    @Environment(AppState.self) private var appState
    @Environment(FeedModel.self) private var feed
    @Environment(\.watchProgress) private var progress
    @State private var handledSearch = 0
    @State private var handledFocus = 0

    @State private var query = ""
    @State private var submitted = ""
    @State private var results: [VideoSummary] = []
    @State private var channelResults: [ChannelResult] = []
    @State private var playlistResults: [PlaylistResult] = []
    /// What the results on screen are (the filter may have moved on while the next ones load).
    @State private var shownKind = SearchFilters.Kind.videos
    @State private var next: String?
    @State private var filters = SearchFilters()
    @State private var isLoading = false
    @State private var isLoadingMore = false
    /// The next page couldn't be fetched.
    @State private var moreFailed = false
    @State private var errorMessage: String?
    @State private var suggestions: [String] = []
    /// Bumped per search, so a slow older answer never replaces a newer one.
    @State private var generation = 0
    @State private var searchTask: Task<Void, Never>?
    private let recents = RecentSearches.shared
    /// Whether the search field has the keyboard; a search puts it away so the results are visible.
    @FocusState private var fieldFocused: Bool
    /// The field's active (editing) state; see `submit`.
    @State private var searchActive = false
    /// The filter chips are tucked away (scrolling down through results).
    @State private var chipsHidden = false
    /// Room kept at the top of the results for the chips.
    @State private var chipsHeight: CGFloat = 50

    #if os(tvOS)
    /// Room between the filter chips and the results: a focused card or channel picture grows, and
    /// mustn't reach the chips.
    private static let resultsInset: CGFloat = 44
    #else
    private static let resultsInset: CGFloat = 12
    #endif

    #if os(iOS)
    /// Under the large title and always showing, never tucked away as the page scrolls.
    private static let fieldPlacement = SearchFieldPlacement.navigationBarDrawer(displayMode: .always)
    #else
    private static let fieldPlacement = SearchFieldPlacement.automatic
    #endif

    var body: some View {
        resultsPage
            // Always "Search": what was searched is already in the field.
            #if os(macOS)
            .navigationTitle(submitted.isEmpty ? "Search" : submitted)
            #else
            .navigationTitle(tvUntitled("Search"))
            #endif
            .houseLights()
            #if os(iOS)
            .tabPageTitle(hasSearch: true)
            #endif
            // The system search field: under the title on iPhone, in the toolbar on Mac, the keyboard on TV.
            #if os(tvOS)
            .searchable(text: $query, prompt: "Search YouTube")
            // What to search for: the system's scope bar, right under the keyboard where the remote
            // reaches it with one press down.
            .searchScopes($filters.kind) {
                ForEach(SearchFilters.Kind.allCases) { kind in Text(kind.label).tag(kind) }
            }
            #elseif os(iOS)
            .searchable(text: $query, isPresented: $searchActive, placement: Self.fieldPlacement, prompt: "Search YouTube")
            .searchFocused($fieldFocused)
            #endif
            // (The Mac's field is the window's own: see `WindowSearch`.)
            #if !os(macOS)
            .searchSuggestions {
                ForEach(query.isEmpty ? recentSuggestions : suggestions, id: \.self) { text in
                    // Plain rows: the accent tint would otherwise paint every suggestion red.
                    Label {
                        Text(text)
                    } icon: {
                        Image(systemName: query.isEmpty ? "clock.arrow.circlepath" : "magnifyingglass").foregroundStyle(.muted)
                    }
                    .searchCompletion(text)
                    .tint(.primary)
                }
            }
            .onSubmit(of: .search) { submit(query) }
            #endif
            .task(id: query) { await loadSuggestions() }
            // ⌘R: the results searched again.
            .reloadsOnRequest { if !submitted.isEmpty { submit(submitted, record: false) } }
            .task {
                if let initialQuery, submitted.isEmpty { submit(initialQuery) }
                runPendingSearch()  // the palette may have asked before this tab first appeared
            }
            .onChange(of: appState.searchRequest?.serial) { runPendingSearch() }
            #if os(iOS)
            // Apple's own dictation in the search field: no permission prompt, the system handles it.
            .searchDictationBehavior(.inline(activation: .onSelect))
            .onChange(of: appState.searchResetSerial) { reset() }
            .onChange(of: appState.searchFocusSerial) { openField() }
            .task { openField() }  // asked for before the page was built (a link, a second tap on the tab)
            #endif
            .onChange(of: filters) {
                if !submitted.isEmpty { submit(submitted, record: false) }
            }
            #if os(iOS)
            .feels(.tick, trigger: filters)
            #endif
            // The browse tiles, worked out again when the feed changes.
            .task(id: feed.contents) { await BrowseModel.shared.refresh(feed: feed.videos, progress: progress) }
    }

    /// Filter chips with the results. iPhone and iPad: the chips float over the results with nothing
    /// behind them, slip away as you scroll down and come back as you scroll up. Mac and Apple TV keep
    /// them in a row of their own above (a pointer or the remote needs them to stay put).
    private var resultsPage: some View {
        #if os(iOS)
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                if !showsStartPage {
                    filterBar
                        .padding(.horizontal, Layout.sidePadding)
                        .padding(.top, 4)
                        // As tall as the chips really are (they grow with the text size).
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { chipsHeight = max(50, $0 + 8) }
                        .offset(y: chipsHidden ? -chipsHeight : 0)
                        .opacity(chipsHidden ? 0 : 1)
                        .allowsHitTesting(!chipsHidden)
                        .accessibilityHidden(chipsHidden)
                        .animation(.press, value: chipsHidden)
                }
            }
            .onChange(of: generation) { chipsHidden = false }
            // Back from the start page, or onto an error (which has nothing to scroll): shown again.
            .onChange(of: showsStartPage) { chipsHidden = false }
            .onChange(of: errorMessage) { chipsHidden = false }
        #elseif os(tvOS)
        // Apple TV: the chips scroll with the results (see `tvChips`), as the keyboard above them does
        // once focus moves down into the results.
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        VStack(alignment: .leading, spacing: 0) {
            if !showsStartPage {
                filterBar
                    .padding(.horizontal, Layout.sidePadding)
                    .padding(.top, 18)
                    .padding(.bottom, 8)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        #endif
    }

    /// Apple TV: the video filters at the head of the results, scrolling with them.
    @ViewBuilder private var tvChips: some View {
        #if os(tvOS)
        if filters.kind == .videos {
            filterBar.padding(.horizontal, Layout.sidePadding)
        }
        #endif
    }

    #if os(iOS)

    /// Where a results list is, for hiding the chips: how far down, and how far it can go.
    private struct ScrollSpot: Equatable {
        var offset: CGFloat
        var end: CGFloat
    }
    #endif

    /// YouTube's suggestions while typing (recent searches show before typing).
    private func loadSuggestions() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text != submitted else { suggestions = []; return }
        try? await Task.sleep(for: .milliseconds(220))  // wait for a pause in typing: each ask is a request
        guard !Task.isCancelled else { return }
        let list = (try? await YouTubeEngine.shared.searchSuggestions(text)) ?? []
        // Searched meanwhile: late suggestions mustn't pop up over the results.
        guard !Task.isCancelled, text != submitted else { return }
        suggestions = list
    }

    // MARK: Results

    /// iPhone: recent searches are the page's own list (it can swipe to delete; the field's suggestion
    /// list can't). Elsewhere they're offered in the field's suggestions.
    private var recentSuggestions: [String] {
        #if os(iOS)
        []
        #else
        recents.items
        #endif
    }

    /// Recent searches and the browse tiles: before any search, and (iPhone) whenever the field is open
    /// and empty.
    private var showsStartPage: Bool {
        // (Typing the first search: nothing has been looked for yet, so nothing says it wasn't found.)
        if submitted.isEmpty, !isLoading, !hasResults { return true }
        guard query.isEmpty else { return false }
        #if os(iOS)
        return submitted.isEmpty || searchActive
        #elseif os(tvOS)
        // (The field emptied: Browse again. There's no other way back to it.)
        return true
        #else
        return submitted.isEmpty
        #endif
    }

    @ViewBuilder private var content: some View {
        if showsStartPage {
            startPage
        } else if (isLoading || isLoadingMore) && !hasResults {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            EmptyPage("Search Failed", symbol: "exclamationmark.triangle", errorMessage) {
                Button("Try Again") { submit(submitted, record: false) }.actionButtonStyle(prominent: .metubeRed)
            }
        } else if !hasResults {
            ScrollView {
                tvChips
                if shownKind == .videos {
                    LibraryMatchesSection(query: submitted)
                        .padding(.horizontal, Layout.sidePadding)
                        .padding(.top, 12)
                }
                // (The first page can have nothing to show, and the next not come.)
                if moreFailed { MoreFailedNote { loadMore() } } else { ContentUnavailableView.search(text: submitted) }
            }
            .roomForChips(chipsHeight)
        } else {
            ScrollView {
                tvChips
                switch shownKind {
                case .videos:
                    // What you already have that fits, above YouTube's results.
                    LibraryMatchesSection(query: submitted)
                        .padding(.horizontal, Layout.sidePadding)
                        .padding(.top, 12)
                    VideoGrid(videos: results) { loadMore() }
                        .padding(.horizontal, Layout.sidePadding)
                        .padding(.vertical, Self.resultsInset)
                case .channels:
                    ChannelResultGrid(channels: channelResults) { loadMore() }
                        .padding(.horizontal, Layout.sidePadding)
                        .padding(.vertical, Self.resultsInset)
                case .playlists:
                    PlaylistResultGrid(playlists: playlistResults) { loadMore() }
                        .padding(.horizontal, Layout.sidePadding)
                        .padding(.vertical, Self.resultsInset)
                }
                if isLoadingMore { ProgressView().frame(maxWidth: .infinity).padding(.bottom, 24) }
                if moreFailed, !isLoadingMore { MoreFailedNote { loadMore() }.padding(.horizontal, Layout.sidePadding).padding(.bottom, 24) }
            }
            .id(generation)  // a new search starts at the top
            #if os(iOS)
            .roomForChips(chipsHeight)
            .scrollDismissesKeyboard(.immediately)
            // Down hides the chips, up brings them back; a few points of slack so a resting finger
            // doesn't flicker them, and nothing at the very end, where the list bounces.
            .onScrollGeometryChange(for: ScrollSpot.self) {
                ScrollSpot(offset: $0.contentOffset.y + $0.contentInsets.top,
                           end: $0.contentSize.height - $0.containerSize.height + $0.contentInsets.bottom)
            } action: { old, new in
                if new.offset <= chipsHeight { chipsHidden = false }
                else if new.offset >= new.end - 4 { return }
                else if new.offset - old.offset > 6 { chipsHidden = true }
                else if old.offset - new.offset > 6 { chipsHidden = false }
            }
            #endif
            // Keep the old results on screen, dimmed, while a new search loads: no blank flash.
            .opacity(isLoading ? 0.45 : 1)
            .overlay { if isLoading { ProgressView().controlSize(.large) } }
            .animation(.easeOut(duration: 0.15), value: isLoading)
        }
    }

    /// Before searching: the browse tiles; on iPhone, while the field is open and
    /// empty, your recent searches instead (tap to search again, swipe to remove). Mac and Apple TV
    /// offer recent searches in the field's suggestions.
    @ViewBuilder private var startPage: some View {
        #if os(iOS)
        if searchActive && !recents.items.isEmpty {
            List { recentSection }
                .listStyle(.plain)
                .scrollDismissesKeyboard(.immediately)
        } else {
            browsePage
        }
        #else
        browsePage
        #endif
    }

    @ViewBuilder private var browsePage: some View {
        let browse = BrowseModel.shared
        #if os(iOS)
        // iPhone and iPad: Pick for Me and your recent searches come first, then Browse.
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                PickForMeCard()
                if !recents.items.isEmpty { recentChips }
                if !browse.tiles.isEmpty || browse.isFinding {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Browse").sectionTitle()
                        BrowseGrid()
                    }
                } else if browse.isLoaded, recents.items.isEmpty {
                    // Nothing to go by yet: what this page is for, rather than a blank one.
                    EmptyPage("Search YouTube", symbol: "magnifyingglass", "Find videos, channels and playlists. Topics you watch show here later.")
                        .padding(.top, 60)
                }
            }
            .padding(.horizontal, Layout.sidePadding)
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.immediately)
        #else
        if browse.tiles.isEmpty, !browse.isFinding {
            if browse.isLoaded {
                ContentUnavailableView("Search YouTube", systemImage: "magnifyingglass")
            } else {
                Color.clear
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Browse").sectionTitle()
                    BrowseGrid()
                }
                .padding(.horizontal, Layout.sidePadding)
                .padding(.vertical, 12)
            }
        }
        #endif
    }

    #if os(iOS)
    /// Recent searches as chips: tap to search again, hold to remove one, Clear for all of them.
    private var recentChips: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Recent").sectionTitle()
                Spacer()
                ClearSearchesButton()
                    .font(.body.weight(.medium))
                    #if os(iOS)
                    .contentShape(Rectangle().inset(by: -11))
                    #endif
                    .accessibilityLabel("Clear recent searches")
            }
            ScrollView(.horizontal) {
                GlassEffectContainer(spacing: 2) {
                    HStack(spacing: ChipLabel.spacing) {
                        ForEach(recents.items, id: \.self) { text in
                            Button { submit(text) } label: {
                                ChipLabel(title: text, symbol: "clock.arrow.circlepath", selected: false)
                            }
                            .chipButton()
                            .contextMenu {
                                Button("Remove from Recent Searches", systemImage: "trash", role: .destructive) {
                                    withAnimation(.soft) { recents.remove(text) }
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .padding(.horizontal, Layout.sidePadding)
                }
            }
            .scrollIndicators(.hidden)
            .shelfScrolling()
            .padding(.horizontal, -Layout.sidePadding)
        }
    }

    private var recentSection: some View {
        Section {
            ForEach(recents.items, id: \.self) { text in
                Button { submit(text) } label: {
                    Label {
                        Text(text).foregroundStyle(.primary)
                    } icon: {
                        Image(systemName: "clock.arrow.circlepath").foregroundStyle(.muted)
                    }
                }
                #if !os(tvOS)
                .swipeActions {
                    Button("Delete", systemImage: "trash", role: .destructive) {
                        withAnimation(.soft) { recents.remove(text) }
                    }
                    .tint(.red)
                }
                #endif
                .contextMenu {
                    Button("Remove from Recent Searches", systemImage: "trash", role: .destructive) {
                        withAnimation(.soft) { recents.remove(text) }
                    }
                }
            }
            #if !os(tvOS)
            .onDelete { offsets in
                let gone = offsets.map { recents.items[$0] }
                withAnimation(.soft) { gone.forEach(recents.remove) }
            }
            #endif
        } header: {
            HStack {
                Text("Recent Searches")
                Spacer()
                ClearSearchesButton()
                    #if os(macOS)
                    .buttonStyle(.link)
                    #endif
                    .accessibilityLabel("Clear recent searches")
            }
        }
    }
    #endif

    // MARK: Filter chips

    private var filterBar: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer(spacing: 2) {
                HStack(spacing: ChipLabel.spacing) {
                    // What to search for: one tap each, the choice always in view.
                    // (Apple TV: the scope bar under the keyboard instead.)
                    #if !os(tvOS)
                    ForEach(SearchFilters.Kind.allCases) { kind in
                        Button { filters.kind = kind } label: {
                            ChipLabel(title: kind.label, selected: filters.kind == kind)
                        }
                        .chipButton()
                        .accessibilityAddTraits(filters.kind == kind ? .isSelected : [])
                    }
                    #endif
                    // Date, length and sort: YouTube has them for videos only.
                    if filters.kind == .videos {
                        #if !os(tvOS)
                        Divider().frame(height: 22)
                        #endif
                        videoFilters
                    }
                    if Self.showsClear(for: filters) {
                        Button {
                            #if os(tvOS)
                            filters = SearchFilters(kind: filters.kind)  // the scope bar keeps its choice
                            #else
                            filters = SearchFilters()
                            #endif
                        } label: {
                            ChipLabel(title: "Clear", symbol: "xmark", selected: false)
                        }
                        .chipButton()
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .scrollIndicators(.hidden)
        .shelfScrolling()
        #if os(tvOS)
        .focusSection()
        #endif
    }

    /// Clear takes off the date, length and sort, and (where the type is a chip) the type too.
    private static func showsClear(for filters: SearchFilters) -> Bool {
        #if os(tvOS)
        filters.narrowsVideos
        #else
        !filters.isEmpty
        #endif
    }

    /// Upload date, duration and sort, each a menu.
    @ViewBuilder private var videoFilters: some View {
        menuChip("Upload date", value: filters.uploadDate?.label) {
            optionButton("Any", selected: filters.uploadDate == nil) { filters.uploadDate = nil }
            ForEach(SearchFilters.UploadDate.allCases) { option in
                optionButton(option.label, selected: filters.uploadDate == option) { filters.uploadDate = option }
            }
        }
        menuChip("Duration", value: filters.duration?.label) {
            optionButton("Any", selected: filters.duration == nil) { filters.duration = nil }
            ForEach(SearchFilters.Duration.allCases) { option in
                optionButton(option.label, selected: filters.duration == option) { filters.duration = option }
            }
        }
        menuChip("Sort by", value: filters.sortBy?.label) {
            optionButton("Any", selected: filters.sortBy == nil) { filters.sortBy = nil }
            ForEach(SearchFilters.SortBy.allCases) { option in
                optionButton(option.label, selected: filters.sortBy == option) { filters.sortBy = option }
            }
        }
    }

    private func optionButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") } else { Text(title) }
        }
    }

    private func menuChip<Items: View>(_ title: String, value: String?, @ViewBuilder items: () -> Items) -> some View {
        let selected = value != nil
        return Menu {
            items()
        } label: {
            ChipLabel(title: value ?? title, selected: selected, chevron: true)
        }
        .menuStyle(.button)
        .chipButton()
        .menuIndicator(.hidden)
        .accessibilityLabel(title)
        .accessibilityValue(value ?? "Any")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Searching

    private func runPendingSearch() {
        guard let request = appState.searchRequest, request.serial != handledSearch else { return }
        handledSearch = request.serial
        submit(request.query)
    }

    #if os(iOS)
    /// Puts the cursor in the field (and the keyboard up) once per request from the tab bar.
    /// Back to the empty search page: no query, no results, filters cleared.
    private func reset() {
        searchTask?.cancel()
        generation += 1
        withAnimation(.press) {
            submitted = ""
            query = ""
            show(SearchResults(videos: []), kind: .videos)
            next = nil
            errorMessage = nil
            isLoading = false
            filters = SearchFilters()
        }
    }

    private func openField() {
        guard appState.searchFocusSerial != handledFocus else { return }
        handledFocus = appState.searchFocusSerial
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))  // after the page is in place
            searchActive = true
            fieldFocused = true
        }
    }
    #endif

    /// Runs a search, cancelling one still in flight.
    /// `record`: a search someone made, not the same one asked again (another filter, a reload, a second try).
    private func submit(_ text: String, record: Bool = true) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        submitted = trimmed
        suggestions = []
        #if !os(tvOS)
        fieldFocused = false
        #endif
        // End the field's search session (it holds the navigation bar open over any video opened from
        // the results). Ending it clears the text, so the query is put back once it has settled.
        searchActive = false
        query = trimmed
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            if query.isEmpty, submitted == trimmed { query = trimmed }
        }
        if record { recents.add(trimmed) }
        generation += 1
        let mine = generation
        let filters = filters
        searchTask?.cancel()
        moreFailed = false
        isLoadingMore = false  // a page still loading for the old search must not block paging
        errorMessage = nil
        // Seen a moment ago: show it straight away.
        if let cached = SearchCache.results(for: trimmed, filters) {
            show(cached, kind: filters.kind)
            next = cached.next
            isLoading = false
            return
        }
        isLoading = true
        next = nil
        searchTask = Task {
            do {
                let page = try await YouTubeEngine.shared.search(trimmed, filters: filters)
                guard mine == generation else { return }
                SearchCache.store(page, for: trimmed, filters)
                show(page, kind: filters.kind)
                next = page.next
            } catch {
                guard mine == generation, !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                show(SearchResults(videos: []), kind: filters.kind)
            }
            if mine == generation { isLoading = false }
            if mine == generation, !hasResults, next != nil { loadMore() }
        }
    }

    /// The next page, or the next few when there's nothing new on them. (YouTube sends some, all Shorts, say. With no new
    /// card to scroll to, nothing would ask for the one after.)
    private func loadMore() {
        guard next != nil, !isLoadingMore, !isLoading else { return }
        let mine = generation
        isLoadingMore = true
        moreFailed = false
        Task {
            defer { if mine == generation { isLoadingMore = false } }
            for _ in 0..<4 {
                guard let token = next else { return }
                let page = try? await YouTubeEngine.shared.searchMore(token)
                guard mine == generation else { return }
                // (The next scroll, or the button, tries again.)
                guard let page else { return moreFailed = true }
                next = page.next
                if add(page) { return }
            }
        }
    }

    /// Whether there was anything new on it.
    private func add(_ page: SearchResults) -> Bool {
        switch shownKind {
        case .videos:
            let known = Set(results.map(\.id)), new = page.videos.filter { !known.contains($0.id) }
            results += new
            return !new.isEmpty
        case .channels:
            let known = Set(channelResults.map(\.id)), new = (page.channels ?? []).filter { !known.contains($0.id) }
            channelResults += new
            return !new.isEmpty
        case .playlists:
            let known = Set(playlistResults.map(\.id)), new = (page.playlists ?? []).filter { !known.contains($0.id) }
            playlistResults += new
            return !new.isEmpty
        }
    }

    /// Puts a page of results on screen, of whichever kind was searched for.
    private func show(_ page: SearchResults, kind: SearchFilters.Kind) {
        shownKind = kind
        results = page.videos
        FoundBy.showed(results: page.videos.map(\.id))
        channelResults = page.channels ?? []
        playlistResults = page.playlists ?? []
    }

    private var hasResults: Bool {
        switch shownKind {
        case .videos: !results.isEmpty
        case .channels: !channelResults.isEmpty
        case .playlists: !playlistResults.isEmpty
        }
    }
}

private extension View {
    /// Leaves the top of a results list clear for the floating filter chips (iPhone and iPad).
    @ViewBuilder func roomForChips(_ height: CGFloat) -> some View {
        #if os(iOS)
        contentMargins(.top, height, for: .scrollContent)
        #else
        self
        #endif
    }
}

/// The last few searches on this device (shown before typing), kept in one place so clearing them
/// in Settings empties the Search page at once.
@MainActor @Observable
final class RecentSearches {
    static let shared = RecentSearches()

    /// Each profile has its own.
    private static var key: String {
        let profile = Profiles.currentId
        return profile.isEmpty ? "search.recent" : "search.recent.\(profile)"
    }
    private(set) var items: [String] = UserDefaults.standard.stringArray(forKey: key) ?? []

    func profileChanged() { items = UserDefaults.standard.stringArray(forKey: Self.key) ?? [] }

    func add(_ query: String) {
        TasteSignals.note(.searched, text: query)
        save([query] + items.filter { $0.caseInsensitiveCompare(query) != .orderedSame })
    }

    func remove(_ query: String) { save(items.filter { $0 != query }) }

    func clear() { save([]) }

    private func save(_ list: [String]) {
        items = Array(list.prefix(12))
        UserDefaults.standard.set(items, forKey: Self.key)
    }
}

/// "Clear", beside the recent searches: asks first.
private struct ClearSearchesButton: View {
    @State private var asking = false

    var body: some View {
        Button("Clear") { asking = true }
            .confirmationDialog("Clear recent searches?", isPresented: $asking.clearOfVideo(), titleVisibility: .visible) {
                Button("Clear Recent Searches", role: .destructive) { withAnimation(.soft) { RecentSearches.shared.clear() } }
            } message: {
                Text("They're removed from this device.")
            }
    }
}
