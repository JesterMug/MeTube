#if !os(tvOS)
import SwiftUI

/// "1.2 GB"
func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

/// Download on the watch page. Not downloaded: a menu asking which quality, with sizes. Downloading:
/// a progress ring (menu to pause or cancel). Downloaded: a checkmark (menu to delete).
struct DownloadButton: View {
    let video: VideoSummary
    /// Loaded details, for size estimates (nil while loading).
    var details: VideoDetails?
    private let downloads = DownloadManager.shared
    /// iPhone watch page: draw the label as an action pill (inside the menu's label, where iOS keeps it).
    var pill = false
    @State private var sizes: [Int: Int64] = [:]

    var body: some View {
        let item = downloads.item(video.id)
        Menu {
            switch item?.state {
            case .finished?:
                if let item { Text(verbatim: "\(item.qualityLabel) · \(formatBytes(item.bytes))") }
                if let credit = item?.license { Text(credit) }
                Button("Delete Download", systemImage: "trash", role: .destructive) { downloads.remove(video.id) }
            case .queued?:
                Text("Waiting to Download")
                Button("Cancel Download", systemImage: "xmark", role: .destructive) { downloads.remove(video.id) }
            case .downloading?, .preparing?:
                Button("Pause", systemImage: "pause") { downloads.pause(video.id) }
                Button("Cancel Download", systemImage: "xmark", role: .destructive) { downloads.remove(video.id) }
            case .paused?:
                Button("Resume", systemImage: "arrow.down") { downloads.resume(video.id) }
                Button("Cancel Download", systemImage: "xmark", role: .destructive) { downloads.remove(video.id) }
            case .failed?:
                if let error = item?.error { Text(error) }
                Button("Try Again", systemImage: "arrow.clockwise") { downloads.resume(video.id) }
                Button("Remove", systemImage: "trash", role: .destructive) { downloads.remove(video.id) }
            case nil:
                Section("Download Quality") {
                    // The video's own qualities with sizes once known; the usual choices until then.
                    ForEach(sizes.isEmpty ? DownloadManager.heights : sizes.keys.filter { $0 != DownloadManager.audio }.sorted(by: >), id: \.self) { height in
                        Button { downloads.download(video, height: height) } label: {
                            if let size = sizes[height] {
                                Text(verbatim: "\(height)p  ·  ~\(formatBytes(size))")
                            } else {
                                Text(verbatim: "\(height)p")
                            }
                        }
                    }
                }
                // For music, talks and podcasts: the sound alone, at the best quality there is.
                Section {
                    Button { downloads.download(video, height: DownloadManager.audio) } label: {
                        Label(sizes[DownloadManager.audio].map { "Audio Only  ·  ~\(formatBytes($0))" } ?? "Audio Only", systemImage: "music.note")
                    }
                } footer: {
                    Text("Best audio quality, without the picture.")
                }
            }
        } label: {
            #if os(iOS)
            // The watch page's round button: the symbol alone (a ring while it downloads).
            if pill { label(item).iconPillStyle() } else { label(item) }
            #else
            label(item)
            #endif
        }
        .menuIndicator(.hidden)
        .disabled(details?.isLive == true)
        .task(id: details?.id) {
            // Once the video has loaded: is it downloadable at all, and how big would each quality be?
            guard let details else { return }
            guard sizes.isEmpty else { return }
            sizes = await DownloadManager.estimatedSizes(for: details)
        }
        // Download → ring → check: the symbol and width animate between states.
        .animation(.morph, value: item?.state)
        #if os(iOS)
        .sensoryFeedback(.success, trigger: item?.state == .finished) { _, done in done }
        #endif
    }

    @ViewBuilder private func label(_ item: DownloadManager.Item?) -> some View {
        switch item?.state {
        case .finished?:
            Label("Downloaded", systemImage: "checkmark.circle.fill")
                .contentTransition(.symbolEffect(.replace))
        case .queued?:
            Label("Waiting", systemImage: "clock")
        case .downloading?, .preparing?, .paused?:
            Label {
                Text(item?.state == .paused ? "Paused" : "\(Int((item?.progress ?? 0) * 100))%").monospacedDigit()
            } icon: {
                ProgressRing(progress: item?.progress ?? 0, paused: item?.state == .paused)
            }
        case .failed?:
            Label("Retry Download", systemImage: "exclamationmark.arrow.circlepath")
        case nil:
            Label("Download", systemImage: "arrow.down.circle")
        }
    }
}

