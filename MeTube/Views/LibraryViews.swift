#if !os(tvOS)
import Charts
#endif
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
/// corrected, then jump on. One grid knows where every row is. (The Mac has a grid per section under
/// a plain stack: see below.)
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
                            // Three cards and a third of the next across, so a shelf with more to see
                            // shows it peeking in at the edge (as Apple TV's own shelves do).
                            ForEach(section.items) { item in
                                card(item).containerRelativeFrame(.horizontal) { width, _ in
                                    section.items.count > 3 ? (width - 3 * Layout.gridSpacing) / 3.3 : min(Self.tvCardWidth, (width - 2 * Layout.gridSpacing) / 3)
                                }
                            }
                        }
                        .padding(.vertical, 30)  // room for the focused card to lift
                    }
                    .shelfScrolling()
                    .scrollIndicators(.hidden)
                }
                .focusSection()
            }
        }
        #elseif os(macOS)
        // The Mac: each section's title above a grid of its own. Headers inside a lazy grid threw the
        // page back up whenever the grid came into view during a trackpad scroll.
        VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
            ForEach(Array(sections.enumerated()), id: \.element.title) { index, section in
                VStack(alignment: .leading, spacing: 18) {
                    header(section.title, index: index)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.gridMinimum), spacing: Layout.gridSpacing, alignment: .top)],
                              alignment: .leading, spacing: Self.rowSpacing) {
                        ForEach(section.items) { card($0) }
                    }
                }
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

/// A video on one of the days it was watched.
struct HistoryEntry: Identifiable {
    let record: WatchRecord
    let day: Date
    /// When, that day (the last time).
    let at: Date
    /// Time spent on it that day, where it was measured.
    let seconds: Double
    /// The latest day: where it was left belongs to this one.
    let isLatest: Bool

    var id: String { "\(record.videoId)@\(Int(day.timeIntervalSince1970))" }
    var videoId: String { record.videoId }
    var title: String { record.title }
    var summary: VideoSummary { record.summary }

    /// "12 min", "1 hr 5 min"; nil under a minute or unmeasured.
    var spentText: String? {
        guard seconds >= 60 else { return nil }
        let minutes = Int(seconds / 60)
        return minutes < 60 ? "\(minutes) min" : minutes % 60 == 0 ? "\(minutes / 60) hr" : "\(minutes / 60) hr \(minutes % 60) min"
    }

    /// The same, said in full: "1 hour, 5 minutes".
    var spentSpoken: String? {
        guard seconds >= 60 else { return nil }
        return Duration.seconds(Int(seconds / 60) * 60).formatted(.units(allowed: [.hours, .minutes], width: .wide))
    }

    /// "Watched 12 min"; nil under a minute or unmeasured.
    var watchedText: String? { spentText.map { "Watched \($0)" } }
}

