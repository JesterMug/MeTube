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
                Button("Delete Download", systemImage: "trash", role: .destructive) {
                    downloads.remove(video.id)
                    AppState.front?.announce("Download Deleted")
                }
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
        .feels(.done, trigger: item?.state == .finished) { _, done in done }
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
                .animation(.soft, value: progress)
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
                Button("Delete Download", systemImage: "trash", role: .destructive) {
                    downloads.remove(video.id)
                    AppState.front?.announce("Download Deleted")
                }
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
        let _ = SpeedLog.count("download badges drawn")
        let item = DownloadManager.shared.mark(for: id)
        switch item.state {
        case .queued?:
            mark("clock.fill", label: "Waiting to Download")
        case .preparing?, .downloading?, .paused?:
            ProgressRing(progress: item.progress, paused: item.state == .paused, size: 12)
                .padding(4)
                .background(.black.opacity(0.55), in: .circle)
                .padding(6)
                .accessibilityElement()
                .accessibilityLabel(item.state == .paused ? "Download Paused" : "Downloading")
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
    /// Nil: everything, with Videos and Music each a page of its own. True: Music's page, false: Videos'.
    var music: Bool? = nil
    private let downloads = DownloadManager.shared
    @State private var confirmDeleteAll = false
    @State private var query = ""
    @ScaledMetric(relativeTo: .headline) private var textScale: CGFloat = 1
    private var iconScale: CGFloat { min(max(1, textScale), 1.6) }
    @Environment(\.dynamicTypeSize) private var typeSize

    private var pageItems: [DownloadManager.Item] {
        guard let music else { return downloads.items }
        return downloads.items.filter { $0.isMusic == music }
    }

    private var shownItems: [DownloadManager.Item] {
        guard !query.isEmpty else { return pageItems }
        return pageItems.filter {
            ListSearch.matches(query, title: $0.summary.title.isEmpty ? ($0.details?.title ?? "") : $0.summary.title,
                               author: $0.summary.author ?? $0.details?.author)
        }
    }

    var body: some View {
        Group {
            if pageItems.isEmpty {
                ContentUnavailableView(music == true ? "No Music" : music == false ? "No Videos" : "No Downloads",
                                       systemImage: "arrow.down.circle",
                                       description: Text("Download a video from its page or menu to watch it offline."))
            } else if shownItems.isEmpty {
                ContentUnavailableView.search(text: query)
            } else {
                let songs = shownItems.filter(\.isMusic), videos = shownItems.filter { !$0.isMusic }
                List {
                    if music == nil, query.isEmpty, !songs.isEmpty, !videos.isEmpty {
                        // Both kinds: each opens to a page of its own, so Music isn't under every video.
                        Section {
                            kindLink(music: false, videos)
                            kindLink(music: true, songs)
                        }
                        section("Downloading", shownItems.filter { $0.state != .finished }, isLast: true)
                    } else {
                        if music != nil, query.isEmpty { playButtons }
                        section(music == nil ? "Videos" : "", videos, isLast: songs.isEmpty)
                        section(music == nil ? "Music" : "", songs, isLast: true)
                    }
                }
                #if os(macOS)
                .listStyle(.inset)
                #else
                .listStyle(.plain)
                #endif
            }
        }
        .navigationTitle(music == true ? "Music" : music == false ? "Videos" : "Downloads")
        .houseLights(.video(pageItems.first?.id))
        .navigationSubtitle(pageItems.isEmpty ? "" : summaryLine)
        .listSearch($query, in: music == true ? "Music" : music == false ? "Videos" : "Downloads")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Toggle("Remove Watched Downloads", isOn: Binding(get: { downloads.autoTidy }, set: { downloads.autoTidy = $0 }))
                    Button(music == true ? "Delete All Music…" : music == false ? "Delete All Videos…" : "Delete All Downloads…",
                           systemImage: "trash", role: .destructive) { confirmDeleteAll = true }
                        .disabled(pageItems.isEmpty)
                } label: {
                    Label("Download Options", systemImage: "ellipsis")
                }
                // On the button that asked, not the page.
                .confirmationDialog(music == true ? "Delete all downloaded music?" : music == false ? "Delete all downloaded videos?" : "Delete all downloads?",
                                    isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                    // (Only what this page lists: Music leaves the videos alone, and the reverse.)
                    Button("Delete \(formatBytes(pageItems.reduce(0) { $0 + $1.bytes }))", role: .destructive) {
                        withAnimation(.soft) { downloads.remove(all: pageItems.map(\.id)) }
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
                        // (Clear, or a tapped row would stay grey behind the player: see History.)
                        .listRowBackground(Color.clear)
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
                if !title.isEmpty { Text(title) }
            } footer: {
                // (Only words that stay put: the counts are under the title, so a delete changes no footer.)
                if isLast, downloads.autoTidy { Text("Watched videos are removed automatically.") }
            }
        }
    }

    /// "3 videos · 2 songs · 1.2 GB": what's here and the room it takes, under the title.
    private var summaryLine: String {
        let songs = pageItems.filter(\.isMusic).count, videos = pageItems.count - songs
        var parts: [String] = []
        if videos > 0 { parts.append("\(videos) video\(videos == 1 ? "" : "s")") }
        if songs > 0 { parts.append("\(songs) song\(songs == 1 ? "" : "s")") }
        parts.append(formatBytes(music == nil ? downloads.totalBytes : pageItems.reduce(0) { $0 + $1.bytes }))
        if music == nil, downloads.savedBytes > 0 { parts.append("\(formatBytes(downloads.savedBytes)) saved") }
        return parts.joined(separator: " · ")
    }

    /// Videos or Music, with how many and their size, opening to its own page.
    private func kindLink(music: Bool, _ items: [DownloadManager.Item]) -> some View {
        NavigationLink(value: Route.downloadsOf(music: music)) {
            HStack(spacing: 14) {
                // (Both filled, as a pair should be.)
                Image(systemName: music ? "music.note.list" : "play.rectangle.fill")
                    // (Grows with the text beside it, its square with it.)
                    .font(.system(size: 20 * iconScale, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44 * iconScale, height: 44 * iconScale)
                    .background(music ? Color.pink.gradient : Color.metubeRed.gradient, in: .rect(cornerRadius: Corner.picture, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(music ? "Music" : "Videos").font(.headline)
                    Text("\(items.count) \(music ? (items.count == 1 ? "song" : "songs") : (items.count == 1 ? "video" : "videos")) · \(formatBytes(items.reduce(0) { $0 + $1.bytes }))")
                        .font(.subheadline).foregroundStyle(.muted)
                }
            }
            .padding(.vertical, 4)
        }
    }

    /// Play and Shuffle, over a page of one kind.
    private var playButtons: some View {
        HStack(spacing: 12) {
            Button { play(shuffled: false) } label: {
                Label("Play", systemImage: "play.fill").lineLimit(1).fixedSize().frame(maxWidth: .infinity)
            }
            .leadsPlayRow()
            Button { play(shuffled: true) } label: {
                Label("Shuffle", systemImage: "shuffle").lineLimit(1).fixedSize().frame(maxWidth: .infinity)
            }
        }
        .labelStyle(.titleAndIcon)
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.large)
        .fontWeight(.semibold)
        .tint(.gray)
        .foregroundStyle(.primary)
        .disabled(!pageItems.contains { $0.state == .finished })
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .padding(.vertical, 6)
    }

    /// Plays this page's downloads from the top, or shuffled, one after another.
    private func play(shuffled: Bool) {
        let ready = pageItems.filter { $0.state == .finished }.map(\.summary)
        let id = PlayQueue.downloadsPrefix + (music == true ? "music" : "videos")
        guard let first = PlayQueue.shared.play(list: id, name: music == true ? "Downloaded Music" : "Downloaded Videos",
                                                videos: ready, shuffled: shuffled) else { return }
        DeepLinkRouter.shared.open(.video(id: first.id, title: first.title))
    }

    private func row(_ item: DownloadManager.Item) -> some View {
        // The picture above the words at the largest text sizes, which need the row's width.
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 14))
        return HStack(spacing: 8) {
            link(item, layout)
            // What can be done about one that isn't on its way, without knowing to swipe or hold the row.
            switch item.state {
            case .downloading: control("Pause", "pause.fill") { downloads.pause(item.id) }
            case .paused: control("Resume", "arrow.down") { downloads.resume(item.id) }
            case .failed: control("Try Again", "arrow.clockwise") { downloads.resume(item.id) }
            case .queued, .preparing, .finished: EmptyView()
            }
        }
    }

    private func control(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(title, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .font(.body.weight(.semibold))
            .foregroundStyle(.accentWords)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .buttonStyle(.borderless)
            .help(title)
    }

    private func link(_ item: DownloadManager.Item, _ layout: AnyLayout) -> some View {
        NavigationLink(value: Route.video(item.summary)) {
            layout {
                thumbnail(item)
                    .frame(width: 128, height: 72)
                    .clipShape(.rect(cornerRadius: Corner.picture, style: .continuous))
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.summary.title.isEmpty ? (item.details?.title ?? "") : item.summary.title)
                        .font(.subheadline.weight(.semibold)).lineLimit(3)
                    // The channel, then the download's state on its own line.
                    if let channel = channel(item) {
                        Text(channel).font(.caption).foregroundStyle(.muted).lineLimit(1)
                    }
                    Text(detail(item)).font(.caption).foregroundStyle(.muted).lineLimit(2)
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

/// Downloaded videos, or songs, in a row on Home while there's no connection: what can play now.
struct DownloadedShelf: View {
    let music: Bool
    private let downloads = DownloadManager.shared

    private var items: [DownloadManager.Item] {
        downloads.items.filter { $0.state == .finished && $0.isMusic == music }.sorted { $0.addedAt > $1.addedAt }
    }

    var body: some View {
        let items = items
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                NavigationLink(value: Route.downloadsOf(music: music)) {
                    HStack(spacing: 4) {
                        Text(music ? "Downloaded Music" : "Downloaded Videos").sectionTitle()
                        Image(systemName: "chevron.forward").font(.title3.weight(.semibold)).foregroundStyle(.muted)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(.isHeader)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(items.prefix(20)) { item in
                            NavigationLink(value: Route.video(item.summary)) { card(item) }
                                .buttonStyle(.plain)
                        }
                    }
                    .scrollTargetLayout()
                }
                .scrollTargetBehavior(.viewAligned)
                .scrollIndicators(.hidden)
                .shelfScrolling()
            }
        }
    }

    private var width: CGFloat { music ? 124 : 220 }

    private func card(_ item: DownloadManager.Item) -> some View {
        let title = item.summary.title.isEmpty ? (item.details?.title ?? "") : item.summary.title
        let channel = item.summary.author ?? item.details?.author ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            RemoteImage(url: DownloadManager.thumbnailFile(for: item.id), maxPixels: 480, trimsBars: true) {
                Rectangle().fill(.quaternary)
            }
            .scaledToFill()
            .frame(width: width, height: music ? width : width * 9 / 16)
            .clipShape(.rect(cornerRadius: Corner.picture, style: .continuous))
            Text(music ? WatchKind.songTitle(title, artist: WatchKind.artistName(fromChannel: channel)) : title)
                .font(.subheadline.weight(.semibold)).lineLimit(music ? 1 : 2)
            if !channel.isEmpty {
                Text(music ? WatchKind.artistName(fromChannel: channel) : channel)
                    .font(.footnote).foregroundStyle(.muted).lineLimit(1)
            }
        }
        .frame(width: width, alignment: .leading)
        .contentShape(.rect)
        .hoverLift()
        .accessibilityElement(children: .combine)
    }
}

#endif
