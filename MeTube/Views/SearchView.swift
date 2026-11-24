import SwiftUI

/// Search YouTube (videos). Shorts are filtered out by the engine.
struct SearchView: View {
    var initialQuery: String? = nil
    @Environment(AppState.self) private var appState
    @State private var handledSearch = 0
    @State private var query = ""
    @State private var submitted = ""
    @State private var results: [VideoSummary] = []
    @State private var filters = SearchFilters()
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
            filterBar
                .padding(.horizontal, Layout.pagePadding)
            content
        }
        .padding(.top, Layout.sectionSpacing)
        .navigationTitle(submitted.isEmpty ? "Search" : submitted)
        .searchable(text: $query, prompt: "Search YouTube")
        .onSubmit(of: .search) { Task { await run() } }
        .task {
            if let initialQuery, submitted.isEmpty {
                query = initialQuery
                await run()
            }
            runPendingSearch()  // the palette may have asked before this tab first appeared
        }
        .onChange(of: appState.searchRequest?.serial) { runPendingSearch() }
        .onChange(of: filters) {
            if !submitted.isEmpty { Task { await run() } }
        }
    }

    @ViewBuilder private var content: some View {
        if isLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            ContentUnavailableView("Search Failed", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
        } else if submitted.isEmpty {
            ContentUnavailableView("Search YouTube", systemImage: "magnifyingglass",
                                   description: Text("Find videos without ads, Shorts or tracking."))
        } else if results.isEmpty {
            ContentUnavailableView.search(text: submitted)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                    Text(results.count == 1 ? "1 result" : "\(results.count) results")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    VideoGrid(videos: results)
                }
                .padding(Layout.pagePadding)
            }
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
        query = request.query
        Task { await run() }
    }

    private func run() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        submitted = trimmed
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do { results = try await YouTubeEngine.shared.search(trimmed, filters: filters) }
        catch { errorMessage = error.localizedDescription; results = [] }
    }
}
