import SwiftUI

/// Search YouTube (videos). Shorts are filtered out by the engine.
struct SearchView: View {
    var initialQuery: String? = nil
    @Environment(AppState.self) private var appState
    @State private var handledSearch = 0
    @State private var query = ""
    @State private var submitted = ""
    @State private var results: [VideoSummary] = []
    @State private var next: String?
    @State private var filters = SearchFilters()
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var suggestions: [String] = []
    /// Bumped per search, so a slow older answer never replaces a newer one.
    @State private var generation = 0
    @State private var searchTask: Task<Void, Never>?
    @State private var recents = RecentSearches.load()
    #if os(iOS)
    @FocusState private var fieldFocused: Bool
    #endif

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            #if os(iOS)
            searchField
                .padding(.horizontal, Layout.pagePadding)
                .padding(.bottom, 14)
            #endif
            #if os(iOS)
            if showsSuggestions {
                suggestionList
            } else {
                resultsPage
            }
            #else
            resultsPage
            #endif
        }
        #if os(iOS)
        .padding(.top, 4)
        .toolbar(.hidden, for: .navigationBar)
        .animation(.smooth(duration: 0.25), value: showsSuggestions)
        #else
        .navigationTitle(submitted.isEmpty ? "Search" : submitted)
        .searchable(text: $query, prompt: "Search YouTube")
        .searchSuggestions {
            ForEach(query.isEmpty ? recents : suggestions, id: \.self) { text in
                Label(text, systemImage: query.isEmpty ? "clock.arrow.circlepath" : "magnifyingglass")
                    .searchCompletion(text)
            }
        }
        .onSubmit(of: .search) { submit(query) }
        #endif
        .task(id: query) { await loadSuggestions() }
        .task {
            if let initialQuery, submitted.isEmpty { submit(initialQuery) }
            runPendingSearch()  // the palette may have asked before this tab first appeared
            #if os(iOS)
            if submitted.isEmpty { fieldFocused = true }
            #endif
        }
        .onChange(of: appState.searchRequest?.serial) { runPendingSearch() }
        .onChange(of: filters) {
            if !submitted.isEmpty { submit(submitted) }
        }
    }

    // MARK: Field and suggestions

    #if os(iOS)
    /// iPhone: MeTube hides the system tab bar (where Search's field would live), so the field is here.
    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search YouTube", text: $query)
                .focused($fieldFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .onSubmit { submit(query) }
            if !query.isEmpty {
                Button { query = ""; fieldFocused = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear")
                .transition(.opacity)
            }
        }
        .font(.system(size: 17))
        .padding(.horizontal, 16)
        .frame(height: 48)
        .glassEffect(.regular.interactive(), in: .capsule)
        .animation(.smooth(duration: 0.2), value: query.isEmpty)
    }
    #endif

    private var showsSuggestions: Bool {
        #if os(iOS)
        fieldFocused && (query.isEmpty ? !recents.isEmpty : query != submitted || results.isEmpty)
        #else
        false
        #endif
    }

    /// Filter chips over the results.
    private var resultsPage: some View {
        VStack(alignment: .leading, spacing: 0) {
            filterBar
                .padding(.horizontal, Layout.pagePadding)
                #if os(macOS)
                .padding(.top, 18)
                #endif
                .padding(.bottom, 8)
            content
        }
    }

    #if os(iOS)
    /// iPhone: YouTube's suggestions while typing, recent searches before.
    private var suggestionList: some View {
        let showingRecents = query.isEmpty
        return List {
            ForEach(showingRecents ? recents : suggestions, id: \.self) { text in
                Button { submit(text) } label: {
                    HStack(spacing: 14) {
                        Image(systemName: showingRecents ? "clock.arrow.circlepath" : "magnifyingglass")
                            .foregroundStyle(.secondary)
                            .frame(width: 20)
                        Text(text).lineLimit(1)
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .overlay(alignment: .trailing) {
                    // Like YouTube: the arrow copies the suggestion into the field to keep typing.
                    Button { query = text + " " } label: {
                        Image(systemName: "arrow.up.left").font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Edit \(text)")
                }
                .swipeActions {
                    if showingRecents {
                        Button("Remove", role: .destructive) { recents = RecentSearches.remove(text) }
                    }
                }
            }
            if showingRecents {
                Button("Clear Recent Searches") { withAnimation(.smooth) { recents = RecentSearches.clear() } }
                    .foregroundStyle(Color.metubeRed)
            }
        }
        .listStyle(.plain)
        .scrollDismissesKeyboard(.immediately)
        .transition(.opacity)
    }
    #endif

    private func loadSuggestions() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text != submitted else { suggestions = []; return }
        try? await Task.sleep(for: .milliseconds(120))  // wait for a pause in typing
        guard !Task.isCancelled else { return }
        let list = (try? await YouTubeEngine.shared.searchSuggestions(text)) ?? []
        guard !Task.isCancelled else { return }
        suggestions = list
    }

    // MARK: Results

    @ViewBuilder private var content: some View {
        if isLoading && results.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            ContentUnavailableView {
                Label("Search Failed", systemImage: "exclamationmark.triangle")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("Try Again") { submit(submitted) }.buttonStyle(.glass)
            }
        } else if submitted.isEmpty {
            ContentUnavailableView("Search YouTube", systemImage: "magnifyingglass",
                                   description: Text("Find videos without ads, Shorts or tracking."))
        } else if results.isEmpty {
            ContentUnavailableView.search(text: submitted)
        } else {
            ScrollView {
                VideoGrid(videos: results) { loadMore() }
                    .padding(.horizontal, Layout.pagePadding)
                    .padding(.vertical, 12)
                if isLoadingMore { ProgressView().frame(maxWidth: .infinity).padding(.bottom, 24) }
            }
            .id(generation)  // a new search starts at the top
            #if os(iOS)
            .scrollDismissesKeyboard(.immediately)
            #endif
            // Keep the old results on screen, dimmed, while a new search loads: no blank flash.
            .opacity(isLoading ? 0.45 : 1)
            .overlay { if isLoading { ProgressView().controlSize(.large) } }
            .animation(.easeOut(duration: 0.15), value: isLoading)
        }
    }

    // MARK: Filter chips

    private var filterBar: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer {
                HStack(spacing: 8) {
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
                    if !filters.isEmpty {
                        Button { filters = SearchFilters() } label: {
                            ChipLabel(title: "Clear", symbol: "xmark", selected: false)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 4)
            }
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
        #if os(tvOS)
        .focusSection()
        #endif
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
        .buttonStyle(.plain)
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

    /// Runs a search, cancelling one still in flight.
    private func submit(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        query = trimmed
        submitted = trimmed
        suggestions = []
        #if os(iOS)
        fieldFocused = false
        #endif
        recents = RecentSearches.add(trimmed)
        generation += 1
        let mine = generation
        let filters = filters
        searchTask?.cancel()
        isLoading = true
        isLoadingMore = false  // a page still loading for the old search must not block paging
        errorMessage = nil
        next = nil
        searchTask = Task {
            do {
                let page = try await YouTubeEngine.shared.search(trimmed, filters: filters)
                guard mine == generation else { return }
                results = page.videos
                next = page.next
            } catch {
                guard mine == generation, !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                results = []
            }
            if mine == generation { isLoading = false }
        }
    }

    private func loadMore() {
        guard let token = next, !isLoadingMore, !isLoading else { return }
        let mine = generation
        isLoadingMore = true
        next = nil
        Task {
            defer { if mine == generation { isLoadingMore = false } }
            guard let page = try? await YouTubeEngine.shared.searchMore(token) else {
                if mine == generation { next = token }  // let the next scroll try again
                return
            }
            guard mine == generation else { return }
            let known = Set(results.map(\.id))
            results += page.videos.filter { !known.contains($0.id) }
            next = page.next
        }
    }
}

/// The last few searches on this device (shown before typing).
enum RecentSearches {
    private static let key = "search.recent"

    static func load() -> [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }

    static func add(_ query: String) -> [String] {
        save([query] + load().filter { $0.caseInsensitiveCompare(query) != .orderedSame })
    }

    static func remove(_ query: String) -> [String] { save(load().filter { $0 != query }) }

    static func clear() -> [String] { save([]) }

    private static func save(_ list: [String]) -> [String] {
        let trimmed = Array(list.prefix(12))
        UserDefaults.standard.set(trimmed, forKey: key)
        return trimmed
    }
}