/// Watch history grouped by day: a video watched on several days is under each. Mac and iPhone add search, a Select mode for removing several
/// videos at once, and a menu to clear today or everything; every card can be removed on its own.
struct HistoryView: View {
    @Environment(\.modelContext) private var context
    @Query(filter: WatchRecord.inProfile, sort: \WatchRecord.lastWatched, order: .reverse, animation: .smooth) private var records: [WatchRecord]
    @State private var confirmClear = false
    #if !os(tvOS)
    @State private var query = ""
    @State private var isSelecting = false
    @State private var selection: Set<String> = []
    #endif
    /// Bumped on every removal, to play a light haptic on iPhone.
    @State private var removals = 0
    /// The days each video was watched on, from the log.
    @State private var days: [String: [HistoryDay]] = [:]
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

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
                #if os(iOS)
                if sizeClass == .compact { phoneList(groups) } else { grid(groups) }
                #elseif os(macOS)
                macPage(groups)
                #else
                grid(groups)
                #endif
            }
        }
        .navigationTitle("History")
        .onReceive(NotificationCenter.libraryShapeChanged) { listStamp += 1 }
        .onReceive(NotificationCenter.default.publisher(for: CloudSync.didSettle)) { _ in listStamp += 1 }
        .onReceive(NotificationCenter.libraryChanged) { savedStamp += 1 }
        // The log is read off the main thread, when a video joins or leaves History.
        // (And when iCloud brings anything in: another device's sittings come with it.)
        .task(id: "\(records.count)|\(records.first?.videoId ?? "")|\(removals)|\(listStamp)") {
            // (An import changes the count again and again: read once it's settled.)
            if !days.isEmpty { try? await Task.sleep(for: .milliseconds(400)) }
            guard !Task.isCancelled else { return }
            let found = await LibraryMaintenance.background().historyDays(profile: Profiles.currentId)
            guard !Task.isCancelled, found != days else { return }
            days = found
            daysStamp += 1
        }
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
        .onPageShowing { NowPlaying.shared.isTuckedAway = $0 && isSelecting }
        .onChange(of: records.isEmpty) { _, empty in if empty { endSelecting() } }
        #if os(iOS)
        // While selecting, the tab bar steps aside so the selection bar takes its place (like Photos).
        .toolbar(isSelecting ? .hidden : .visible, for: .tabBar)
        #endif
        .onChange(of: query) { selection = selection.intersection(visibleRecords.map(\.id)) }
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

    private func grid(_ groups: [(day: Date, records: [HistoryEntry])]) -> some View {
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
                        #if os(iOS)
                        // iPad: this week's watching heads the page, as on iPhone.
                        if query.isEmpty, !isSelecting, WatchLog.isEnabled { HistoryWeekCard() }
                        #endif
                        VideoSections(sections: groups.map { (dayTitle($0.day), $0.records) }) { record in
                            card(record)
                        }
                    }
                    .padding(Layout.pagePadding)
                }
    }

    #if os(iOS)
    /// iPhone: this week's watching, then the days as sections of rows (with the time each was watched),
    /// each swiped away on its own or picked in Select.
    private func phoneList(_ groups: [(day: Date, records: [HistoryEntry])]) -> some View {
        List(selection: $selection) {
            if query.isEmpty, !isSelecting, WatchLog.isEnabled {
                HistoryWeekCard()
                    .listRowInsets(EdgeInsets(top: 4, leading: Layout.pagePadding, bottom: 10, trailing: Layout.pagePadding))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            ForEach(groups, id: \.day) { group in
                Section {
                    ForEach(group.records) { record in
                        HistoryRow(entry: record, isSelecting: isSelecting) { remove([record]) }
                            .tag(record.id)
                            .listRowInsets(EdgeInsets(top: 6, leading: Layout.pagePadding, bottom: 6, trailing: Layout.pagePadding))
                            .listRowSeparator(.hidden)
                            .swipeActions(edge: .trailing) {
                                Button("Remove", systemImage: "trash", role: .destructive) { remove([record]) }
                                    .tint(.red)
                            }
                    }
                } header: {
                    Text(dayTitle(group.day))
                        .font(.title3.weight(.bold))
                        .foregroundStyle(.primary)
                        .textCase(nil)
                }
            }
        }
        .listStyle(.plain)
        .navigationLinkIndicatorVisibility(.hidden)
        // Pulled down: what your other devices watched, at once rather than on iCloud's schedule.
        .refreshable { await NowWatching.shared.refresh() }
        .environment(\.editMode, .constant(isSelecting ? .active : .inactive))
        // The tab's pages are tinted neutral (white here), which drew Select's checkmark white on a
        // white circle: picked rows get the app's red, like the Remove button.
        .tint(.metubeRed)
    }
    #endif

    #if os(macOS)
    @State private var pageWidth: CGFloat = 0

    /// The days as rows (with the time each was watched; click to select, double-click or Return to
    /// play, Delete to remove, right-click for the video's menu or to remove several), and
    /// beside them, when the window is wide enough, this week's watching and what was left unfinished.
    private func macPage(_ groups: [(day: Date, records: [HistoryEntry])]) -> some View {
        let showsSide = pageWidth > 920 && query.isEmpty && !isSelecting
        return HStack(alignment: .top, spacing: 0) {
            List(selection: $selection) {
                ForEach(groups, id: \.day) { group in
                    Section {
                        ForEach(group.records) { record in
                            // Plain rows, so a click selects (a link in each took the click and opened the video).
                            // In Select, each has a tick circle and a click adds or takes away that row.
                            HStack(spacing: 10) {
                                if isSelecting {
                                    let picked = selection.contains(record.id)
                                    Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundStyle(picked ? AnyShapeStyle(Color.metubeRed) : AnyShapeStyle(.secondary))
                                        .contentTransition(.symbolEffect(.replace))
                                        .accessibilityHidden(true)
                                }
                                HistoryRow(entry: record, isSelecting: true) { remove([record]) }
                            }
                            .contentShape(Rectangle())
                            // In Select, a click adds or takes away the row (the list's own selection would
                            // replace the picks with each click, and highlight only the last).
                            .gesture(TapGesture().onEnded { toggle(record) }, isEnabled: isSelecting)
                            .selectionDisabled(isSelecting)
                                .tag(record.id)
                                .listRowSeparator(.hidden)
                                .padding(.vertical, 3)
                        }
                    } header: {
                        Text(dayTitle(group.day))
                            .font(.title3.weight(.bold))
                            .foregroundStyle(.primary)
                            .padding(.top, 8)
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .onDeleteCommand { remove(selectedRecords) }
            .contextMenu(forSelectionType: String.self) { ids in
                let chosen = visibleRecords.filter { ids.contains($0.id) }
                if chosen.count == 1, let record = chosen.first {
                    Button("Remove from History", systemImage: "minus.circle", role: .destructive) { remove([record]) }
                    Divider()
                    VideoContextMenu(video: record.summary)
                } else if !chosen.isEmpty {
                    Button("Remove \(chosen.count) from History", systemImage: "minus.circle", role: .destructive) { remove(chosen) }
                }
            } primaryAction: { ids in
                // Double-click or Return: the video (the first, when several are picked).
                guard let record = visibleRecords.first(where: { ids.contains($0.id) }) else { return }
                DeepLinkRouter.shared.open(.video(id: record.videoId, title: record.title))
            }
            if showsSide {
                ScrollView {
                    VStack(spacing: 14) {
                        if WatchLog.isEnabled { HistoryWeekCard(sidePanel: true) }
                        HistoryUnfinishedCard(records: unfinishedThisWeek)
                    }
                    .padding(.vertical, 12)
                    .padding(.trailing, Layout.pagePadding)
                }
                .scrollIndicators(.never)
                .frame(width: 300)
                .transition(.opacity.combined(with: .move(edge: .trailing)))
            }
        }
        .animation(.smooth(duration: 0.25), value: showsSide)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { pageWidth = $0 }
    }

    /// Started this week and not finished, newest first (Shorts left out).
    private var unfinishedThisWeek: [WatchRecord] {
        let start = Calendar.current.dateInterval(of: .weekOfYear, for: .now)?.start ?? .now.addingTimeInterval(-7 * 86_400)
        _ = ShortVideos.Changes.shared.serial
        // Newest first: stop at the start of the week instead of reading the whole history.
        return Array(records.prefix { $0.lastWatched >= start }.lazy.filter(\.isResumable).prefix(50))
    }
    #endif

    @ViewBuilder private func card(_ record: HistoryEntry) -> some View {
        #if os(tvOS)
        HistoryCard(entry: record) { remove([record]) }
        #else
        HistoryCard(entry: record, isSelecting: isSelecting,
                    isSelected: selection.contains(record.id),
                    toggle: { toggle(record) }) { remove([record]) }
            .transition(.scale(scale: 0.9).combined(with: .opacity))
        #endif
    }

    // MARK: Filtering and grouping

    /// Each day a video was watched, newest first: the days in the log, and the day History has for it.
    /// Worked out once for each state of the list, however often it's asked for in a pass.
    private var entries: [HistoryEntry] {
        // (`savedStamp`: any save or import. One watched again on another device moves up from the middle
        // of the list, which the first and last alone never showed: it stayed under its old day.)
        let stamp = "\(records.count)|\(records.first?.videoId ?? "")|\(savedStamp)|\(daysStamp)|\(listStamp)"
        if cache.stamp == stamp { return cache.entries }
        let calendar = Calendar.current
        var all: [HistoryEntry] = []
        all.reserveCapacity(records.count)
        var sorted = true
        // (One row a video and day, even while two devices' copies of it haven't been made one.)
        var seen = Set<String>()
        for record in records where seen.insert(record.videoId).inserted {
            let logged = days[record.videoId] ?? []
            // The later of History's time and the log's newest sitting: from another device the sitting can
            // arrive before History's own copy is brought up to date, and that day mustn't go missing.
            let at = max(record.lastWatched, logged.first?.at ?? .distantPast)
            let latest = calendar.startOfDay(for: at)
            let today = logged.first { $0.day == latest }
            // (The list itself can be a little out of order until its next save.)
            if let last = all.last, last.at < at { sorted = false }
            all.append(HistoryEntry(record: record, day: latest, at: at, seconds: today?.seconds ?? 0, isLatest: true))
            for earlier in logged where earlier.day < latest {
                all.append(HistoryEntry(record: record, day: earlier.day, at: earlier.at, seconds: earlier.seconds, isLatest: false))
                sorted = false
            }
        }
        cache.stamp = stamp
        cache.entries = sorted ? all : all.sorted { $0.at > $1.at }
        return cache.entries
    }

    /// (Not observed: filling it doesn't redraw anything.)
    private final class EntryCache {
        var stamp = ""
        var entries: [HistoryEntry] = []
    }
    @State private var cache = EntryCache()
    /// Bumped whenever `days` changes.
    @State private var daysStamp = 0
    /// Bumped by every save and import: a record can change anywhere in the list.
    @State private var savedStamp = 0
    /// Bumped when the library changes shape (a merge can swap one record for another and leave the count as it was).
    @State private var listStamp = 0

    /// The last search's results, for as long as the search and the list stay the same.
    private final class SearchMemo {
        var key = ""
        var found: [HistoryEntry] = []
        func value(for key: String, _ make: () -> [HistoryEntry]) -> [HistoryEntry] {
            if key != self.key { found = make(); self.key = key }
            return found
        }
    }
    @State private var searchMemo = SearchMemo()

    private var visibleRecords: [HistoryEntry] {
        #if os(tvOS)
        return entries
        #else
        let entries = entries
        guard !query.isEmpty else { return entries }
        // (Kept: the page is drawn many times for one search, and History can be thousands long.)
        return searchMemo.value(for: "\(query)|\(listStamp)|\(entries.count)") { entries.filter { ListSearch.matches(query, title: $0.title, author: $0.record.author) } }
        #endif
    }

    /// The days, newest first. The records come newest first, so one pass does it, working out where
    /// a day starts once per day rather than once per record (a long history redraws while a video
    /// saves its place).
    private var groupedByDay: [(day: Date, records: [HistoryEntry])] {
        let calendar = Calendar.current
        var groups: [(day: Date, records: [HistoryEntry])] = []
        var dayStart = Date.distantFuture
        for record in visibleRecords {
            if record.at < dayStart || groups.isEmpty {
                dayStart = calendar.startOfDay(for: record.at)
                groups.append((dayStart, [record]))
            } else {
                groups[groups.count - 1].records.append(record)
            }
        }
        return groups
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

    /// That day's watching of each goes, from the log and from what KoTube knows. A video watched on
    /// other days too stays in History under the latest of them.
    private func remove(_ items: [HistoryEntry]) {
        guard !items.isEmpty else { return }
        let all = Dictionary(grouping: entries, by: \.videoId)
        let byVideo = Dictionary(grouping: records, by: \.videoId)
        var forgotten: [(id: String, days: Set<Date>?)] = []
        withAnimation(.smooth) {
            for gone in Dictionary(grouping: items, by: \.videoId).values {
                let id = gone[0].videoId, goneDays = Set(gone.map(\.day))
                let left = (all[id] ?? []).filter { !goneDays.contains($0.day) }
                // (Every copy of it: another device's may not have been made one with this yet.)
                let copies = byVideo[id] ?? []
                // (Its latest day gone, or all of it: a player still holding it doesn't put it back.)
                if left.isEmpty || gone.contains(where: \.isLatest) { WatchLog.leave([id]) }
                if let latest = left.max(by: { $0.at < $1.at }) {
                    WatchLog.forget(videoId: id, days: goneDays, in: context)
                    days[id]?.removeAll { goneDays.contains($0.day) }
                    if gone.contains(where: \.isLatest) {
                        // Where it was left belonged to the day that's gone.
                        for record in copies { record.lastWatched = latest.at; record.position = 0 }
                    }
                } else {
                    // The last of it: everything in the log goes, seen here yet or not.
                    WatchLog.forget(videoIds: [id], in: context)
                    days[id] = nil
                    copies.forEach(context.delete)
                }
                forgotten.append((id, left.isEmpty ? nil : goneDays))
                // Its quick note to the other devices goes too, and a late one can't put it back.
                if left.isEmpty || gone.contains(where: \.isLatest) { NowWatching.shared.removed([id], profile: Profiles.currentId) }
            }
            daysStamp += 1
            context.saveOrLog()
        }
        let profile = Profiles.currentId
        Task {
            // Its signs first, then the record made again without them.
            for item in forgotten { await TasteSignals.forget(item.id, days: item.days, profile: profile) }
            await GetToKnow.shared.rebuild(profile)
        }
        #if !os(tvOS)
        LibraryIndex.rebuild()
        #endif
        removals += 1
    }

    private func clearAll() {
        withAnimation(.smooth) {
            WatchLog.leave(records.prefix(200).map(\.videoId))
            NowWatching.shared.removedAll(profile: Profiles.currentId)
            do {
                try context.delete(model: WatchRecord.self, where: WatchRecord.inProfile)
            } catch {
                Log.library.error("History not cleared: \(String(describing: error), privacy: .public)")
            }
            WatchLog.forget(videoIds: nil, in: context)
            Task {
                await AppleMusic.shared.forgetAll()
                await HeroFraming.shared.forgetAll()
                ChannelAvatars.shared.forgetAll()
                VideoNotes.forgetAll()
                CloudChecks.forgetAll()
                await GetToKnow.shared.erase(Profiles.currentId)
                TasteChanges.shared.changed()
            }
            context.saveOrLog()
        }
        #if !os(tvOS)
        LibraryIndex.rebuild()  // nothing cleared stays findable in Spotlight
        #endif
        removals += 1
    }

    #if !os(tvOS)
    private var todayRecords: [HistoryEntry] { entries.filter { Calendar.current.isDateInToday($0.at) } }
    private var selectedRecords: [HistoryEntry] { visibleRecords.filter { selection.contains($0.id) } }
    private var allSelected: Bool { !visibleRecords.isEmpty && selectedRecords.count == visibleRecords.count }

    private func toggle(_ record: HistoryEntry) {
        withAnimation(.smooth(duration: 0.25)) {
            if selection.remove(record.id) == nil { selection.insert(record.id) }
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
                        selection = allSelected ? [] : Set(visibleRecords.map(\.id))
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

#if !os(tvOS)
/// History on iPhone and the Mac: the time it was watched, the picture with how far you got, the
/// title, and how much is left (or that it's been watched).
private struct HistoryRow: View {
    let entry: HistoryEntry
    private var record: WatchRecord { entry.record }
    /// In Select, a tap picks the row (the list's own selection) instead of opening the video.
    var isSelecting = false
    let remove: () -> Void
    @Environment(\.videoTransition) private var transition
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var timeColumn: CGFloat = 62

    private var video: VideoSummary { record.summary }

    var body: some View {
        if isSelecting {
            content
        } else {
            NavigationLink(value: Route.video(video)) { content }
                .buttonStyle(.plain)
                .videoMenu(video) {
                    Button("Remove from History", systemImage: "minus.circle", role: .destructive, action: remove)
                    Divider()
                }
        }
    }

    private var content: some View {
        contentRow.asksForViewCount(record.videoId)
    }

    private var contentRow: some View {
            HStack(spacing: 12) {
                if !typeSize.isAccessibilitySize {
                    // When, and for how long that day.
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.at, format: .dateTime.hour().minute())
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.muted)
                        if let spent = entry.spentText {
                            Text(spent)
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(.secondary)
                                .accessibilityLabel("Watched for \(entry.spentSpoken ?? spent)")
                        }
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    // One width for every row, so the pictures line up whatever's under the time.
                    .frame(width: timeColumn, alignment: .leading)
                }
                VideoThumbnail(video: video, progress: entry.isLatest ? record.progress : nil, cornerRadius: 10, maxPixels: 400)
                    .frame(width: typeSize.isAccessibilitySize ? 110 : 124)
                    #if os(iOS)
                    .zoomSource(id: video.id, in: NowPlaying.shared.model?.summary.id == video.id || !entry.isLatest ? nil : transition)  // (one place to open from: its latest day)
                    #endif
                VStack(alignment: .leading, spacing: 3) {
                    Text(video.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(2)
                    // The channel on its own line, and where it stands under it, so neither is cut short.
                    if let author = video.author, !author.isEmpty {
                        Text(author).font(.caption).foregroundStyle(.muted).lineLimit(1)
                    }
                    if !status.isEmpty {
                        Text(status).font(.caption).foregroundStyle(.muted).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
    }

    /// "20 min left · 1.2M views", or "Watched" once it's finished: where it stands, on its latest day.
    private var status: String {
        var parts: [String] = []
        if typeSize.isAccessibilitySize {
            parts.append(entry.at.formatted(.dateTime.hour().minute()))
            if let watched = entry.watchedText { parts.append(watched) }
        }
        if entry.isLatest {
            if Watched.isFinished(progress: record.progress, length: record.lengthSeconds) {
                parts.append("Watched")
            } else if let length = record.lengthSeconds, length > 0, record.position > 0 {
                parts.append("\(max(1, Int((Double(length) - record.position) / 60))) min left")
            }
        }
        if let views = ViewCountStore.shared.text(for: record.videoId) { parts.append(views) }
        return parts.joined(separator: " · ")
    }
}

/// Time spent watching this week, a bar for each day, and how that compares with this point last
/// week. Shown once there's a minute or more to show. Across the top of History on iPhone; a panel
/// beside it on the Mac, with a taller chart and the days named.
private struct HistoryWeekCard: View {
    @Query private var sessions: [WatchSession]
    private let week: DateInterval
    private let sidePanel: Bool

    init(sidePanel: Bool = false) {
        self.sidePanel = sidePanel
        let calendar = Calendar.current
        let week = calendar.dateInterval(of: .weekOfYear, for: .now)
            ?? DateInterval(start: calendar.startOfDay(for: .now), duration: 7 * 86_400)
        self.week = week
        let from = calendar.date(byAdding: .day, value: -7, to: week.start) ?? week.start
        let profile = Profiles.currentId
        _sessions = Query(filter: #Predicate<WatchSession> { $0.profileId == profile && $0.startedAt >= from })
    }

    private struct Day: Identifiable {
        let date: Date
        let seconds: Double
        var id: Date { date }
    }

    var body: some View {
        let calendar = Calendar.current
        // (Shorts left out, as in Recap. Reading `serial` redraws this when one is found.)
        let thisWeek = ShortVideos.Changes.shared.serial < 0 ? [] : sessions.filter { week.contains($0.startedAt) && !$0.isShort }
        let total = thisWeek.reduce(0) { $0 + $1.countedSeconds }
        if total >= 60 {
            let days = (0..<7).compactMap { offset -> Day? in
                guard let date = calendar.date(byAdding: .day, value: offset, to: week.start) else { return nil }
                let seconds = thisWeek.filter { calendar.isDate($0.startedAt, inSameDayAs: date) }.reduce(0) { $0 + $1.countedSeconds }
                return Day(date: date, seconds: seconds)
            }
            let layout = sidePanel ? AnyLayout(VStackLayout(alignment: .leading, spacing: 14))
                                   : AnyLayout(HStackLayout(alignment: .bottom, spacing: 18))
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text("This Week")
                        .font(.caption.weight(.semibold))
                        .textCase(.uppercase)
                        .foregroundStyle(.muted)
                    Text(Self.duration(total))
                        .font(.title.weight(.heavy))
                        .contentTransition(.numericText())
                    if let comparison = comparison(total) {
                        Text(comparison).font(.caption).foregroundStyle(.muted)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                let most = max(days.map(\.seconds).max() ?? 0, 60) / 60
                Chart(days) { day in
                    // A faint full-height bar for every day, so the week's shape reads before it's filled in.
                    BarMark(x: .value("Day", day.date, unit: .day), yStart: .value("Minutes", 0), yEnd: .value("Minutes", most))
                        .foregroundStyle(Color.cyan.opacity(0.12))
                        .cornerRadius(4)
                    BarMark(x: .value("Day", day.date, unit: .day), yStart: .value("Minutes", 0), yEnd: .value("Minutes", day.seconds / 60))
                        .foregroundStyle(calendar.isDateInToday(day.date) ? Color.cyan : Color.cyan.opacity(0.5))
                        .cornerRadius(4)
                }
                .chartXAxis(sidePanel ? .automatic : .hidden)
                .chartXAxis {
                    AxisMarks(values: .stride(by: .day)) { _ in
                        AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
                    }
                }
                .chartYAxis(.hidden)
                .chartXScale(domain: week.start...week.end)
                .frame(width: sidePanel ? nil : 140, height: sidePanel ? 110 : 62)
                .accessibilityLabel("Watching time each day this week")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            #if os(iOS)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 22, style: .continuous))
            #else
            .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 18, style: .continuous))
            #endif
            .accessibilityElement(children: .combine)
        }
    }

    /// Against last week up to the same day and time, so a Tuesday isn't measured against a whole week.
    private func comparison(_ total: Double) -> String? {
        let elapsed = Date.now.timeIntervalSince(week.start)
        let lastStart = week.start.addingTimeInterval(-7 * 86_400)
        let lastSoFar = sessions.filter { $0.startedAt >= lastStart && $0.startedAt < lastStart.addingTimeInterval(elapsed) && !$0.isShort }
            .reduce(0) { $0 + $1.countedSeconds }
        guard lastSoFar >= 60 else { return nil }
        let difference = total - lastSoFar
        if abs(difference) < 5 * 60 { return "About the same as last week" }
        return "\(Self.duration(abs(difference))) \(difference > 0 ? "more" : "less") than last week"
    }

    static func duration(_ seconds: Double) -> String {
        let minutes = Int(seconds / 60)
        let units: Set<Duration.UnitsFormatStyle.Unit> = minutes >= 60 ? [.hours, .minutes] : [.minutes]
        return Duration.seconds(minutes * 60).formatted(.units(allowed: units, width: .narrow))
    }
}
#endif

#if os(macOS)
/// Beside the Mac's History: the videos started this week and not finished, the first few one click
/// from picking up again.
private struct HistoryUnfinishedCard: View {
    let records: [WatchRecord]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Laid out as This Week's card above it: heading, the figure, a line under it.
            VStack(alignment: .leading, spacing: 2) {
                Text("Left Unfinished")
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.muted)
                if records.isEmpty {
                    Text("Everything you started this week is finished.")
                        .font(.caption)
                        .foregroundStyle(.muted)
                } else {
                    Text(records.count == 1 ? "1 video" : "\(records.count) videos")
                        .font(.title.weight(.heavy))
                        .contentTransition(.numericText())
                    Text("Started this week and not finished")
                        .font(.caption)
                        .foregroundStyle(.muted)
                }
            }
            ForEach(records.prefix(4)) { record in
                NavigationLink(value: Route.video(record.summary)) {
                    HStack(spacing: 10) {
                        VideoThumbnail(video: record.summary, progress: record.progress, cornerRadius: 6, maxPixels: 200)
                            .frame(width: 72)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.summary.displayTitle).font(.callout.weight(.medium)).lineLimit(2)
                            if let left = remaining(record) {
                                Text(left).font(.caption).foregroundStyle(.muted)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .hoverLift()
                .help("Resume")
            }
            if records.count > 4 {
                Text("and \(records.count - 4) more in the list")
                    .font(.caption)
                    .foregroundStyle(.muted)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 18, style: .continuous))
    }

    private func remaining(_ record: WatchRecord) -> String? {
        guard let length = record.lengthSeconds, length > 0 else { return nil }
        return "\(max(1, Int((Double(length) - record.position) / 60))) min left"
    }
}
#endif

/// A history entry: like `VideoCard`, with the watch time in its metadata, "Remove from History"
/// in its context menu, and (Mac/iPhone) a checkmark while History is in Select mode.
private struct HistoryCard: View {
    let entry: HistoryEntry
    private var record: WatchRecord { entry.record }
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
            NavigationLink(value: Route.video(video)) { VideoThumbnail(video: video, progress: entry.isLatest ? record.progress : nil) }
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
        VideoThumbnail(video: video, progress: entry.isLatest ? record.progress : nil)
            #if os(iOS)
            .zoomSource(id: video.id, in: NowPlaying.shared.model?.summary.id == video.id || !entry.isLatest ? nil : transition)  // (one place to open from: its latest day)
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
            .cardShadow()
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
            // The channel on its own line, then how far it got and when.
            if let author = record.author, !author.isEmpty {
                detailText(author).lineLimit(1)
            }
            detailText(metadata).lineLimit(2)
        }
        .asksForViewCount(record.videoId)
    }

    private func detailText(_ text: String) -> some View {
        Text(text)
            #if os(iOS)
            .font(.system(size: 13))
            #else
            .font(.subheadline)
            #endif
            .foregroundStyle(.muted)
    }

    /// How far it got and when: "Watched 16:38" once it's finished (see `Watched`),
    /// "Unfinished, 38% · 16:38" when it was left part-way, "Started · 16:38" for a glance. An
    /// imported entry says only when: YouTube's history doesn't record how far.
    private var metadata: String {
        let time = entry.at.formatted(date: .omitted, time: .shortened)
        let watched: String
        if let spent = entry.watchedText {
            // That day's watching; on the latest day, how far it's got too.
            let far = entry.isLatest && record.isInProgress ? record.progress.map { ", \(Int(($0 * 100).rounded()))%" } ?? "" : ""
            watched = "\(spent)\(far) · \(time)"
        } else if !entry.isLatest {
            watched = time
        } else if record.isFinished {
            watched = "Watched \(time)"
        } else if record.isInProgress, let progress = record.progress {
            watched = "Unfinished, \(Int((progress * 100).rounded()))% · \(time)"
        } else if record.position > 0 {
            watched = "Started · \(time)"
        } else {
            watched = time
        }
        return [ViewCountStore.shared.text(for: record.videoId), watched].compactMap { $0 }.joined(separator: " · ")
    }
}

extension View {
    /// History's view count for this video, looked up once the row has stayed on screen a moment
    /// (scrolling quickly past a hundred rows asks about none of them).
    func asksForViewCount(_ videoId: String) -> some View {
        task(id: videoId) {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            ViewCountStore.shared.request(videoId)
        }
        .onDisappear { ViewCountStore.shared.cancel(videoId) }
    }
}

struct ChannelView: View {
    let channelId: String
    let fallbackName: String?
    @Environment(AppState.self) private var appState
    @Environment(\.modelContext) private var context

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
    private static let shortsSetting = WatchedSetting(PlaybackPreferences.showShortsKey, default: false)
    private var shortsEnabled: Bool { Self.shortsSetting.value }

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
                                        .environment(\.showsVideoChannel, false)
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
        .onAppear { FoundBy.opened(channel: channelId) }
        .task(id: channelId) {
            await load()
            #if !os(tvOS)
            SiriLearning.openedChannel(id: channelId, name: page?.name ?? fallbackName ?? "")
            #endif
        }
        // Library › Refresh (⌘R) refreshes the page showing.
        .reloadsOnRequest { await refresh() }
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
            // then Subscribe.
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
            keepPicture(fresh.avatar)
        } catch {
            if page == nil { errorMessage = error.localizedDescription }
        }
    }

    /// A followed channel's picture, kept with the subscription when it has none, so the sidebar, Home
    /// and the channel lists show it on every device. (Only a missing one: the address can differ
    /// from visit to visit, and each change would be a save and a sync.)
    private func keepPicture(_ avatar: String?) {
        guard let avatar, !avatar.isEmpty else { return }
        let id = channelId, profile = Profiles.currentId
        var descriptor = FetchDescriptor<Subscription>(predicate: #Predicate { $0.channelId == id && $0.profileId == profile })
        descriptor.fetchLimit = 1
        guard let sub = try? context.fetch(descriptor).first, sub.avatarURL?.isEmpty ?? true else { return }
        sub.avatarURL = avatar
        context.saveOrLog()
    }

    private var listKey: String { "\(showingShorts)|\(sort.rawValue)" }

    /// "Videos" (or a Videos/Shorts switch when Shorts are on), and how they're sorted.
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
                MenuChoices("Sort By", ChannelSort.allCases, selection: $sort) { Label($0.label, systemImage: $0.symbol) }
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
        } else if listKey == key {
            // Not answered (offline for a moment): there's still more to ask for.
            next = token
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

/// A choice of one among a few, straight in a menu: the chosen one ticked. (On the Mac a Picker in a menu
/// is a menu of its own, or has lines around it.)
struct MenuChoices<Value: Hashable, Row: View>: View {
    private let title: String
    private let values: [Value]
    @Binding private var selection: Value
    private let row: (Value) -> Row

    init(_ title: String, _ values: [Value], selection: Binding<Value>, @ViewBuilder row: @escaping (Value) -> Row) {
        self.title = title
        self.values = values
        _selection = selection
        self.row = row
    }

    var body: some View {
        #if os(macOS)
        ForEach(values, id: \.self) { value in
            Toggle(isOn: Binding(get: { selection == value }, set: { if $0 { selection = value } })) { row(value) }
                .toggleStyle(.automatic)
        }
        #else
        Picker(title, selection: $selection) {
            ForEach(values, id: \.self) { value in row(value).tag(value) }
        }
        #endif
    }
}