/// A small circular progress indicator for downloads.
struct ProgressRing: View {
    let progress: Double
    var paused = false
    var size: CGFloat = 16

    var body: some View {
        ZStack {
            Circle().stroke(.secondary.opacity(0.35), lineWidth: 2.2)
            Circle().trim(from: 0, to: max(progress, 0.02))
                .stroke(paused ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.metubeRed),
                        style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.smooth, value: progress)
        }
        .frame(width: size, height: size)
    }
}

/// "Download ▸ 1080p / 720p / …" for video menus (or Delete Download once it's saved).
struct DownloadMenuItems: View {
    let video: VideoSummary
    private let downloads = DownloadManager.shared

    var body: some View {
        if let item = downloads.item(video.id) {
            if item.state == .finished {
                Button("Delete Download", systemImage: "trash", role: .destructive) { downloads.remove(video.id) }
            } else {
                Button("Cancel Download", systemImage: "xmark") { downloads.remove(video.id) }
            }
        } else {
            Menu("Download", systemImage: "arrow.down.circle") {
                ForEach(DownloadManager.heights, id: \.self) { height in
                    Button { downloads.download(video, height: height) } label: { Text(verbatim: "\(height)p") }
                }
                Button("Audio Only", systemImage: "music.note") { downloads.download(video, height: DownloadManager.audio) }
            }
        }
    }
}

/// A small mark in a thumbnail's corner: downloaded, downloading (how far along), or waiting its turn.
struct DownloadedBadge: View {
    let id: String

    var body: some View {
        let item = DownloadManager.shared.item(id)
        switch item?.state {
        case .queued?:
            mark("clock.fill", label: "Waiting to Download")
        case .preparing?, .downloading?, .paused?:
            ProgressRing(progress: item?.progress ?? 0, paused: item?.state == .paused, size: 12)
                .padding(4)
                .background(.black.opacity(0.55), in: .circle)
                .padding(6)
                .accessibilityElement()
                .accessibilityLabel(item?.state == .paused ? "Download Paused" : "Downloading")
        case .finished?:
            mark("arrow.down.circle.fill", label: "Downloaded")
        default:
            EmptyView()
        }
    }

    private func mark(_ symbol: String, label: String) -> some View {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.black.opacity(0.55))
                .padding(6)
                .accessibilityLabel(label)
    }
}

// MARK: - Downloads page

/// Everything downloaded (and downloading), with sizes, total space, and delete.
struct DownloadsView: View {
    private let downloads = DownloadManager.shared
    @State private var confirmDeleteAll = false
    @State private var query = ""

    private var shownItems: [DownloadManager.Item] {
        guard !query.isEmpty else { return downloads.items }
        return downloads.items.filter {
            ListSearch.matches(query, title: $0.summary.title.isEmpty ? ($0.details?.title ?? "") : $0.summary.title,
                               author: $0.summary.author ?? $0.details?.author)
        }
    }

