import SwiftUI

struct RootView: View {
    @State private var path: [VideoSummary] = []
    @State private var query = ""
    @State private var submittedQuery = ""
    @State private var results: [VideoSummary] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationTitle(submittedQuery.isEmpty ? "NativeTube" : submittedQuery)
                .searchable(text: $query, placement: .toolbar, prompt: "Search YouTube")
                .onSubmit(of: .search) { Task { await runSearch() } }
                .navigationDestination(for: VideoSummary.self) { WatchView(summary: $0) }
        }
    }

    @ViewBuilder private var content: some View {
        if isLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage {
            ContentUnavailableView("Something went wrong", systemImage: "exclamationmark.triangle", description: Text(errorMessage))
        } else if results.isEmpty {
            ContentUnavailableView(
                submittedQuery.isEmpty ? "Search for something to watch" : "No results",
                systemImage: "play.rectangle",
                description: Text(submittedQuery.isEmpty ? "Use the search field in the toolbar." : "Try a different search.")
            )
        } else {
            VideoGrid(videos: results) { path.append($0) }
        }
    }

    private func runSearch() async {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        submittedQuery = trimmed
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do { results = try await YouTubeEngine.shared.search(trimmed) }
        catch { errorMessage = error.localizedDescription; results = [] }
    }
}

struct VideoGrid: View {
    let videos: [VideoSummary]
    let open: (VideoSummary) -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 260, maximum: 360), spacing: 20)], spacing: 28) {
                ForEach(videos) { video in
                    Button { open(video) } label: { VideoCard(video: video) }
                        .buttonStyle(.plain)
                }
            }
            .padding(24)
        }
    }
}

struct VideoCard: View {
    let video: VideoSummary
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .bottomTrailing) {
                AsyncImage(url: video.thumbnail.flatMap(URL.init(string:))) { image in
                    image.resizable().aspectRatio(contentMode: .fill)
                } placeholder: {
                    Rectangle().fill(.quaternary)
                }
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                if let duration = video.duration {
                    Text(duration)
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4))
                        .foregroundStyle(.white)
                        .padding(6)
                }
            }
            .scaleEffect(isHovering ? 1.02 : 1)
            .animation(.easeOut(duration: 0.15), value: isHovering)

            Text(video.title)
                .font(.headline)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            Text([video.author, video.views, video.published].compactMap { $0 }.joined(separator: " · "))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
    }
}
