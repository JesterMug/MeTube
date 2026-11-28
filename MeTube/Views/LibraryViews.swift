import SwiftData
import SwiftUI

/// A titled group of videos within a scrolling page.
struct VideoSection: View {
    let title: String
    let videos: [VideoSummary]
    /// A quiet word at the end of the header ("Updated 3 min ago").
    var note: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.title2.weight(.bold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 12)
                if let note {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.muted)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                        .animation(.smooth(duration: 0.3), value: note)
                }
            }
            VideoGrid(videos: videos)
        }
    }
}

/// Titled sections of video cards (Today, Yesterday, …) as ONE grid with a header per section.
///
/// It used to be a lazy stack of sections, each with a lazy grid of its own. A lazy stack has to guess
/// the height of a section it hasn't laid out, and a section can be hundreds of cards: scrolling into
/// one, the list would stay put for a moment (however fast the finger moved) while the guess was
/// corrected, then jump on. One grid knows where every row is.
struct VideoSections<Card: View, Item: Identifiable>: View {
    let sections: [(title: String, items: [Item])]
    /// A quiet word at the end of the first header ("Updated 3 min ago").
    var note: String? = nil
    @ViewBuilder var card: (Item) -> Card

    private static var rowSpacing: CGFloat { Layout.gridSpacing * 1.4 }
    #if os(tvOS)
    private static var tvCardWidth: CGFloat { 500 }
    #endif

    var body: some View {
        #if os(tvOS)
        // Apple TV: a shelf per section (Today, Yesterday…), each scrolling sideways. Every shelf is laid out, so the remote always has a next one to move down to: in one
        // tall grid the next section didn't exist yet, and focus couldn't leave the first.
        VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
            ForEach(Array(sections.enumerated()), id: \.element.title) { index, section in
                VStack(alignment: .leading, spacing: 18) {
                    header(section.title, index: index)
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: Layout.gridSpacing) {
                            ForEach(section.items) { card($0).frame(width: Self.tvCardWidth) }
                        }
                        .padding(.vertical, 30)  // room for the focused card to lift
                    }
                    .scrollClipDisabled()
                    .scrollIndicators(.hidden)
                }
                .focusSection()
            }
        }
        #else
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.gridMinimum), spacing: Layout.gridSpacing, alignment: .top)],
                  alignment: .leading, spacing: Self.rowSpacing) {
            ForEach(Array(sections.enumerated()), id: \.element.title) { index, section in
                Section {
                    ForEach(section.items) { card($0) }
                } header: {
                    header(section.title, index: index)
                        // The gaps the separate sections had: a section's worth above, 18 points below.
                        .padding(.top, index == 0 ? 0 : max(Layout.sectionSpacing - Self.rowSpacing, 0))
                        .padding(.bottom, 18 - Self.rowSpacing)
                }
            }
        }
        #endif
    }

    private func header(_ title: String, index: Int) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.title2.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 12)
            if index == 0, let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.muted)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                    .animation(.smooth(duration: 0.3), value: note)
            }
        }
    }
}

/// "Clear all watch history?", asked from whatever it's attached to.
private struct ClearHistoryConfirmation: ViewModifier {
    @Binding var isPresented: Bool
    let clear: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog("Clear all watch history?", isPresented: $isPresented, titleVisibility: .visible) {
            Button("Clear History", role: .destructive, action: clear)
        } message: {
            Text("Resume positions and watch time are cleared too. This can't be undone.")
        }
    }
}

