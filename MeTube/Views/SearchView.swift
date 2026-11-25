import SwiftUI

/// Search YouTube (videos). Shorts are filtered out by the engine.
struct SearchView: View {
    var initialQuery: String? = nil
    @Environment(AppState.self) private var appState
    @State private var handledSearch = 0
    @State private var handledFocus = 0
    #if os(iOS)
    @State private var dictation = Dictation()
    @Environment(\.openURL) private var openURL
    #endif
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
    /// Whether the search field has the keyboard; a search puts it away so the results are visible.
    @FocusState private var fieldFocused: Bool
    /// The field's active (editing) state; see `submit`.
    @State private var searchActive = false

    #if os(iOS)
    /// The system's own place for it: in the search tab's bar at the bottom (the Apple Music way).
    private static let fieldPlacement = SearchFieldPlacement.automatic
    #else
    private static let fieldPlacement = SearchFieldPlacement.automatic
    #endif

    var body: some View {
        resultsPage
            .navigationTitle(submitted.isEmpty ? "Search" : submitted)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)  // the field is the header; a large title only adds a gap
            #endif
            // The system search field: under the title on iPhone, in the toolbar on Mac, the keyboard on TV.
            #if os(tvOS)
            .searchable(text: $query, prompt: "Search YouTube")
            #else
            .searchable(text: $query, isPresented: $searchActive, placement: Self.fieldPlacement, prompt: "Search YouTube")
            .searchFocused($fieldFocused)
            #endif
            .searchSuggestions {
                ForEach(query.isEmpty ? recents : suggestions, id: \.self) { text in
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
            .task(id: query) { await loadSuggestions() }
            .task {
                if let initialQuery, submitted.isEmpty { submit(initialQuery) }
                runPendingSearch()  // the palette may have asked before this tab first appeared
            }
            .onChange(of: appState.searchRequest?.serial) { runPendingSearch() }
            #if os(iOS)
            // The microphone sits inside the search field, at its trailing end.
            .background(SearchFieldMic(isListening: dictation.isListening, text: query, searchActive: searchActive) { toggleDictation() })
            .alert("Microphone Access Needed", isPresented: $dictation.needsPermission) {
                Button("Not Now", role: .cancel) {}
                Button("Open Settings") { openURL(URL(string: UIApplication.openSettingsURLString)!) }
            } message: {
                Text("Allow the microphone and speech recognition for KoTube in Settings to search by voice.")
            }
            .onChange(of: appState.searchFocusSerial) { openField() }
            .task { openField() }  // the tab was just picked: the page is only now being built
            #endif
            .onChange(of: filters) {
                if !submitted.isEmpty { submit(submitted) }
            }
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// YouTube's suggestions while typing (recent searches show before typing).
    private func loadSuggestions() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text != submitted else { suggestions = []; return }
        try? await Task.sleep(for: .milliseconds(70))  // wait for a pause in typing
        guard !Task.isCancelled else { return }
        let list = (try? await YouTubeEngine.shared.searchSuggestions(text)) ?? []
        // Searched meanwhile: late suggestions mustn't pop up over the results.
        guard !Task.isCancelled, text != submitted else { return }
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

    #if os(iOS)
    /// Search by voice: the words fill the field as they're spoken, and the search runs when it stops.
    private func toggleDictation() {
        dictation.toggle(onText: { query = $0 }, onFinish: { text in
            let spoken = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !spoken.isEmpty { submit(spoken) }
        })
    }

    /// Puts the cursor in the field (and the keyboard up) once per request from the tab bar.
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
    private func submit(_ text: String) {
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
        recents = RecentSearches.add(trimmed)
        generation += 1
        let mine = generation
        let filters = filters
        searchTask?.cancel()
        isLoadingMore = false  // a page still loading for the old search must not block paging
        errorMessage = nil
        // Seen a moment ago: show it straight away.
        if let cached = SearchCache.results(for: trimmed, filters) {
            results = cached.videos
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

#if os(iOS)
import UIKit

/// A microphone inside the system search field (SwiftUI has no slot for one): found in the view tree and
/// given as the field's trailing view, red and filled while listening.
private struct SearchFieldMic: UIViewRepresentable {
    let isListening: Bool
    /// The field's text and active state only prompt a re-check: the system rebuilds the field's views.
    let text: String
    let searchActive: Bool
    let action: () -> Void

    func makeUIView(context: Context) -> Probe { Probe() }

    func updateUIView(_ view: Probe, context: Context) {
        view.action = action
        view.isListening = isListening
        for delay in [0.0, 0.2, 0.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak view] in view?.install() }
        }
    }

    final class Probe: UIView {
        var action: () -> Void = {}
        var isListening = false
        private var button: UIButton?

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
        }
        required init?(coder: NSCoder) { fatalError() }

        func install() {
            guard let window, let field = Self.searchField(in: window) else { return }
            let mic: UIButton
            if let button, field.rightView === button {
                mic = button
            } else {
                mic = UIButton(type: .system)
                mic.frame = CGRect(x: 0, y: 0, width: 34, height: 34)
                mic.addAction(UIAction { [weak self] _ in self?.action() }, for: .touchUpInside)
                mic.accessibilityLabel = "Search by Voice"
                button = mic
                field.rightView = mic
                field.rightViewMode = .always
            }
            let symbol = UIImage.SymbolConfiguration(pointSize: 16, weight: .medium)
            mic.setImage(UIImage(systemName: isListening ? "mic.fill" : "mic", withConfiguration: symbol), for: .normal)
            mic.tintColor = isListening ? UIColor(named: "AccentColor") ?? .systemRed : .secondaryLabel
            mic.accessibilityLabel = isListening ? "Stop Listening" : "Search by Voice"
        }

        private static func searchField(in view: UIView) -> UISearchTextField? {
            if let field = view as? UISearchTextField { return field }
            for sub in view.subviews { if let found = searchField(in: sub) { return found } }
            return nil
        }
    }
}
#endif