    var body: some View {
        Group {
            if downloads.items.isEmpty {
                ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                                       description: Text("Download a video from its page or menu to watch it offline."))
            } else if shownItems.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                let music = shownItems.filter(\.isMusic), videos = shownItems.filter { !$0.isMusic }
                List {
                    section("Videos", videos, isLast: music.isEmpty)
                    section("Music", music, isLast: true)
                }
                #if os(macOS)
                .listStyle(.inset)
                #else
                .listStyle(.plain)
                #endif
            }
        }
        .navigationTitle("Downloads")
        .navigationSubtitle(downloads.items.isEmpty ? "" : summaryLine)
        .listSearch($query, prompt: "Search Downloads")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Toggle("Remove When Watched", isOn: Binding(get: { downloads.autoTidy }, set: { downloads.autoTidy = $0 }))
                    Button("Delete All Downloads…", systemImage: "trash", role: .destructive) { confirmDeleteAll = true }
                        .disabled(downloads.items.isEmpty)
                } label: {
                    Label("Download Options", systemImage: "ellipsis")
                }
                // On the button that asked, not the page.
                .confirmationDialog("Delete all downloads?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                    Button("Delete \(formatBytes(downloads.totalBytes))", role: .destructive) {
                        withAnimation(.smooth) { downloads.removeAll() }
                    }
                } message: {
                    Text("They're removed from this device only.")
                }
            }
        }
    }

    /// Videos, or Music (songs, and anything kept as sound alone): left out when it has none.
    @ViewBuilder private func section(_ title: String, _ items: [DownloadManager.Item], isLast: Bool) -> some View {
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    row(item)
                        .swipeActions {
                            Button(item.state == .finished ? "Delete" : "Cancel",
                                   systemImage: item.state == .finished ? "trash" : "xmark") {
                                downloads.remove(item.id)
                            }
                            .tint(.red)
                        }
                        .swipeActions(edge: .leading) {
                            if item.state == .failed {
                                Button("Try Again", systemImage: "arrow.clockwise") { downloads.resume(item.id) }
                                    .tint(.blue)
                            }
                        }
                        .contextMenu {
                            if item.state == .downloading { Button("Pause", systemImage: "pause") { downloads.pause(item.id) } }
                            if item.state == .paused {
                                Button("Resume", systemImage: "arrow.down") { downloads.resume(item.id) }
                            } else if item.state == .failed {
                                Button("Try Again", systemImage: "arrow.clockwise") { downloads.resume(item.id) }
                            }
                            Button(item.state == .finished ? "Delete Download" : "Cancel Download",
                                   systemImage: "trash", role: .destructive) {
                                downloads.remove(item.id)
                            }
                        }
                }
            } header: {
                Text(title)
            } footer: {
                // (Only words that stay put: the counts are under the title, so a delete changes no footer.)
                if isLast, downloads.autoTidy { Text("Watched videos are removed automatically.") }
            }
        }
    }

    /// "3 videos · 2 songs · 1.2 GB": what's here and the room it takes, under the title.
    private var summaryLine: String {
        let songs = downloads.items.filter(\.isMusic).count, videos = downloads.items.count - songs
        var parts: [String] = []
        if videos > 0 { parts.append("\(videos) video\(videos == 1 ? "" : "s")") }
        if songs > 0 { parts.append("\(songs) song\(songs == 1 ? "" : "s")") }
        parts.append(formatBytes(downloads.totalBytes))
        if downloads.savedBytes > 0 { parts.append("\(formatBytes(downloads.savedBytes)) saved") }
        return parts.joined(separator: " · ")
    }

    private func row(_ item: DownloadManager.Item) -> some View {
        NavigationLink(value: Route.video(item.summary)) {
            HStack(spacing: 14) {
                thumbnail(item)
                    .frame(width: 128, height: 72)
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.summary.title.isEmpty ? (item.details?.title ?? "") : item.summary.title)
                        .font(.system(size: 15, weight: .semibold)).lineLimit(3)
                    // The channel, then the download's state on its own line.
                    if let channel = channel(item) {
                        Text(channel).font(.system(size: 12.5)).foregroundStyle(.muted).lineLimit(1)
                    }
                    Text(detail(item)).font(.system(size: 12.5)).foregroundStyle(.muted).lineLimit(2)
                    if item.state != .finished {
                        ProgressView(value: item.progress)
                            .tint(item.state == .downloading ? Color.metubeRed : .secondary)
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .disabled(item.state != .finished)
    }

    @ViewBuilder private func thumbnail(_ item: DownloadManager.Item) -> some View {
        let local = DownloadManager.thumbnailFile(for: item.id)
        RemoteImage(url: Self.hasPicture(item.id, at: local) ? local : item.summary.thumbnail.flatMap(URL.init(string:)),
                    maxPixels: 400) {
            Rectangle().fill(.quaternary)
        }
    }

    /// Whether its picture was saved with it: once found, not looked for on disk again each time a row is drawn.
    @MainActor private static var pictured = Set<String>()
    @MainActor private static func hasPicture(_ id: String, at file: URL) -> Bool {
        if pictured.contains(id) { return true }
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        pictured.insert(id)
        return true
    }

    private func channel(_ item: DownloadManager.Item) -> String? {
        let channel = item.summary.author ?? item.details?.author ?? ""
        return channel.isEmpty ? nil : channel
    }

    private func detail(_ item: DownloadManager.Item) -> String {
        switch item.state {
        case .finished: "\(item.qualityLabel) · \(formatBytes(item.bytes))" + (item.license != nil ? " · CC BY" : "")
        case .downloading: "Downloading \(Int(item.progress * 100))% · \(item.qualityLabel)"
        case .queued: "Waiting"
        case .preparing: "Preparing…"
        case .paused: "Paused · \(Int(item.progress * 100))%"
        case .failed: item.error ?? "Failed"
        }
    }
}

#endif