/// Watch history grouped by day. Mac and iPhone add search, a Select mode for removing several
/// videos at once, and a menu to clear today or everything; every card can be removed on its own.
struct HistoryView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: WatchRecord.inProfile, sort: \WatchRecord.lastWatched, order: .reverse, animation: .smooth) private var records: [WatchRecord]
    @State private var confirmClear = false
    #if !os(tvOS)
    @State private var query = ""
    @State private var isSelecting = false
    @State private var selection: Set<PersistentIdentifier> = []
    #endif
    /// Bumped on every removal, to play a light haptic on iPhone.
    @State private var removals = 0

    var body: some View {
        // Worked out once per pass, not once for every place it's read.
        let groups = groupedByDay
        Group {
            if records.isEmpty {
                ContentUnavailableView("No History Yet", systemImage: "clock.arrow.circlepath",
                                       description: Text("Videos you watch show up here, and pick up where you left off."))
            } else if groups.isEmpty {
                #if os(tvOS)
                ContentUnavailableView.search
                #else
                ContentUnavailableView.search(text: query)
                #endif
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                        #if os(tvOS)
                        // In the page, not the navigation bar: tvOS floats bar items over the content as
                        // it scrolls. A standard button, focused and drawn by the system.
                        // No title: the sidebar's pill already says History.
                        HStack {
                            Spacer()
                            Button("Clear History", systemImage: "trash", role: .destructive) { confirmClear = true }
                        }
                        .focusSection()
                        #endif
                        VideoSections(sections: groups.map { (dayTitle($0.day), $0.records) }) { record in
                            card(record)
                        }
                    }
                    .padding(Layout.pagePadding)
                }
            }
        }
        .navigationTitle("History")
        #if os(macOS)
        .navigationSubtitle(videoCount(records.count))
        #endif
        #if os(tvOS)
        .toolbar(.hidden, for: .navigationBar)
        #else
        .searchable(text: $query, prompt: "Search History")
        #if os(iOS)
        // Searching keeps the bar's buttons: Select works on what was found, and Done ends it.
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        #endif
        .toolbar { toolbarContent }
        .safeAreaInset(edge: .bottom) {
            if isSelecting { selectionBar.transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(.smooth, value: isSelecting)
        // The selection bar has the bottom of the screen to itself: the mini player would sit on its buttons.
        .onChange(of: isSelecting) { _, selecting in
            withAnimation(.smooth(duration: 0.3)) { NowPlaying.shared.isTuckedAway = selecting }
        }
        // Coming back to the page still selecting (a video was opened over it): tucked away again.
        .onAppear { NowPlaying.shared.isTuckedAway = isSelecting }
        .onDisappear { NowPlaying.shared.isTuckedAway = false }
        .onChange(of: records.isEmpty) { _, empty in if empty { endSelecting() } }
        #if os(iOS)
        // While selecting, the tab bar steps aside so the selection bar takes its place (like Photos).
        .toolbar(isSelecting ? .hidden : .visible, for: .tabBar)
        #endif
        .onChange(of: query) { selection = selection.intersection(visibleRecords.map(\.persistentModelID)) }
        #endif
        #if os(iOS)
        .sensoryFeedback(.impact(weight: .light), trigger: removals)
        #endif
        #if os(tvOS)
        // Apple TV asks in the middle of the screen; elsewhere the question belongs to the button that
        // asked it (see the toolbar).
        .modifier(ClearHistoryConfirmation(isPresented: $confirmClear, clear: clearAll))
        #endif
    }

    @ViewBuilder private func card(_ record: WatchRecord) -> some View {
        #if os(tvOS)
        HistoryCard(record: record) { remove([record]) }
        #else
        HistoryCard(record: record, isSelecting: isSelecting,
                    isSelected: selection.contains(record.persistentModelID),
                    toggle: { toggle(record) }) { remove([record]) }
            .transition(.scale(scale: 0.9).combined(with: .opacity))
        #endif
    }

    // MARK: Filtering and grouping

    private var visibleRecords: [WatchRecord] {
        #if os(tvOS)
        return records
        #else
        return records.filter { ListSearch.matches(query, title: $0.title, author: $0.author) }
        #endif
    }

    private var groupedByDay: [(day: Date, records: [WatchRecord])] {
        let calendar = Calendar.current
        let groups = Dictionary(grouping: visibleRecords) { calendar.startOfDay(for: $0.lastWatched) }
        return groups.sorted { $0.key > $1.key }.map { ($0.key, $0.value) }
    }

    private func dayTitle(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "Today" }
        if calendar.isDateInYesterday(day) { return "Yesterday" }
        // With the year once it isn't this one: "Friday 27 November" comes round every few years.
        if calendar.component(.year, from: day) != calendar.component(.year, from: .now) {
            return day.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
        }
        return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
    }

    // MARK: Removing

    private func remove(_ items: [WatchRecord]) {
        guard !items.isEmpty else { return }
        withAnimation(.smooth) {
            WatchLog.forget(videoIds: items.map(\.videoId), in: context)
            items.forEach(context.delete)
            try? context.save()
        }
        #if !os(tvOS)
        LibraryIndex.rebuild()
        #endif
        removals += 1
    }

    private func clearAll() {
        withAnimation(.smooth) {
            try? context.delete(model: WatchRecord.self, where: WatchRecord.inProfile)
            WatchLog.forget(videoIds: nil, in: context)
            Task { await AppleMusic.shared.forgetAll() }
            try? context.save()
        }
        #if !os(tvOS)
        LibraryIndex.rebuild()  // nothing cleared stays findable in Spotlight
        #endif
        removals += 1
    }

    #if !os(tvOS)
    private var todayRecords: [WatchRecord] { records.filter { Calendar.current.isDateInToday($0.lastWatched) } }
    private var selectedRecords: [WatchRecord] { visibleRecords.filter { selection.contains($0.persistentModelID) } }
    private var allSelected: Bool { !visibleRecords.isEmpty && selectedRecords.count == visibleRecords.count }

    private func toggle(_ record: WatchRecord) {
        withAnimation(.smooth(duration: 0.25)) {
            if selection.remove(record.persistentModelID) == nil { selection.insert(record.persistentModelID) }
        }
    }

    private func endSelecting() {
        isSelecting = false
        selection = []
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { withAnimation(.smooth) { endSelecting() } }
                    .keyboardShortcut(.cancelAction)
            }
        } else {
            ToolbarItem(placement: .primaryAction) {
                Button("Select") { withAnimation(.smooth) { isSelecting = true } }
                    .disabled(records.isEmpty)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Clear Today", systemImage: "calendar.badge.minus") { remove(todayRecords) }
                        .disabled(todayRecords.isEmpty)
                    Button("Clear All History…", systemImage: "trash", role: .destructive) { confirmClear = true }
                        .disabled(records.isEmpty)
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .menuIndicator(.hidden)
                // On the button that asked: attached to the page, the question appeared at the bottom
                // of the screen, pointing at nothing.
                .modifier(ClearHistoryConfirmation(isPresented: $confirmClear, clear: clearAll))
            }
        }
    }

    /// Floating glass bar while selecting: Select All / Deselect All and the destructive Remove.
    private var selectionBar: some View {
        GlassEffectContainer {
            HStack(spacing: 12) {
                Button {
                    withAnimation(.smooth(duration: 0.25)) {
                        selection = allSelected ? [] : Set(visibleRecords.map(\.persistentModelID))
                    }
                } label: {
                    Text(allSelected ? "Deselect All" : "Select All").noSquish()
                }
                .buttonStyle(.glass)
                Button(role: .destructive) {
                    let items = selectedRecords
                    selection = []
                    remove(items)
                } label: {
                    Label(selectedRecords.isEmpty ? "Remove" : "Remove \(selectedRecords.count)", systemImage: "trash")
                        .contentTransition(.numericText())
                        .noSquish()
                }
                .buttonStyle(.glassProminent)
                .tint(.red)
                .disabled(selectedRecords.isEmpty)
            }
            .controlSize(.large)
        }
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
    }
    #endif
}

