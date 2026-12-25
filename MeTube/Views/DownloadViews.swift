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
    /// Sizes worked out already (in a menu there's no time to).
    var known: [Int: Int64] = [:]
    @State private var worked: [Int: Int64] = [:]
    private var sizes: [Int: Int64] { worked.isEmpty ? known : worked }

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
            label(item)
        }
        .menuIndicator(.hidden)
        .disabled(details?.isLive == true)
        .task(id: details?.id) {
            // Once the video has loaded: is it downloadable at all, and how big would each quality be?
            guard let details else { return }
            guard sizes.isEmpty else { return }
            worked = await DownloadManager.estimatedSizes(for: details)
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

/// Everything downloaded (and downloading): the room it takes, then the videos and the music, together or apart.
struct DownloadsView: View {
    /// Nil: everything. True: music only, false: videos only.
    @State private var music: Bool?
    /// The one pointed at in the strip.
    @State private var named: String?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var isCompact: Bool { sizeClass == .compact }
    #else
    private let isCompact = false
    #endif

    init(music: Bool? = nil) { _music = State(initialValue: music) }

    private var hasBoth: Bool { downloads.items.contains(where: \.isMusic) && downloads.items.contains { !$0.isMusic } }

    /// What the page lists. (With only one kind left there's nothing to choose between, whatever was chosen before.)
    private var kind: Bool? { hasBoth ? music : nil }

    private let downloads = DownloadManager.shared
    @State private var confirmDeleteAll = false
    @State private var query = ""
    @ScaledMetric(relativeTo: .headline) private var textScale: CGFloat = 1
    private var iconScale: CGFloat { min(max(1, textScale), 1.6) }
    @Environment(\.dynamicTypeSize) private var typeSize

    private var pageItems: [DownloadManager.Item] {
        guard let kind else { return downloads.items }
        return downloads.items.filter { $0.isMusic == kind }
    }

    private var shownItems: [DownloadManager.Item] {
        guard !query.isEmpty else { return pageItems }
        // (Through all of them: Videos and Music aren't on screen to choose between.)
        return downloads.items.filter {
            ListSearch.matches(query, title: $0.summary.title.isEmpty ? ($0.details?.title ?? "") : $0.summary.title,
                               author: $0.summary.author ?? $0.details?.author)
        }
    }

    var body: some View {
        Group {
            if pageItems.isEmpty {
                EmptyPage("No Downloads", symbol: "arrow.down.circle", "Download a video from its page or menu to watch it offline.")
            } else if isCompact || typeSize.isAccessibilitySize {
                rows
            } else {
                pictures
            }
        }
        .animation(.soft, value: music)
        .navigationTitle("Downloads")
        .houseLights(.video(pageItems.first?.id))
        .listSearch($query, in: "Downloads")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Toggle("Remove Watched Downloads", isOn: Binding(get: { downloads.autoTidy }, set: { downloads.autoTidy = $0 }))
                    Button(kind == true ? "Delete All Music…" : kind == false ? "Delete All Videos…" : "Delete All Downloads…",
                           systemImage: "trash", role: .destructive) { confirmDeleteAll = true }
                        .disabled(pageItems.isEmpty)
                } label: {
                    Label("Download Options", systemImage: "ellipsis")
                }
                // On the button that asked, not the page.
                .confirmationDialog(kind == true ? "Delete all downloaded music?" : kind == false ? "Delete all downloaded videos?" : "Delete all downloads?",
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
        .namesItself(!pageItems.isEmpty && query.isEmpty)
    }

    // MARK: The head of the page

    private var heading: some View {
        VStack(alignment: .leading, spacing: isCompact ? 16 : 22) {
            HStack(alignment: .lastTextBaseline, spacing: 14) {
                // (Side by side where the whole of it fits, else the counts under the name.)
                ViewThatFits(in: .horizontal) {
                    if !isCompact { HStack(alignment: .lastTextBaseline, spacing: 18) { pageName; counts.lineLimit(1) } }
                    VStack(alignment: .leading, spacing: 5) { pageName; counts.lineLimit(2) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !isCompact, hasBoth { kinds }
            }
            // The room each takes.
            let sized = pageItems.filter { $0.bytes > 0 }
            if sized.count > 1 {
                VStack(alignment: .leading, spacing: 8) {
                    LengthStrip(items: sized.sorted { $0.bytes > $1.bytes }.map { item in
                        .init(id: item.id, title: name(item), weight: Int(item.bytes / 1_000), detail: formatBytes(item.bytes),
                              picture: DownloadManager.thumbnailFile(for: item.id))
                    }, picked: named, height: isCompact ? 54 : 62) { named = named == $0.id ? nil : $0.id }
                    if let item = sized.first(where: { $0.id == named }) {
                        Text("\(name(item)), \(formatBytes(item.bytes))").font(.footnote).foregroundStyle(.muted).lineLimit(1).transition(.opacity)
                    }
                }
                .animation(.press, value: named)
            }
            if isCompact, hasBoth { kinds }
            playButtons
        }
    }

    private var pageName: some View {
        Text("Downloads")
            #if os(macOS)
            .font(.system(size: 44, weight: .bold)).tracking(-1.2)
            #else
            .font(.largeTitle.weight(.bold)).tracking(-0.8)
            #endif
            .lineLimit(1).minimumScaleFactor(0.7)
            .accessibilityAddTraits(.isHeader)
    }

    private var counts: some View {
        Text(summaryLine).font(.subheadline.monospacedDigit()).foregroundStyle(.muted).contentTransition(.numericText())
    }

    private var kinds: some View {
        PillTabs([(nil, "All"), (false, "Videos"), (true, "Music")], selection: $music)
            .frame(maxWidth: isCompact ? .infinity : 280)
            .accessibilityLabel("Videos or music")
    }

    private func name(_ item: DownloadManager.Item) -> String { item.summary.title.isEmpty ? (item.details?.title ?? "") : item.summary.title }

    // MARK: The downloads

    /// iPhone: rows, each swiped away.
    private var rows: some View {
        List {
            if query.isEmpty {
                heading
                    .listRowInsets(EdgeInsets(top: 4, leading: Layout.pagePadding, bottom: 14, trailing: Layout.pagePadding))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .buttonStyle(.borderless)
            }
            if shownItems.isEmpty { ContentUnavailableView.search(text: query).listRowSeparator(.hidden).listRowBackground(Color.clear) }
            section("", ordered, isLast: true)
        }
        .listStyle(.plain)
        .navigationLinkIndicatorVisibility(.hidden)
    }

    /// The Mac and iPad: pictures, with a ring on the ones on their way.
    private var pictures: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                if query.isEmpty { heading }
                if shownItems.isEmpty { ContentUnavailableView.search(text: query).frame(maxWidth: .infinity, minHeight: 240) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: Layout.gridSpacing, alignment: .top)], alignment: .leading, spacing: 24) {
                    ForEach(ordered) { item in
                        DownloadCard(item: item, name: name(item), channel: channel(item), detail: detail(item))
                            .contextMenu { menu(item) }
                    }
                }
                if downloads.autoTidy { Text("Watched videos are removed automatically.").font(.footnote).foregroundStyle(.muted) }
            }
            .padding(.horizontal, Layout.sidePadding).padding(.top, 14).padding(.bottom, Layout.pagePadding)
        }
    }

    /// The ones on their way first.
    private var ordered: [DownloadManager.Item] {
        let shown = shownItems
        return shown.filter { $0.state != .finished } + shown.filter { $0.state == .finished }
    }

    @ViewBuilder private func menu(_ item: DownloadManager.Item) -> some View {
        if item.state == .finished {
            VideoContextMenu(video: item.summary)
            Divider()
        }
        if item.state == .downloading { Button("Pause", systemImage: "pause") { downloads.pause(item.id) } }
        if item.state == .paused {
            Button("Resume", systemImage: "arrow.down") { downloads.resume(item.id) }
        } else if item.state == .failed {
            Button("Try Again", systemImage: "arrow.clockwise") { downloads.resume(item.id) }
        }
        if item.state != .finished {
            Button("Cancel Download", systemImage: "trash", role: .destructive) { downloads.remove(item.id) }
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
                        .listRowSeparator(.hidden)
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
        parts.append(formatBytes(kind == nil ? downloads.totalBytes : pageItems.reduce(0) { $0 + $1.bytes }))
        if kind == nil, downloads.savedBytes > 0 { parts.append("\(formatBytes(downloads.savedBytes)) saved") }
        return parts.joined(separator: " · ")
    }

    private var playButtons: some View {
        ListButtons {
            Button { play(shuffled: false) } label: { Label("Play", systemImage: "play.fill").lineLimit(1).fixedSize().frame(maxWidth: isCompact ? .infinity : nil) }
        } more: {
            Button("Shuffle", systemImage: "shuffle") { play(shuffled: true) }.help("Play them in any order")
        }
        .disabled(!pageItems.contains { $0.state == .finished })
    }

    /// Plays this page's downloads from the top, or shuffled, one after another.
    private func play(shuffled: Bool) {
        let ready = pageItems.filter { $0.state == .finished }.map(\.summary)
        let isMusic = kind == true || (!hasBoth && pageItems.first?.isMusic == true)
        let id = PlayQueue.downloadsPrefix + (isMusic ? "music" : kind == nil && hasBoth ? "all" : "videos")
        guard let first = PlayQueue.shared.play(list: id, name: isMusic ? "Downloaded Music" : kind == nil && hasBoth ? "Downloads" : "Downloaded Videos",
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

/// A download as a picture: how far along it is and what can be done about it, then its channel, quality and size.
private struct DownloadCard: View {
    let item: DownloadManager.Item
    let name: String
    let channel: String?
    let detail: String
    private let downloads = DownloadManager.shared
    private var isDone: Bool { item.state == .finished }

    var body: some View {
        NavigationLink(value: Route.video(item.summary)) {
            VStack(alignment: .leading, spacing: 10) {
                picture
                VStack(alignment: .leading, spacing: 3) {
                    Text(name).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                    if let channel { Text(channel).font(.subheadline).foregroundStyle(.muted).lineLimit(1) }
                    Text(detail).font(.subheadline.monospacedDigit()).foregroundStyle(.muted).lineLimit(2)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!isDone)
        .overlay(alignment: .top) {
            if !isDone {
                Color.clear.aspectRatio(16 / 9, contentMode: .fit).overlay { ring }.overlay(alignment: .topTrailing) {
                    Button("Cancel Download", systemImage: "xmark") { withAnimation(.soft) { downloads.remove(item.id) } }
                        .labelStyle(.iconOnly)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(.black.opacity(0.5), in: .circle)
                        .padding(8)
                        .contentShape(.rect)
                        .buttonStyle(.plain)
                        .help("Cancel this download")
                }
            }
        }
    }

    private var picture: some View {
        Color.clear
            .aspectRatio(16 / 9, contentMode: .fit)
            .overlay {
                RemoteImage(url: DownloadManager.thumbnailFile(for: item.id), maxPixels: 720,
                            fallback: item.summary.thumbnail.flatMap(URL.init(string:))) { Rectangle().fill(.quaternary) }
                    .scaledToFill()
            }
            .opacity(isDone ? 1 : 0.45)
            .overlay(alignment: .bottomTrailing) {
                if let duration = item.summary.duration {
                    Text(duration).font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .background(.black.opacity(0.6), in: .capsule).padding(10)
                }
            }
            .clipShape(.rect(cornerRadius: Corner.card, style: .continuous))
            .hoverLift()
    }

    /// Pressed: paused, resumed or tried again.
    private var ring: some View {
        let (title, symbol): (String, String) = switch item.state {
        case .paused: ("Resume", "arrow.down")
        case .failed: ("Try Again", "arrow.clockwise")
        case .downloading: ("Pause", "pause.fill")
        default: ("Waiting", "clock")
        }
        return Button {
            switch item.state {
            case .downloading: downloads.pause(item.id)
            case .paused, .failed: downloads.resume(item.id)
            default: break
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 56, height: 56)
                .background(.black.opacity(0.5), in: .circle)
                .overlay {
                    Circle().stroke(.white.opacity(0.28), lineWidth: 4.5).padding(5)
                    Circle().trim(from: 0, to: item.progress).stroke(.white, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                        .rotationEffect(.degrees(-90)).padding(5)
                        .animation(.soft, value: item.progress)
                }
                .contentShape(.circle)
        }
        .buttonStyle(.pressable)
        .disabled(![.downloading, .paused, .failed].contains(item.state))
        .accessibilityLabel(title)
        .accessibilityValue("\(Int(item.progress * 100)) percent")
        .help(title)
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