/// A history entry: like `VideoCard`, with the watch time in its metadata, "Remove from History"
/// in its context menu, and (Mac/iPhone) a checkmark while History is in Select mode.
private struct HistoryCard: View {
    let record: WatchRecord
    var isSelecting = false
    var isSelected = false
    var toggle: () -> Void = {}
    let remove: () -> Void
    @Environment(\.channelAvatars) private var avatars
    #if os(iOS)
    @Environment(\.videoTransition) private var transition
    #endif

    private var video: VideoSummary { record.summary }

    var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink(value: Route.video(video)) { VideoThumbnail(video: video, progress: record.progress) }
                .buttonStyle(.card)
                .contextMenu { menu }
            captions
        }
        #else
        Group {
            if isSelecting {
                Button(action: toggle) { card }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
            } else {
                // The picture and the words open the video; the channel's picture opens the channel.
                VStack(alignment: .leading, spacing: Self.captionSpacing) {
                    NavigationLink(value: Route.video(video)) { thumbnail.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                    HStack(alignment: .top, spacing: 12) {
                        ChannelAvatarLink(video: video)
                        NavigationLink(value: Route.video(video)) {
                            HStack(alignment: .top, spacing: 0) {
                                captions
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .videoMenu(video) {
                    Button("Remove from History", systemImage: "minus.circle", role: .destructive, action: remove)
                    Divider()
                }
            }
        }
        #endif
    }

    @ViewBuilder private var menu: some View {
        Button("Remove from History", systemImage: "minus.circle", role: .destructive, action: remove)
        Divider()
        VideoContextMenu(video: video)
    }

    #if !os(tvOS)
    private var card: some View {
        VStack(alignment: .leading, spacing: Self.captionSpacing) {
            thumbnail
            HStack(alignment: .top, spacing: 12) {
                AvatarView(url: video.channelId.flatMap { avatars[$0] }, name: video.author ?? "", size: 36)
                captions
                Spacer(minLength: 0)
            }
        }
        .contentShape(Rectangle())
    }

    private var thumbnail: some View {
        VideoThumbnail(video: video, progress: record.progress)
            #if os(iOS)
            .zoomSource(id: video.id, in: NowPlaying.shared.model?.summary.id == video.id ? nil : transition)
            #endif
            .overlay {
                // Dim what's picked, so the checkmarks read at a glance.
                Color.black.opacity(isSelecting && isSelected ? 0.4 : 0)
                    .clipShape(.rect(cornerRadius: Layout.thumbnailRadius, style: .continuous))
            }
            .overlay(alignment: .topTrailing) {
                if isSelecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 26, weight: .semibold))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, isSelected ? Color.accentColor : .clear)
                        .background(Circle().fill(.black.opacity(isSelected ? 0 : 0.35)).padding(2))
                        .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
                        .contentTransition(.symbolEffect(.replace))
                        .padding(10)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .scaleEffect(isSelecting && isSelected ? 0.95 : 1)
            .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
            .hoverLift()
            .animation(.smooth(duration: 0.25), value: isSelected)
            .animation(.smooth(duration: 0.25), value: isSelecting)
    }

    #if os(iOS)
    private static let captionSpacing: CGFloat = 12
    #else
    private static let captionSpacing: CGFloat = 14
    #endif
    #endif

    private var captions: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(video.displayTitle)
                #if os(iOS)
                .font(.system(size: 15.5, weight: .semibold))
                .lineSpacing(2.5)
                #else
                .font(.headline)
                #endif
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Text(metadata)
                #if os(iOS)
                .font(.system(size: 13))
                #else
                .font(.subheadline)
                #endif
                .foregroundStyle(.muted)
                .lineLimit(2)
        }
    }

    /// Channel, how far it got and when: "Watched 16:38" once it's finished (see `Watched`),
    /// "Unfinished, 38% · 16:38" when it was left part-way, "Started · 16:38" for a glance. An
    /// imported entry says only when: YouTube's history doesn't record how far.
    private var metadata: String {
        let time = record.lastWatched.formatted(date: .omitted, time: .shortened)
        let watched: String
        if record.isFinished {
            watched = "Watched \(time)"
        } else if record.isInProgress, let progress = record.progress {
            watched = "Unfinished, \(Int((progress * 100).rounded()))% · \(time)"
        } else if record.position > 0 {
            watched = "Started · \(time)"
        } else {
            watched = time
        }
        return [record.author, watched].compactMap { $0 }.joined(separator: " · ")
    }
}

struct ChannelView: View {
    let channelId: String
    let fallbackName: String?
    @Environment(AppState.self) private var appState

    @State private var page: ChannelPage?
    @State private var videos: [VideoSummary] = []
    @State private var next: String?
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var sort: ChannelSort = .latest
    @State private var showingShorts = false
    /// Lists already loaded this visit, by tab and sort, so switching back is instant.
    @State private var loaded: [String: (videos: [VideoSummary], next: String?)] = [:]
    @State private var isSwitching = false
    /// A saved copy of the channel is showing while the fresh one loads.
    @State private var isRefreshing = false
    @AppStorage(PlaybackPreferences.showShortsKey) private var shortsEnabled = false

    var body: some View {
        Group {
            if let page {
                ScrollView {
                    VStack(alignment: .leading, spacing: 32) {
                        hero(page)
                        VStack(alignment: .leading, spacing: 16) {
                            listHeader
                            Group {
                                if showingShorts {
                                    ShortsGrid(videos: videos) { Task { await loadMore() } }
                                } else {
                                    VideoGrid(videos: videos) { Task { await loadMore() } }
                                }
                            }
                            .opacity(isSwitching ? 0.4 : 1)
                            .animation(.easeOut(duration: 0.15), value: isSwitching)
                            if isLoadingMore { ProgressView().frame(maxWidth: .infinity) }
                        }
                        .padding(.horizontal, Layout.pagePadding)
                    }
                    .padding(.bottom, Layout.pagePadding)
                }
                #if !os(iOS)
                .ignoresSafeArea(edges: .top)
                #endif
                #if os(iOS)
                .refreshable { await refresh() }
                #endif
            } else if let errorMessage {
                ContentUnavailableView {
                    Label("Couldn't Load Channel", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("Try Again") { Task { await refresh() } }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(page?.name ?? fallbackName ?? "Channel")
        .onScreen(ChannelEntity.self, id: channelId, title: page?.name ?? fallbackName ?? "Channel")
        #if os(tvOS)
        // The header below the banner names the channel; tvOS would also float the title over the artwork.
        .toolbar(.hidden, for: .navigationBar)
        #endif
        #if os(macOS)
        // The name is in the header; over the banner the toolbar title only clashes with the artwork.
        .toolbar(removing: .title)
        #endif
        #if os(iOS)
        // The name is in the header below the banner; a large title on top of the artwork only clashes with it.
        .navigationBarTitleDisplayMode(.inline)
        #endif
        #if os(macOS)
        .toolbar {
            // Trailing, clear of the banner's artwork on the leading side.
            ToolbarSpacer(.flexible)
            ToolbarItem(placement: .automatic) {
                Button { Task { await refresh() } } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .disabled(isRefreshing || page == nil)
                .help("Refresh this channel")
            }
        }
        #endif
        .task(id: channelId) {
            await load()
            #if !os(tvOS)
            SiriLearning.openedChannel(id: channelId, name: page?.name ?? fallbackName ?? "")
            #endif
        }
        // Library › Refresh (⌘R) refreshes the page showing.
        .onChange(of: appState.feedRefreshRequests) { Task { await refresh() } }
    }

    /// Pull to refresh (iPhone), the toolbar's Refresh or Library › Refresh ⌘R (Mac): the channel and the list showing
    /// are fetched again; other tabs and sorts load fresh when next picked.
    private func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        errorMessage = nil
        defer { isRefreshing = false }
        do {
            let fresh = try await YouTubeEngine.shared.channel(channelId)
            ChannelCache.save(fresh)
            loaded = ["false|Latest": (fresh.videos, fresh.next)]
            withAnimation(.smooth(duration: 0.3)) { page = fresh }
            if listKey == "false|Latest" {
                withAnimation(.smooth(duration: 0.3)) { videos = fresh.videos }
                next = fresh.next
            } else if let result = try? await YouTubeEngine.shared.channelTab(channelId, shorts: showingShorts, sort: sort) {
                loaded[listKey] = (result.videos, result.next)
                withAnimation(.smooth(duration: 0.3)) { videos = result.videos }
                next = result.next
            }
        } catch {
            if page == nil { errorMessage = error.localizedDescription }
        }
    }

    /// Banner runs edge to edge and extends under the sidebar (backgroundExtensionEffect);
    /// identity and the one prominent action sit below it in the content layer.
    private func hero(_ page: ChannelPage) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            banner(page)
            #if os(iOS)
            // iPhone and iPad: the picture overlapping the banner's foot, the name and figures under it,
            // then Subscribe and Play Latest side by side.
            VStack(alignment: .leading, spacing: 14) {
                AvatarView(url: page.avatar, name: page.name, size: avatarSize)
                    .padding(3)
                    .background(Color(uiColor: .systemBackground), in: .circle)
                    .padding(.top, -avatarSize * 0.55 - 20)
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.name).font(.title.weight(.bold)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    Text([page.handle, page.subscriberCount, page.videoCount].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).foregroundStyle(.muted)
                        .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 10) {
                    SubscribeButton(channelId: page.id, name: page.name, avatarURL: page.avatar)
                    if let latest = latestVideo {
                        NavigationLink(value: Route.video(latest)) {
                            Label("Play Latest", systemImage: "play.fill")
                        }
                        .buttonStyle(.glass)
                        .accessibilityHint("Plays \(latest.displayTitle)")
                    }
                    Spacer(minLength: 0)
                }
                if let description = page.description, !description.isEmpty {
                    ExpandableText(text: RichText.tidied(description), lineLimit: 3).foregroundStyle(.muted)
                }
            }
            .padding(.horizontal, Layout.pagePadding)
            #else
            HStack(alignment: .center, spacing: 18) {
                AvatarView(url: page.avatar, size: avatarSize)
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.name).font(.largeTitle.weight(.bold)).lineLimit(2)
                    Text([page.handle, page.subscriberCount, page.videoCount].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle(.muted)
                        .lineLimit(2)
                }
                Spacer(minLength: 12)
                SubscribeButton(channelId: page.id, name: page.name, avatarURL: page.avatar)
            }
            .padding(.horizontal, Layout.pagePadding)

            if let description = page.description, !description.isEmpty {
                #if os(tvOS)
                Text(description)
                    .lineLimit(3)
                    .foregroundStyle(.muted)
                    .frame(maxWidth: Layout.readableWidth, alignment: .leading)
                    .padding(.horizontal, Layout.pagePadding)
                #else
                ExpandableText(text: RichText.tidied(description), lineLimit: 2)
                    .foregroundStyle(.muted)
                    .frame(maxWidth: Layout.readableWidth, alignment: .leading)
                    .padding(.horizontal, Layout.pagePadding)
                    .selectableText()
                #endif
            }
            #endif
        }
    }

    /// The channel's banner, edge to edge. A fixed-size frame with the image as an overlay, so a
    /// fill-mode image can't widen the page; fading into the page below so nothing sits on a hard edge.
    private func banner(_ page: ChannelPage) -> some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: bannerHeight)
            .overlay {
                if let banner = page.banner, let url = URL(string: banner) {
                    RemoteImage(url: url, maxPixels: 2560) { Rectangle().fill(.quaternary) }
                } else {
                    LinearGradient(colors: [.red.opacity(0.35), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
                }
            }
            .overlay {
                #if !os(iOS)
                LinearGradient(colors: [.black.opacity(0.55), .clear, .clear, .black.opacity(0.35)],
                               startPoint: .top, endPoint: .bottom)
                #endif
            }
            #if os(iOS)
            // Edge to edge, starting below the navigation bar.
            .clipped()
            #else
            .clipped()
            .backgroundExtensionEffect()
            #endif
    }

    #if os(tvOS)
    private let bannerHeight: CGFloat = 320
    private let avatarSize: CGFloat = 120
    #elseif os(iOS)
    private let bannerHeight: CGFloat = 160
    private let avatarSize: CGFloat = 84
    #else
    private let bannerHeight: CGFloat = 220
    private let avatarSize: CGFloat = 76
    #endif

    private func load() async {
        // Coming back from a video re-runs this task; keep the pages (and scroll position) already loaded.
        guard page == nil else { return }
        // The last copy of this channel shows at once; the fresh one replaces it when it arrives.
        if let saved = ChannelCache.load(channelId) {
            page = saved
            videos = saved.videos
            next = nil
            isRefreshing = true
        }
        defer { isRefreshing = false }
        do {
            let fresh = try await YouTubeEngine.shared.channel(channelId)
            let showingSaved = page != nil && listKey == "false|Latest" && videos.map(\.id) == page?.videos.map(\.id)
            withAnimation(.smooth(duration: 0.3)) {
                page = fresh
                if showingSaved || videos.isEmpty { videos = fresh.videos }
            }
            if showingSaved || next == nil { next = fresh.next }
            loaded["false|Latest"] = (fresh.videos, fresh.next)
            ChannelCache.save(fresh)
        } catch {
            if page == nil { errorMessage = error.localizedDescription }
        }
    }

    private var listKey: String { "\(showingShorts)|\(sort.rawValue)" }

    /// "Videos" (or a Videos/Shorts switch when Shorts are on), and how they're sorted.
    #if os(iOS)
    /// The newest video, for Play Latest (only while the list is the videos, newest first).
    private var latestVideo: VideoSummary? {
        guard !showingShorts, sort == .latest else { return nil }
        return videos.first
    }
    #endif

    private var listHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            if shortsEnabled {
                Picker("Show", selection: $showingShorts) {
                    Text("Videos").tag(false)
                    Text("Shorts").tag(true)
                }
                .pickerStyle(.tabs)
                .fixedSize()
                .accessibilityLabel("Videos or Shorts")
            } else {
                Text("Videos").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            }
            if isRefreshing || isSwitching {
                ProgressView().controlSize(.small).transition(.opacity)
                    .accessibilityLabel("Updating")
            }
            Spacer(minLength: 8)
            #if os(tvOS)
            Button { Task { await refresh() } } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(isRefreshing)
            #endif
            Menu {
                Picker("Sort By", selection: $sort) {
                    ForEach(ChannelSort.allCases) { option in
                        Label(option.label, systemImage: option.symbol).tag(option)
                    }
                }
            } label: {
                ChipLabel(title: sort.label, symbol: "arrow.up.arrow.down", selected: sort != .latest, chevron: true)
            }
            .menuStyle(.button)
            .chipButton()
            .menuIndicator(.hidden)
            .accessibilityLabel("Sort by")
            .accessibilityValue(sort.label)
        }
        .onChange(of: sort) { Task { await switchList() } }
        .onChange(of: showingShorts) { Task { await switchList() } }
        .onChange(of: shortsEnabled) { if !shortsEnabled, showingShorts { showingShorts = false } }
        #if os(iOS)
        .sensoryFeedback(.selection, trigger: listKey)
        #endif
    }

    /// Shows the chosen tab and sort: from this visit's cache if seen, otherwise loaded (the current list
    /// stays, dimmed, until the new one arrives).
    private func switchList() async {
        let key = listKey
        // Keep what's showing for when we come back to it.
        if let page, loaded["false|Latest"] == nil { loaded["false|Latest"] = (page.videos, page.next) }
        if let cached = loaded[key] {
            withAnimation(.smooth(duration: 0.25)) { videos = cached.videos }
            next = cached.next
            return
        }
        isSwitching = true
        defer { if listKey == key { isSwitching = false } }
        guard let result = try? await YouTubeEngine.shared.channelTab(channelId, shorts: showingShorts, sort: sort),
              listKey == key else { return }
        loaded[key] = (result.videos, result.next)
        withAnimation(.smooth(duration: 0.25)) { videos = result.videos }
        next = result.next
    }

    private func loadMore() async {
        guard let token = next, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        next = nil
        let key = listKey
        if let more = try? await YouTubeEngine.shared.channelVideos(continuation: token), listKey == key {
            let known = Set(videos.map(\.id))
            videos += more.videos.filter { !known.contains($0.id) }
            next = more.next
            loaded[key] = (videos, next)
        }
    }
}

/// The last copy of each channel page opened, on disk, so it shows at once next time (even after a
/// relaunch) while the fresh copy loads. Continuation tokens aren't kept: they expire.
enum ChannelCache {
    private static var folder: URL { URL.cachesDirectory.appending(path: "MeTube/Channels", directoryHint: .isDirectory) }

    static func load(_ id: String) -> ChannelPage? {
        guard let data = try? Data(contentsOf: folder.appending(path: "\(id).json")) else { return nil }
        return try? JSONDecoder().decode(ChannelPage.self, from: data)
    }

    static func save(_ page: ChannelPage) {
        let folder = folder
        let trimmed = ChannelPage(id: page.id, name: page.name, handle: page.handle, subscriberCount: page.subscriberCount,
                                  videoCount: page.videoCount, description: page.description, avatar: page.avatar,
                                  banner: page.banner, videos: Array(page.videos.prefix(30)), next: nil)
        Task.detached(priority: .utility) {
            guard let data = try? JSONEncoder().encode(trimmed) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: folder.appending(path: "\(trimmed.id).json"), options: .atomic)
        }
    }
}
