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
                    .sectionTitle()
                Spacer(minLength: 12)
                if let note {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.muted)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                        .animation(.soft, value: note)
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
struct VideoSections<Card: View, Item: Identifiable, Between: View>: View {
    let sections: [(title: String, items: [Item])]
    /// A quiet word at the end of the first header ("Updated 3 min ago").
    var note: String? = nil
    /// Said beside a section's title, by title.
    var details: [String: String] = [:]
    #if os(macOS)
    /// The newest one twice as big, with the next beside it.
    var leads = false
    #endif
    @ViewBuilder var card: (Item) -> Card
    /// After the first section: rows of the page's own.
    @ViewBuilder var between: () -> Between

    private static var rowSpacing: CGFloat { Layout.gridSpacing * 1.4 }
    #if os(tvOS)
    private static var tvCardWidth: CGFloat { 500 }
    @Environment(\.dynamicTypeSize) private var typeSize
    /// A card's width on a shelf as wide as this: three across and a third of the next, or two and a
    /// third at the accessibility text sizes.
    private func tvCard(of width: CGFloat, more: Bool) -> CGFloat {
        let across: CGFloat = typeSize.isAccessibilitySize ? 2 : 3
        return more ? (width - across * Layout.gridSpacing) / (across + 0.3)
                    : min(Self.tvCardWidth * 3 / across, (width - (across - 1) * Layout.gridSpacing) / across)
    }
    /// How many shelves are made: the next few are always there to move down to, and more are added as they
    /// come near. (All of them at once was a shelf for every day of a long History.)
    @State private var made = 8
    #endif

    var body: some View {
        #if os(tvOS)
        // Apple TV: a shelf per section (Today, Yesterday…), each scrolling sideways. The next shelves are laid out before they're reached, so the remote always has one to move down to: in one
        // tall grid the next section didn't exist yet, and focus couldn't leave the first.
        VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
            ForEach(Array(sections.prefix(made).enumerated()), id: \.element.title) { index, section in
                VStack(alignment: .leading, spacing: 18) {
                    header(section.title, index: index)
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: Layout.gridSpacing) {
                            // Part of the next card shows, so a shelf with more to see says so at the
                            // edge (as Apple TV's own shelves do).
                            ForEach(section.items) { item in
                                card(item).containerRelativeFrame(.horizontal) { width, _ in
                                    tvCard(of: width, more: section.items.count > (typeSize.isAccessibilitySize ? 2 : 3))
                                }
                            }
                        }
                        .padding(.vertical, 30)  // room for the focused card to lift
                    }
                    .shelfScrolling()
                    .scrollIndicators(.hidden)
                }
                .focusSection()
                .onScrollVisibilityChange(threshold: 0.01) { visible in
                    if visible, index + 5 > made, made < sections.count {
                        made += 8
                        SpeedLog.note("shelves: \(min(made, sections.count)) of \(sections.count) made")
                    }
                }
            }
        }
        #elseif os(macOS)
        // The Mac: each section's title above a grid of its own. Headers inside a lazy grid threw the
        // page back up whenever the grid came into view during a trackpad scroll.
        VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
            ForEach(Array(sections.enumerated()), id: \.element.title) { index, section in
                VStack(alignment: .leading, spacing: 18) {
                    if !section.title.isEmpty { header(section.title, index: index) }
                    if index == 0, leads {
                        LeadGrid(items: section.items, card: card)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.gridMinimum), spacing: Layout.gridSpacing, alignment: .top)],
                                  alignment: .leading, spacing: Self.rowSpacing) {
                            ForEach(section.items) { card($0) }
                        }
                    }
                }
                if index == 0 { between() }
            }
        }
        #else
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.gridMinimum), spacing: Layout.gridSpacing, alignment: .top)],
                  alignment: .leading, spacing: Self.rowSpacing) {
            ForEach(Array(sections.enumerated()), id: \.element.title) { index, section in
                Section {
                    ForEach(section.items) { card($0) }
                } header: {
                    if !section.title.isEmpty { header(section.title, index: index)
                        // The gaps the separate sections had: a section's worth above, 18 points below.
                        .padding(.top, index == 0 ? 0 : max(Layout.sectionSpacing - Self.rowSpacing, 0))
                        .padding(.bottom, 18 - Self.rowSpacing)
                    }
                }
            }
        }
        #endif
    }

    #if os(tvOS)
    private static var detailFont: Font { .body.monospacedDigit() }
    #else
    private static var detailFont: Font { .subheadline.monospacedDigit() }
    #endif

    private func header(_ title: String, index: Int) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .sectionTitle()
            if let detail = details[title] { Text(detail).font(Self.detailFont).foregroundStyle(.muted).padding(.leading, 6) }
            Spacer(minLength: 12)
            if index == 0, let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.muted)
                    .lineLimit(1)
                    .contentTransition(.opacity)
                    .animation(.soft, value: note)
            }
        }
    }
}

extension VideoSections where Between == EmptyView {
    init(sections: [(title: String, items: [Item])], note: String? = nil, details: [String: String] = [:], @ViewBuilder card: @escaping (Item) -> Card) {
        self.init(sections: sections, note: note, details: details, card: card) { EmptyView() }
    }
}

#if !os(tvOS)
/// A grid whose first item is big, with the next few in rows beside it, ending where it ends. (A plain grid
/// where there's no room for that, or too few to fill it.)
struct LeadGrid<Item: Identifiable, Card: View>: View {
    let items: [Item]
    var minimum = Layout.gridMinimum
    /// Called when the last card appears, to load another page.
    var onReachEnd: (() -> Void)?
    @ViewBuilder var card: (Item) -> Card
    @Environment(\.dynamicTypeSize) private var typeSize

    /// The grid's width, and what it was last time: right from the first frame.
    @State private var width = LeadGridWidth.last
    private static var rowSpacing: CGFloat { Layout.gridSpacing * 1.4 }

    var body: some View {
        let beside = LeadLayout.Beside(width: width, minimum: minimum, spacing: Layout.gridSpacing, others: typeSize.isAccessibilitySize ? 0 : items.count - 1)
        VStack(alignment: .leading, spacing: Self.rowSpacing) {
            if let beside {
                LeadLayout(beside: beside, spacing: Layout.gridSpacing) {
                    ForEach(items.prefix(beside.count + 1)) { item in
                        last(item).environment(\.cardPlace, item.id == items.first?.id ? .lead : .beside)
                    }
                }
            }
            let rest = items.dropFirst(beside.map { $0.count + 1 } ?? 0)
            if !rest.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: minimum), spacing: Layout.gridSpacing, alignment: .top)],
                          alignment: .leading, spacing: Self.rowSpacing) {
                    ForEach(rest) { last($0) }
                }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: {
            width = $0
            LeadGridWidth.last = $0
        }
    }

    private func last(_ item: Item) -> some View {
        card(item).onAppear { if item.id == items.last?.id { onReachEnd?() } }
    }
}

/// The big card, and the rows beside it sharing out its height.
struct LeadLayout: SwiftUI.Layout {
    /// How the room beside the big one is used.
    struct Beside: Equatable {
        /// The big one's width.
        let lead: CGFloat
        let columns: Int
        let rows: Int
        var count: Int { columns * rows }

        /// Nil where there's no room for it, or fewer than `others` would fill.
        init?(width: CGFloat, minimum: CGFloat, spacing: CGFloat, others: Int) {
            let across = Int((width + spacing) / (minimum + spacing))
            guard across >= 3 else { return nil }
            // Two of the grid's columns, in line with the ones under it. Of three, half: a row needs more than one.
            lead = across == 3 ? (width - spacing) / 2 : (width - CGFloat(across - 1) * spacing) / CGFloat(across) * 2 + spacing
            // (Its picture, and two lines or so of words.)
            let height = lead * 9 / 16 + 72
            rows = max(2, Int(((height + LeadLayout.gap) / (Self.rowHeight + LeadLayout.gap)).rounded()))
            let room = max(1, Int((width - lead) / (Self.rowWidth + spacing)))
            guard others >= rows else { return nil }
            columns = min(room, others / rows)
        }

        private static let rowHeight: CGFloat = 96
        private static let rowWidth: CGFloat = 330
    }

    let beside: Beside
    let spacing: CGFloat
    /// Between one row and the next.
    static let gap: CGFloat = 16

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 1000
        return CGSize(width: width, height: heights(width, subviews).whole)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let lead = subviews.first else { return }
        let row = heights(bounds.width, subviews).row, column = columnWidth(bounds.width)
        lead.place(at: bounds.origin, proposal: ProposedViewSize(width: beside.lead, height: nil))
        for (index, view) in subviews.dropFirst().enumerated() {
            // (Read across, then down, as the grid under it is.)
            view.place(at: CGPoint(x: bounds.minX + beside.lead + spacing + CGFloat(index % beside.columns) * (column + spacing),
                                   y: bounds.minY + CGFloat(index / beside.columns) * (row + Self.gap)),
                       proposal: ProposedViewSize(width: column, height: row))
        }
    }

    private func columnWidth(_ width: CGFloat) -> CGFloat {
        max(0, (width - beside.lead - CGFloat(beside.columns) * spacing) / CGFloat(beside.columns))
    }

    /// Each row its share of the big one's height, or what its words need where that's more (larger text).
    private func heights(_ width: CGFloat, _ subviews: Subviews) -> (whole: CGFloat, row: CGFloat) {
        guard let lead = subviews.first else { return (0, 0) }
        let height = lead.sizeThatFits(ProposedViewSize(width: beside.lead, height: nil)).height
        let gaps = CGFloat(beside.rows - 1) * Self.gap, share = (height - gaps) / CGFloat(beside.rows)
        let column = columnWidth(width)
        let row = subviews.dropFirst().reduce(share) { max($0, $1.sizeThatFits(ProposedViewSize(width: column, height: share)).height) }
        return (max(height, row * CGFloat(beside.rows) + gaps), row)
    }
}

@MainActor private enum LeadGridWidth { static var last: CGFloat = 1000 }
#endif

/// "Clear all watch history?", asked from whatever it's attached to.
private struct ClearHistoryConfirmation: ViewModifier {
    @Binding var isPresented: Bool
    let clear: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog("Clear all watch history?", isPresented: $isPresented.clearOfVideo(), titleVisibility: .visible) {
            Button("Clear History", role: .destructive, action: clear)
        } message: {
            Text("Resume positions and watch time are cleared too. This can't be undone.")
        }
    }
}

/// Watch history grouped by day: a video watched on several days is under each. Mac and iPhone add search, a Select mode for removing several
/// videos at once, and a menu to clear today or everything; every card can be removed on its own.
struct HistoryView: View {
    @Environment(\.modelContext) private var context
    private let history = HistoryModel.shared
    @State private var pageId = UUID()
    @State private var confirmClear = false
    @State private var confirmClearToday = false
    @Environment(AppState.self) private var appState
    #if os(tvOS)
    /// The page opens on its newest video, not on Clear History.
    @FocusState private var isOnVideos: Bool
    #else
    /// Several picked to go, while that's being asked about.
    @State private var doomed: [HistoryEntry] = []
    /// How many are asked about (still said while the question closes).
    @State private var doomedCount = 0
    @State private var query = ""
    /// What the search found, and what for (worked out off the main thread).
    @State private var found: (query: String, list: HistoryList)?
    @State private var isSelecting = false
    @State private var selection: Set<String> = []
    /// The day picked in the week at the head of the page, and the week's first day (nil: the newest with anything in it).
    @State private var pickedDay: Date?
    @State private var pickedWeek: Date?
    #endif
    /// Bumped on every removal, to play a light haptic on iPhone.
    @State private var removals = 0
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif

    var body: some View {
        let groups = shown.days
        Group {
            if !history.isLoaded {
                // (A moment, for all but the longest history.)
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if history.list.isEmpty {
                LibraryEmptyState {
                    EmptyPage("No History Yet", symbol: "clock.arrow.circlepath", "Videos you watch show up here, and pick up where you left off.")
                }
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
        .houseLights(.video(groups.first?.entries.first?.videoId))
        .onPageShowing { history.page(pageId, isShowing: $0) }
        #if !os(tvOS)
        // Searched off the main thread: History can be thousands long.
        .task(id: "\(query)|\(history.serial)") {
            guard !query.isEmpty else { found = nil; return }
            let query = query, list = history.list
            let matches = await Task.detached(priority: .userInitiated) { list.matching(query) }.value
            guard !Task.isCancelled else { return }
            found = (query, matches)
            selection = selection.intersection(matches.days.flatMap { $0.entries.map(\.id) })
        }
        #endif
        #if os(macOS)
        .navigationSubtitle(history.isWhole ? videoCount(history.list.videoCount) : "")
        #endif
        #if os(tvOS)
        .toolbar(.hidden, for: .navigationBar)
        #else
        .listSearch($query, in: "History")
        #if os(iOS)
        // Searching keeps the bar's buttons: Select works on what was found, and Done ends it.
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        #endif
        .toolbar { toolbarContent }
        .namesItself((showsWeek || !query.isEmpty) && history.list.days.contains(where: Self.counts), searching: !query.isEmpty)
        .safeAreaInset(edge: .bottom) {
            if isSelecting { selectionBar.transition(.move(edge: .bottom).combined(with: .opacity)) }
        }
        .animation(.soft, value: isSelecting)
        // The selection bar has the bottom of the screen to itself: the mini player would sit on its buttons.
        .onChange(of: isSelecting) { _, selecting in
            withAnimation(.soft) { NowPlaying.shared.isTuckedAway = selecting }
        }
        // Coming back to the page still selecting (a video was opened over it): tucked away again.
        .onPageShowing { NowPlaying.shared.isTuckedAway = $0 && isSelecting }
        .onChange(of: history.list.isEmpty) { _, empty in if empty { endSelecting() } }
        #if os(iOS)
        // While selecting, the tab bar steps aside so the selection bar takes its place (like Photos).
        .toolbar(isSelecting ? .hidden : .visible, for: .tabBar)
        #endif
        #endif
        #if DEBUG && os(iOS)
        .task { await stress() }
        #elseif DEBUG && os(macOS)
        .task { HistoryMenuCheck.run(in: context) }
        #endif
        #if os(iOS)
        .feels(.tap, trigger: removals)
        #endif
        #if !os(tvOS)
        // (While selecting, the Remove button asks: the question points at it.)
        .modifier(removeQuestion(here: !isSelecting))
        #endif
        #if os(tvOS)
        // Apple TV asks in the middle of the screen; elsewhere the question belongs to the button that
        // asked it (see the toolbar).
        .modifier(ClearHistoryConfirmation(isPresented: $confirmClear, clear: clearAll))
        #endif
    }

    #if !os(tvOS)
    // MARK: The week

    /// The whole history with nothing being searched for or selected: only then does a week head the page.
    private var showsWeek: Bool { query.isEmpty && !isSelecting && WatchLog.isEnabled }

    /// The week picked, or the newest, that has something in it. (Shorts don't count: a week of nothing else has no wall.)
    private func week(_ groups: [HistoryList.Day]) -> WatchedWeek? {
        _ = ShortVideos.Changes.shared.serial
        guard showsWeek else { return nil }
        if let pickedWeek {
            let week = WatchedWeek(start: pickedWeek, in: history.list)
            if week.days.contains(where: { $0.count > 0 }) { return week }
        }
        return groups.first(where: Self.counts).map { WatchedWeek(start: WatchedWeek.start(of: $0.day), in: history.list) }
    }

    private static func counts(_ day: HistoryList.Day) -> Bool { day.entries.contains { !ShortVideos.contains($0.videoId) } }

    /// The day picked, if it's still in the week and has something in it, else the newest that has.
    private func day(in week: WatchedWeek) -> Date {
        if let pickedDay, week.days.contains(where: { $0.date == pickedDay && $0.count > 0 }) { return pickedDay }
        return week.days.last { $0.count > 0 }?.date ?? week.days.last?.date ?? .now
    }

    /// To the week before or after with anything in it.
    private func weekStep(_ groups: [HistoryList.Day], from week: WatchedWeek, back: Bool) -> (() -> Void)? {
        // (Seven days by the calendar: the week the clocks change isn't seven times 24 hours.)
        let end = Calendar.current.date(byAdding: .day, value: 7, to: week.start) ?? week.start.addingTimeInterval(7 * 86_400)
        guard let next = back ? groups.first(where: { $0.day < week.start && Self.counts($0) })?.day : groups.last(where: { $0.day >= end && Self.counts($0) })?.day else { return nil }
        return { withAnimation(.soft) { pickedWeek = WatchedWeek.start(of: next); pickedDay = nil } }
    }

    private func weekHeader(_ groups: [HistoryList.Day], _ week: WatchedWeek, isCompact: Bool) -> some View {
        let day = day(in: week)
        return HistoryWeekHeader(week: week, total: videoCount(history.list.videoCount), day: Binding(get: { day }, set: { pickedDay = $0 }), isCompact: isCompact,
                                 earlier: weekStep(groups, from: week, back: true), later: weekStep(groups, from: week, back: false))
    }
    #endif

    #if !os(tvOS)
    /// "3 videos · 14 min"
    private func dayDetail(_ day: HistoryList.Day) -> String {
        // (Shorts are listed and not timed, as in the week's bars.)
        let seconds = day.entries.reduce(0) { $0 + (ShortVideos.contains($1.videoId) ? 0 : $1.seconds) }
        return videoCount(day.entries.count) + (seconds < 60 ? "" : " · " + WatchedWeek.length(seconds))
    }

    private func details(_ groups: [HistoryList.Day]) -> [String: String] {
        Dictionary(groups.map { (dayTitle($0.day), dayDetail($0)) }, uniquingKeysWith: { first, _ in first })
    }

    /// A day's name, with how much was watched of it at the other end of the line.
    private func dayHeader(_ day: HistoryList.Day) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(dayTitle(day.day)).font(.title3.weight(.bold)).foregroundStyle(Color.primary)
            Spacer(minLength: 0)
            Text(dayDetail(day)).font(.subheadline.monospacedDigit()).foregroundStyle(.muted)
        }
        .textCase(nil)
        .lineLimit(1).minimumScaleFactor(0.8)
    }
    #endif

    #if os(tvOS)
    /// How long was watched each day, by the day's title.
    private func timeByDay(_ groups: [HistoryList.Day]) -> [String: String] {
        Dictionary(groups.compactMap { day in
            let seconds = day.entries.reduce(0) { $0 + $1.seconds }
            return seconds < 60 ? nil : (dayTitle(day.day), playlistLength(Int(seconds), more: false))
        }, uniquingKeysWith: { first, _ in first })
    }
    #endif

    private func grid(_ groups: [HistoryList.Day]) -> some View {
                ScrollView {
                    VStack(alignment: .leading, spacing: Self.gap) {
                        #if os(tvOS)
                        // In the page, not the navigation bar: tvOS floats bar items over the content as
                        // it scrolls. A standard button, focused and drawn by the system.
                        // No title: the sidebar's pill already says History.
                        HStack {
                            Spacer()
                            Button("Clear History…", systemImage: "trash", role: .destructive) { confirmClear = true }
                                .actionButtonStyle()
                        }
                        .focusSection()
                        #endif
                        #if os(tvOS)
                        VideoSections(sections: groups.map { (dayTitle($0.day), $0.entries) }, details: timeByDay(groups)) { record in
                            card(record)
                        }
                        .focused($isOnVideos)
                        #else
                        if let week = week(groups) {
                            let day = day(in: week)
                            weekHeader(groups, week, isCompact: false)
                            // The day picked comes first.
                            VideoSections(sections: (groups.filter { $0.day == day } + groups.filter { $0.day != day }).map { (dayTitle($0.day), $0.entries) }, details: details(groups)) { card($0) }
                        } else {
                            VideoSections(sections: groups.map { (dayTitle($0.day), $0.entries) }, details: details(groups)) { card($0) }
                        }
                        #endif
                    }
                    .padding(.horizontal, Layout.sidePadding)
                    #if os(tvOS)
                    // (The button is in line with the page's name, at the other side.)
                    .padding(.top, -50).padding(.bottom, Layout.pagePadding)
                    .defaultFocus($isOnVideos, true, priority: .userInitiated)
                    #else
                    .padding(.vertical, Layout.pagePadding)
                    #endif
                }
                #if os(iOS)
                .refreshable { await NowWatching.shared.refresh() }
                #endif
    }

    #if os(tvOS)
    private static let gap: CGFloat = 26
    #else
    private static let gap = Layout.sectionSpacing
    #endif

    #if os(iOS)
    /// iPhone: this week's watching, then the days as sections of rows (with the time each was watched),
    /// each swiped away on its own or picked in Select.
    private func phoneList(_ groups: [HistoryList.Day]) -> some View {
        List(selection: $selection) {
            let week = week(groups), day = week.map(day(in:))
            if let week {
                weekHeader(groups, week, isCompact: true)
                    .listRowInsets(EdgeInsets(top: 4, leading: Layout.pagePadding, bottom: 12, trailing: Layout.pagePadding))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .selectionDisabled()
            }
            // The day picked comes first.
            ForEach(groups.filter { $0.day == day } + groups.filter { $0.day != day }, id: \.day) { group in
                Section {
                    ForEach(group.entries) { record in
                        HistoryRow(entry: record, isSelecting: isSelecting) { removeOne(record) }
                            .tag(record.id)
                            .listRowInsets(EdgeInsets(top: 6, leading: Layout.pagePadding, bottom: 6, trailing: Layout.pagePadding))
                            .listRowSeparator(.hidden)
                            // (The player opens over the page, not as the next one, so the list never learns that
                            // the tapped row can let go of its grey.)
                            .listRowBackground(isSelecting ? nil : Color.clear)
                            .swipeActions(edge: .trailing) {
                                Button("Remove", systemImage: "trash", role: .destructive) { removeOne(record) }
                                    .tint(.red)
                            }
                    }
                } header: {
                    dayHeader(group).listRowInsets(EdgeInsets(top: 8, leading: Layout.pagePadding, bottom: 8, trailing: Layout.pagePadding))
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
    /// How many of the day are pictures: as many as two lines of them hold. (The rest are rows under them.)
    private static let pictured = 8

    /// The week, the day picked in it as pictures (and rows, for more than those hold), and what was left unfinished. Then
    /// the other days as rows (with the time each was watched; click to select, double-click or Return to play, Delete to
    /// remove, right-click for the video's menu or to remove several). Searching or selecting, every day is rows.
    private func macPage(_ groups: [HistoryList.Day]) -> some View {
        let week = week(groups), day = week.map(day(in:))
        let picked = groups.first { $0.day == day }
        // (What's in the pictures is on the page already.)
        let above = week == nil ? [] : Set(picked?.entries.map(\.videoId) ?? [])
        let allUnfinished = unfinishedThisWeek, unfinished = allUnfinished.filter { !above.contains($0.videoId) }
        return List(selection: $selection) {
                if let week, let picked {
                    VStack(alignment: .leading, spacing: 28) {
                        weekHeader(groups, week, isCompact: false)
                        dayHeader(picked)
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: Layout.gridMinimum), spacing: Layout.gridSpacing, alignment: .top)],
                                  alignment: .leading, spacing: 24) {
                            ForEach(picked.entries.prefix(Self.pictured)) { card($0) }
                        }
                    }
                    .padding(.top, 14).padding(.bottom, 18)
                    .padding(.horizontal, Layout.sidePadding - 16)
                    .listRowSeparator(.hidden)
                    .selectionDisabled()
                    ForEach(picked.entries.dropFirst(Self.pictured)) { macRow($0) }
                }
                // (With no week too, when watch time isn't kept.)
                if query.isEmpty, !isSelecting, !unfinished.isEmpty {
                    HistoryUnfinishedShelf(records: unfinished, isRest: unfinished.count < allUnfinished.count)
                        // (Clear of the day's own rows, when it has more than the pictures hold.)
                        .padding(.top, week != nil && (picked?.entries.count ?? 0) > Self.pictured ? 22 : 0)
                        .padding(.bottom, 18)
                        .padding(.horizontal, Layout.sidePadding - 16)
                        .listRowSeparator(.hidden)
                        .selectionDisabled()
                }
                ForEach(groups.filter { $0.day != picked?.day }, id: \.day) { group in
                    Section {
                        ForEach(group.entries) { macRow($0) }
                    } header: {
                        dayHeader(group)
                            .padding(.top, 8)
                            .padding(.horizontal, Layout.sidePadding - 16)
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .onDeleteCommand { askToRemove(selectedRecords) }
            .contextMenu(forSelectionType: String.self) { ids in
                let chosen = visibleRecords.filter { ids.contains($0.id) }
                if chosen.count == 1, let record = chosen.first {
                    Button("Remove from History", systemImage: "minus.circle", role: .destructive) { removeOne(record) }
                    Divider()
                    VideoContextMenu(video: record.asPlayed)
                } else if !chosen.isEmpty {
                    Button("Remove \(chosen.count) from History", systemImage: "minus.circle", role: .destructive) { askToRemove(chosen) }
                }
            } primaryAction: { ids in
                // Double-click or Return: the video (the first, when several are picked).
                guard let record = visibleRecords.first(where: { ids.contains($0.id) }) else { return }
                PlayQueue.shared.openAsPlayed(record.videoId)
                DeepLinkRouter.shared.open(.video(id: record.videoId, title: record.title))
            }
    }

    /// Plain, so a click selects (a link in each took the click and opened the video). In Select, each has a tick circle
    /// and a click adds or takes away that row.
    private func macRow(_ record: HistoryEntry) -> some View {
        HStack(spacing: 10) {
            if isSelecting {
                let picked = selection.contains(record.id)
                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(picked ? AnyShapeStyle(Color.metubeRed) : AnyShapeStyle(.secondary))
                    .contentTransition(.symbolEffect(.replace))
                    .accessibilityHidden(true)
            }
            HistoryRow(entry: record, isSelecting: true) { removeOne(record) }
        }
        // (In line with the week and the pictures over them.)
        .padding(.horizontal, Layout.sidePadding - 16)
        .contentShape(Rectangle())
        // (In Select, the list's own selection would replace the picks with each click, and highlight only the last.)
        .gesture(TapGesture().onEnded { toggle(record) }, isEnabled: isSelecting)
        .selectionDisabled(isSelecting)
        .tag(record.id)
        .listRowSeparator(.hidden)
        .padding(.vertical, 3)
    }

    /// Started this week and not finished, newest first (without Shorts, and songs, which start over).
    private var unfinishedThisWeek: [HistoryEntry] {
        let start = Calendar.current.dateInterval(of: .weekOfYear, for: .now)?.start ?? .now.addingTimeInterval(-7 * 86_400)
        _ = ShortVideos.Changes.shared.serial
        // Newest first: stop at the start of the week instead of reading the whole history.
        return Array(history.list.days.prefix { $0.day >= start }.lazy.flatMap(\.entries).filter {
            $0.isLatest && $0.isResumable
                && !PlaybackSession.startsOver(id: $0.videoId, title: $0.title, channelId: $0.channelId, author: $0.author, length: $0.lengthSeconds)
        }.prefix(50))
    }
    #endif

    @ViewBuilder private func card(_ record: HistoryEntry) -> some View {
        #if os(tvOS)
        HistoryCard(entry: record) { removeOne(record) }
        #else
        HistoryCard(entry: record, isSelecting: isSelecting,
                    isSelected: selection.contains(record.id),
                    toggle: { toggle(record) }) { removeOne(record) }
            .transition(.scale(scale: 0.9).combined(with: .opacity))
        #endif
    }

    // MARK: Filtering and grouping

    /// The days as listed: all of them, or those with something the search found. (While one is being
    /// looked for, the last one's results stay.)
    private var shown: HistoryList {
        #if os(tvOS)
        return history.list
        #else
        return query.isEmpty ? history.list : found?.list ?? history.list
        #endif
    }

    private var visibleRecords: [HistoryEntry] { shown.days.flatMap(\.entries) }

    private func dayTitle(_ day: Date) -> String { DayNames.name(of: day) }

    // MARK: Removing

    /// That day's watching of each goes, from the log and from what KoTube knows. A video watched on
    /// other days too stays in History under the latest of them.
    private func remove(_ items: [HistoryEntry]) {
        guard !items.isEmpty else { return }
        let profile = Profiles.currentId
        guard history.isWhole else {
            // (Opened a moment ago, and the rest of a long history is still being read.)
            Task {
                await history.whole()
                if history.isWhole, profile == Profiles.currentId { remove(items) }
            }
            return
        }
        let videos = Set(items.map(\.videoId)), all = history.days(of: videos)
        // (A whole history picked: read once rather than asked for by thousands of names.)
        let few = videos.count <= 400
        let records = (try? context.fetch(FetchDescriptor<WatchRecord>(predicate: few ? #Predicate { videos.contains($0.videoId) && $0.profileId == profile }
                                                                                     : #Predicate { $0.profileId == profile }))) ?? []
        let byVideo = Dictionary(grouping: records.lazy.filter { videos.contains($0.videoId) }, by: \.videoId)
        var forgotten: [(id: String, days: Set<Date>?)] = []
        // (Gathered, and each done once for all of them.)
        var leaving: [String] = [], unlogged: [String] = [], notesGone: [String] = []
        withAnimation(.soft) {
            for gone in Dictionary(grouping: items, by: \.videoId).values {
                let id = gone[0].videoId, goneDays = Set(gone.map(\.day))
                let left = (all[id] ?? []).filter { !goneDays.contains($0.day) }
                // (Every copy of it: another device's may not have been made one with this yet.)
                let copies = byVideo[id] ?? []
                // (Its latest day gone, or all of it: a player still holding it doesn't put it back.)
                if left.isEmpty || gone.contains(where: \.isLatest) { leaving.append(id) }
                if let latest = left.max(by: { $0.at < $1.at }) {
                    WatchLog.forget(videoId: id, days: goneDays, in: context)
                    if gone.contains(where: \.isLatest) {
                        // Where it was left belonged to the day that's gone.
                        for record in copies { record.lastWatched = latest.at; record.position = 0 }
                    }
                } else {
                    // The last of it: everything in the log goes, seen here yet or not.
                    unlogged.append(id)
                    copies.forEach(context.delete)
                }
                forgotten.append((id, left.isEmpty ? nil : goneDays))
                // Its quick note to the other devices goes too, and a late one can't put it back.
                if left.isEmpty || gone.contains(where: \.isLatest) { notesGone.append(id) }
            }
            if !leaving.isEmpty {
                WatchLog.leave(leaving)
                PlayedLists.shared.forget(leaving)
            }
            // (A few hundred names at a time: the library asks for them all in one question.)
            for start in stride(from: 0, to: unlogged.count, by: 400) {
                WatchLog.forget(videoIds: Array(unlogged[start..<min(start + 400, unlogged.count)]), in: context)
            }
            NowWatching.shared.removed(notesGone, profile: profile)
            history.remove(Set(items.map(\.id)))
            context.saveOrLog()
        }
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

    private func removeOne(_ item: HistoryEntry) {
        remove([item])
        appState.announce("Removed from History")
    }

    private func clearAll() {
        withAnimation(.soft) {
            do {
                try context.delete(model: WatchRecord.self, where: WatchRecord.inProfile)
                WatchLog.leave(history.list.days.lazy.flatMap(\.entries).filter(\.isLatest).prefix(200).map(\.videoId))
                NowWatching.shared.removedAll(profile: Profiles.currentId)
                PlayedLists.shared.forgetAll()
                NotificationCenter.default.post(name: NotificationCenter.historyEmptied, object: nil)
            } catch {
                Log.library.error("History not cleared: \(error.logged, privacy: .public)")
                return appState.announce("Couldn't Clear History", symbol: "exclamationmark.triangle.fill")
            }
            WatchLog.forget(videoIds: nil, in: context)
            history.clear()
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
            #if !os(tvOS)
            LibraryIndex.rebuild()  // nothing cleared stays findable in Spotlight
            WidgetShelfWriter.historyCleared()
            #endif
            removals += 1
            appState.announce("History Cleared")
        }
    }

    #if !os(tvOS)
    /// One goes at once (it's a single thing, named in the menu). Several are asked about first, and so is
    /// whatever was picked in Select.
    private func askToRemove(_ items: [HistoryEntry]) {
        if items.count > 1 || isSelecting {
            doomed = items
            doomedCount = items.count
        } else if let one = items.first {
            removeOne(one)
        }
    }

    private func removeQuestion(here: Bool) -> RemoveQuestion {
        RemoveQuestion(count: doomedCount, isPresented: Binding(get: { here && !doomed.isEmpty }, set: { if !$0 { doomed = [] } })) {
            let items = doomed
            doomed = []
            selection = []
            remove(items)
            appState.announce("Removed from History")
        }
    }

    private var todayRecords: [HistoryEntry] { history.list.days.first.flatMap { Calendar.current.isDateInToday($0.day) ? $0.entries : nil } ?? [] }
    private var selectedRecords: [HistoryEntry] { visibleRecords.filter { selection.contains($0.id) } }
    private var allSelected: Bool { !visibleRecords.isEmpty && selectedRecords.count == visibleRecords.count }

    private func toggle(_ record: HistoryEntry) {
        withAnimation(.press) {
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
                Button("Done") { withAnimation(.soft) { endSelecting() } }
                    .keyboardShortcut(.cancelAction)
            }
        } else {
            ToolbarItem(placement: .primaryAction) {
                Button("Select") { withAnimation(.soft) { isSelecting = true } }
                    .disabled(history.list.isEmpty)
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Clear Today…", systemImage: "calendar.badge.minus", role: .destructive) { confirmClearToday = true }
                        .disabled(todayRecords.isEmpty)
                    Button("Clear All History…", systemImage: "trash", role: .destructive) { confirmClear = true }
                        .disabled(history.list.isEmpty)
                } label: {
                    Label("More", systemImage: "ellipsis")
                }
                .menuIndicator(.hidden)
                // On the button that asked: attached to the page, the question appeared at the bottom
                // of the screen, pointing at nothing.
                .modifier(ClearHistoryConfirmation(isPresented: $confirmClear, clear: clearAll))
                .confirmationDialog("Clear today's history?", isPresented: $confirmClearToday.clearOfVideo(), titleVisibility: .visible) {
                    Button("Clear Today", role: .destructive) {
                        remove(todayRecords)
                        appState.announce("Today's History Cleared")
                    }
                } message: {
                    Text("What you watched today is removed from History on all your devices.")
                }
            }
        }
    }

    private var selectionButtons: some View {
        HStack(spacing: 12) {
            Button {
                withAnimation(.press) {
                    selection = allSelected ? [] : Set(visibleRecords.map(\.id))
                }
            } label: {
                Label(allSelected ? "Deselect All" : "Select All", systemImage: allSelected ? "circle" : "checkmark.circle").noSquish()
            }
            .buttonStyle(.glass)
            Button(role: .destructive) {
                askToRemove(selectedRecords)
            } label: {
                Label(selectedRecords.isEmpty ? "Remove" : "Remove \(selectedRecords.count)", systemImage: "trash")
                    .contentTransition(.numericText())
                    .noSquish()
            }
            .buttonStyle(.glassProminent)
            .tint(.red)
            .disabled(selectedRecords.isEmpty)
            .modifier(removeQuestion(here: isSelecting))
        }
    }

    /// Floating glass bar while selecting: Select All / Deselect All and the destructive Remove.
    private var selectionBar: some View {
        GlassEffectContainer {
            // With words where they fit; symbols alone where large text leaves no room for both.
            ViewThatFits(in: .horizontal) {
                selectionButtons.labelStyle(.titleAndIcon)
                selectionButtons.labelStyle(.iconOnly)
            }
            .controlSize(.large)
        }
        .padding(.bottom, 16)
        .frame(maxWidth: .infinity)
    }
    #endif
}

#if DEBUG && os(iOS)
extension HistoryView {
    /// See `HistoryStress`.
    fileprivate func stress() async {
        guard let seconds = HistoryStress.seconds, let demo = DemoLaunch.value("--demo-tab"), demo == "history" else { return }
        HistoryStress.fill(context)
        let seed = DemoLaunch.value("--demo-stress-seed").flatMap(UInt64.init) ?? UInt64.random(in: 1...99_999)
        var dice = HistoryStress.Dice(state: seed), steps = 0, added = 1_500
        try? await Task.sleep(for: .seconds(3))
        await history.whole()
        print("stress: seed \(seed), \(history.list.videoCount) videos on \(history.list.days.count) days")
        let names = ["day", "day", "day", "week", "week", "arrive", "arrive", "worker", "worker", "remove", "remove several", "select", "tick", "search", "fling", "fling", "counts", "counts", "kinds", "played", "video", "video", "refresh", "ask remove", "ask remove", "ask today", "ask all", "turn", "turn", "home", "home"]
        let end = Date.now.addingTimeInterval(seconds)
        while Date.now < end {
            let step = names.filter { HistoryStress.only?.contains($0) ?? true }.randomElement(using: &dice) ?? "day"
            steps += 1
            print("stress: \(steps) \(step)"); fflush(stdout)
            let groups = shown.days
            switch step {
            case "day":
                guard let week = week(groups), let one = week.days.filter({ $0.count > 0 }).randomElement(using: &dice) else { break }
                withAnimation(.click) { pickedDay = one.date }
            case "week":
                guard let week = week(groups) else { break }
                weekStep(groups, from: week, back: Bool.random(using: &dice))?()
            case "arrive":
                added += 1
                context.insert(WatchRecord(videoId: HistoryStress.name(added), title: "Arrived \(added)", author: "Channel", channelId: "UCstress1", lengthSeconds: 700,
                                           position: 200, lastWatched: .now.addingTimeInterval(-Double.random(in: 0...500_000, using: &dice))))
                context.saveOrLog()
            case "worker":
                await LibraryMaintenance.background().stir(Int.random(in: 0..<added, using: &dice))
            case "remove":
                if let one = groups.prefix(4).flatMap(\.entries).randomElement(using: &dice) { removeOne(one) }
            case "remove several":
                remove(Array(groups.prefix(3).flatMap(\.entries).shuffled(using: &dice).prefix(Int.random(in: 2...12, using: &dice))))
            case "select":
                withAnimation(.soft) { if isSelecting { endSelecting() } else { isSelecting = true } }
            case "tick":
                if isSelecting, let one = groups.first?.entries.randomElement(using: &dice) { toggle(one) }
            case "search":
                query = query.isEmpty ? ["Sample", "12", "Arrived", "zzz"].randomElement(using: &dice)! : ""
            case "fling":
                HistoryStress.fling(&dice)
            case "video":
                guard !isSelecting, let one = groups.first?.entries.randomElement(using: &dice) else { break }
                DeepLinkRouter.shared.open(.video(id: one.videoId, title: one.title))
                try? await Task.sleep(for: .seconds(Double.random(in: 0.1...2, using: &dice)))
                NotificationCenter.default.post(name: HistoryStress.closeVideo, object: nil)
            case "counts":
                // (Fifty rows a line taller at once, as an answer brings them.)
                for one in groups.prefix(8).flatMap(\.entries).shuffled(using: &dice).prefix(50) { ViewCountStore.shared.learned(one.videoId, views: Int.random(in: 1...9_000_000, using: &dice)) }
            case "kinds":
                ShortVideos.note(groups.prefix(8).flatMap(\.entries).shuffled(using: &dice).prefix(5).map(\.videoId))
            case "played":
                // (Another line, of the playlist it was last played in.)
                let some = Array(groups.prefix(4).flatMap(\.entries).shuffled(using: &dice).prefix(8))
                PlayedLists.shared.forget(some.suffix(4).map(\.videoId))
                for one in some.prefix(4) { PlayedLists.shared.played(one.videoId, in: .init(playlistId: "downloads.stress", name: "Stress", videos: some.map(\.summary))) }
            case "ask remove":
                // (As a finger does it: Select, some ticked, Remove, and the answer.)
                if !isSelecting { withAnimation(.soft) { isSelecting = true }; try? await Task.sleep(for: .milliseconds(500)) }
                selection = Set((groups.first?.entries ?? []).shuffled(using: &dice).prefix(Int.random(in: 1...60, using: &dice)).map(\.id))
                try? await Task.sleep(for: .milliseconds(60))
                askToRemove(selectedRecords)
                try? await Task.sleep(for: .milliseconds([60, 250, 700, 1_000].randomElement(using: &dice)!))
                if Bool.random(using: &dice) { let items = doomed; doomed = []; selection = []; remove(items) } else { doomed = [] }
                if Bool.random(using: &dice) { withAnimation(.soft) { endSelecting() } }
            case "ask today":
                if isSelecting { withAnimation(.soft) { endSelecting() }; try? await Task.sleep(for: .milliseconds(400)) }
                confirmClearToday = true
                try? await Task.sleep(for: .milliseconds([60, 250, 700, 1_000].randomElement(using: &dice)!))
                confirmClearToday = false
                if Bool.random(using: &dice) { remove(todayRecords) }
                if Bool.random(using: &dice) { withAnimation(.soft) { isSelecting = true } }
            case "ask all":
                guard Int.random(in: 0..<4, using: &dice) == 0 else { break }
                if isSelecting { withAnimation(.soft) { endSelecting() }; try? await Task.sleep(for: .milliseconds(400)) }
                confirmClear = true
                try? await Task.sleep(for: .milliseconds(700))
                confirmClear = false
                clearAll()
                try? await Task.sleep(for: .milliseconds(300))
                HistoryStress.fill(context)
            case "turn":
                // A video opened and filling the screen, on its side, then back: on the widest iPhones the page under it is
                // another one meanwhile (the iPad's).
                if isSelecting { withAnimation(.soft) { endSelecting() } }
                query = ""
                guard let one = shown.days.first?.entries.randomElement(using: &dice) else { break }
                func wait(_ times: [Double]) async { try? await Task.sleep(for: .seconds(times.randomElement(using: &dice)!)) }
                let withVideo = Int.random(in: 0..<4, using: &dice) > 0
                if withVideo { DeepLinkRouter.shared.open(.video(id: one.videoId, title: one.title)); await wait([0.3, 1, 2]) }
                Orientation.setFullScreen(true)
                await wait([0.1, 0.5, 1.2])
                print("stress:   regular width: \(sizeClass == .regular), \(HistoryStress.screen)"); fflush(stdout)
                Orientation.setFullScreen(false)
                await wait([0, 0.1, 0.5, 1])
                if withVideo { NotificationCenter.default.post(name: HistoryStress.closeVideo, object: nil); await wait([0.05, 0.6, 1]) }
            case "home":
                // (Home's cards hold the same videos.)
                appState.goTo(.feed)
                try? await Task.sleep(for: .milliseconds([50, 400, 1_200].randomElement(using: &dice)!))
                appState.goTo(.library)
            case "refresh":
                history.reread()
            default: break
            }
            try? await Task.sleep(for: .milliseconds([0, 16, 60, 200, 450, 700].randomElement(using: &dice)!))
        }
        print("stress: done, \(steps) steps"); fflush(stdout)
    }
}
#endif

#if !os(tvOS)
/// Videos picked to go from History.
private struct RemoveQuestion: ViewModifier {
    let count: Int
    @Binding var isPresented: Bool
    let remove: () -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog("Remove \(videoCount(count)) from History?", isPresented: $isPresented.clearOfVideo(), titleVisibility: .visible) {
            Button("Remove \(count)", role: .destructive, action: remove)
        } message: {
            Text(count == 1 ? "It's removed from History on all your devices." : "They're removed from History on all your devices.")
        }
    }
}

/// History on iPhone and the Mac: the time it was watched, the picture with how far you got, the
/// title, and how much is left (or that it's been watched).
private struct HistoryRow: View {
    let entry: HistoryEntry
    private var record: HistoryEntry { entry }
    /// In Select, a tap picks the row (the list's own selection) instead of opening the video.
    var isSelecting = false
    let remove: () -> Void
    @Environment(\.videoTransition) private var transition
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var timeColumn: CGFloat = 62

    private var video: VideoSummary { record.asPlayed }
    private var placeShown: Double? { entry.placeShown }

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
                VideoThumbnail(video: video, progress: placeShown, cornerRadius: Corner.picture, maxPixels: 400)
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
                    PlayingListNote(videoId: record.videoId).font(.caption.weight(.medium)).foregroundStyle(.muted)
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
            } else if placeShown != nil, let length = record.lengthSeconds, length > 0, record.position > 0 {
                parts.append("\(max(1, Int((Double(length) - record.position) / 60))) min left")
            }
        }
        if let views = ViewCountStore.shared.text(for: record.videoId) { parts.append(views) }
        return parts.joined(separator: " · ")
    }
}

#endif

#if os(macOS)
#endif

#if !os(tvOS)
/// Opens a video's page. On the Mac, not as a link: a list there opens a link in a row whenever the row is selected,
/// wherever in it was pressed.
private struct OpensVideo<Content: View>: View {
    let video: VideoSummary
    @ViewBuilder let content: Content

    var body: some View {
        #if os(macOS)
        Button {
            if video.asPlayed == true { PlayQueue.shared.openAsPlayed(video.id) }
            DeepLinkRouter.shared.open(.video(id: video.id, title: video.title))
        } label: { content }.buttonStyle(.plain)
        #else
        NavigationLink(value: Route.video(video)) { content }.buttonStyle(.plain)
        #endif
    }
}
#endif

#if os(macOS)
/// In the Mac's History: the videos started this week and not finished, one click from picking up again.
private struct HistoryUnfinishedShelf: View {
    let records: [HistoryEntry]
    /// Others are on the page already, over it.
    let isRest: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("Left Unfinished").subsectionTitle()
                Text(isRest ? "\(records.count) more started this week" : "\(videoCount(records.count)) started this week").font(.subheadline).foregroundStyle(.muted)
            }
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(records) { record in
                        OpensVideo(video: record.asPlayed) {
                            VStack(alignment: .leading, spacing: 8) {
                                VideoThumbnail(video: record.summary, cornerRadius: Corner.picture, showsDuration: false, maxPixels: 440)
                                    .overlay(alignment: .bottom) { ProgressLine(progress: record.progress ?? 0).frame(height: 4).padding(9) }
                                    .hoverLift()
                                Text(record.summary.displayTitle).font(.callout.weight(.semibold)).lineLimit(2)
                                if let left = remaining(record) { Text(left).font(.caption).foregroundStyle(.muted) }
                                PlayingListNote(videoId: record.videoId).font(.caption.weight(.medium)).foregroundStyle(.muted)
                            }
                            .frame(width: 190, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .cardMenu(record.asPlayed)
                        .help("Resume")
                    }
                }
                .padding(.vertical, 6)
            }
            .scrollIndicators(.hidden)
        }
    }

    private func remaining(_ record: HistoryEntry) -> String? {
        guard let length = record.lengthSeconds, length > 0 else { return nil }
        return "\(max(1, Int((Double(length) - record.position) / 60))) min left"
    }
}
#endif

/// A history entry: like `VideoCard`, with the watch time in its metadata, "Remove from History"
/// in its context menu, and (Mac/iPhone) a checkmark while History is in Select mode.
private struct HistoryCard: View {
    let entry: HistoryEntry
    private var record: HistoryEntry { entry }
    var isSelecting = false
    var isSelected = false
    var toggle: () -> Void = {}
    let remove: () -> Void
    @Environment(\.channelAvatars) private var avatars
    #if os(iOS)
    @Environment(\.videoTransition) private var transition
    /// The words follow the text size chosen in Settings, as every other card's do.
    @ScaledMetric(relativeTo: .subheadline) private var textScale: CGFloat = 1
    private var wordScale: CGFloat { min(textScale, 1.45) }
    #endif

    private var video: VideoSummary { record.asPlayed }
    private var placeShown: Double? { entry.placeShown }

    var body: some View {
        #if os(tvOS)
        VStack(alignment: .leading, spacing: 14) {
            NavigationLink(value: Route.video(video)) { VideoThumbnail(video: video, progress: placeShown) }
                .buttonStyle(.card)
                .accessibilityLabel(video.spokenName)
                .speaksMarks(of: video)
                .lightsRoom(.video(video.id))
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
                    OpensVideo(video: video) { thumbnail.contentShape(Rectangle()) }
                        .accessibilityHidden(true)
                    HStack(alignment: .top, spacing: 12) {
                        #if os(macOS)
                        AvatarView(url: video.channelId.flatMap { avatars[$0] }, name: video.author ?? "", size: 36)
                            .onTapGesture { if let id = video.channelId, !id.isEmpty { DeepLinkRouter.shared.open(.channel(id: id, name: video.author)) } }
                            .accessibilityAddTraits(.isButton)
                            .accessibilityLabel(video.author.map { "\($0)'s channel" } ?? "Channel")
                            .help(video.author.map { "Go to \($0)" } ?? "Go to channel")
                        #else
                        ChannelAvatarLink(video: video)
                        #endif
                        OpensVideo(video: video) {
                            HStack(alignment: .top, spacing: 0) {
                                captions
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .speaksMarks(of: video)
                        #if os(macOS)
                        .accessibilityAction(named: "Remove from History", remove)
                        #endif
                    }
                }
                .cardMenu(video) {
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
        VideoThumbnail(video: video, progress: placeShown)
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
                        .foregroundStyle(.white, isSelected ? Color.accentFill : .clear)
                        .background(Circle().fill(.black.opacity(isSelected ? 0 : 0.35)).padding(2))
                        .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
                        .contentTransition(.symbolEffect(.replace))
                        .padding(10)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            // (Before the shrink: what's behind the picture gets smaller with it.)
            .cardShadow()
            .scaleEffect(isSelecting && isSelected ? 0.95 : 1)
            .hoverLift()
            .animation(.press, value: isSelected)
            .animation(.press, value: isSelecting)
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
                .font(.system(size: 15.5 * wordScale, weight: .semibold))
                .lineSpacing(2.5)
                #elseif os(tvOS)
                .font(.body.weight(.semibold))
                #else
                .font(.headline)
                #endif
                #if os(tvOS)
                // (A shelf is as tall as its first card: with one height for all, a long title further along
                // doesn't take the room from its own picture.)
                .lineLimit(2, reservesSpace: true)
                #else
                .lineLimit(3)
                #endif
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            // The channel on its own line, then how far it got and when.
            if let author = record.author, !author.isEmpty {
                detailText(author).lineLimit(1)
            }
            #if os(tvOS)
            detailText(metadata).lineLimit(2, reservesSpace: true)
            #else
            detailText(metadata).lineLimit(2)
            PlayingListNote(videoId: record.videoId).font(.caption.weight(.medium)).foregroundStyle(.muted)
            #endif
        }
        .asksForViewCount(record.videoId)
    }

    private func detailText(_ text: String) -> some View {
        Text(text)
            #if os(iOS)
            .font(.system(size: 13 * wordScale))
            #elseif os(tvOS)
            .font(.caption)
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
            let far = placeShown != nil && record.isInProgress ? record.progress.map { ", \(Int(($0 * 100).rounded()))%" } ?? "" : ""
            watched = "\(spent)\(far) · \(time)"
        } else if !entry.isLatest {
            watched = time
        } else if record.isFinished {
            watched = "Watched \(time)"
        } else if record.isInProgress, let progress = placeShown {
            watched = "Unfinished, \(Int((progress * 100).rounded()))% · \(time)"
        } else if record.position > 0 {
            watched = "Started · \(time)"
        } else {
            watched = time
        }
        #if os(tvOS)
        // (In the two lines there's always room for: every card on a shelf is one height.)
        let list = PlayQueue.shared.listNote(for: record.videoId)
        #else
        let list: String? = nil
        #endif
        return [ViewCountStore.shared.text(for: record.videoId), watched, list].compactMap { $0 }.joined(separator: " · ")
    }
}

private extension HistoryEntry {
    /// How far it got, for the line on its picture: only on its latest day, and not for a song, which starts over
    /// however it's opened.
    @MainActor var placeShown: Double? {
        guard isLatest else { return nil }
        let isSong = PlaybackSession.isSong(id: videoId, title: title, channelId: channelId, author: author, length: lengthSeconds)
        return isSong && (lengthSeconds ?? 0) <= WatchKind.longestSong && !isFinished ? nil : progress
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
    /// The next page couldn't be fetched.
    @State private var moreFailed = false
    /// The tab and sort the videos on the page belong to: what the picker goes back to when another
    /// couldn't be loaded, so its label never names a list that isn't there.
    @State private var shownList = ListChoice(shorts: false, sort: .latest)
    /// The choice that couldn't be loaded.
    @State private var failedList: ListChoice?
    /// A saved copy of the channel is showing while the fresh one loads.
    @State private var isRefreshing = false
    private struct ListChoice: Equatable {
        var shorts: Bool
        var sort: ChannelSort
    }
    private static let shortsSetting = WatchedSetting(PlaybackPreferences.showShortsKey, default: false)
    private var shortsEnabled: Bool { Self.shortsSetting.value }

    var body: some View {
        Group {
            if let page {
                ScrollView {
                    VStack(alignment: .leading, spacing: Self.headGap) {
                        hero(page)
                        VStack(alignment: .leading, spacing: Self.listGap) {
                            listHeader
                            if let failedList { failedListNote(failedList) }
                            Group {
                                if showingShorts {
                                    ShortsGrid(videos: videos) { Task { await loadMore() } }
                                } else {
                                    videoList.environment(\.showsVideoChannel, false)
                                }
                            }
                            .opacity(isSwitching ? 0.4 : 1)
                            .animation(.easeOut(duration: 0.15), value: isSwitching)
                            if videos.isEmpty, !isSwitching, !isRefreshing, failedList == nil {
                                EmptyPage(showingShorts ? "No Shorts" : "No Videos", symbol: "play.square.stack",
                                          showingShorts ? "This channel has no Shorts to show." : "This channel has no videos to show.")
                                    .frame(maxWidth: .infinity, minHeight: 240)
                            }
                            if isLoadingMore { ProgressView().frame(maxWidth: .infinity) }
                            if moreFailed, !isLoadingMore { MoreFailedNote { Task { await loadMore() } } }
                        }
                        .padding(.horizontal, Layout.sidePadding)
                    }
                    .padding(.bottom, Layout.pagePadding)
                }
                .ignoresSafeArea(edges: .top)
                #if os(iOS)
                .refreshable { await refresh() }
                #endif
            } else if let errorMessage {
                let isGone = LostChannelActions.isGone(errorMessage)
                EmptyPage(isGone ? "This Channel Is Gone" : "Couldn't Load Channel", symbol: isGone ? "person.slash" : "exclamationmark.triangle", errorMessage) {
                    LostChannelActions(channelId: channelId, isGone: isGone) { Task { await refresh() } }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationTitle(page?.name ?? fallbackName ?? "Channel")
        .houseLights(.picture(page?.banner ?? page?.avatar))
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
        // The name is in the header, over the banner's foot.
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(removing: .title)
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
            withAnimation(.soft) { page = fresh }
            if listKey == "false|Latest" {
                withAnimation(.soft) { videos = fresh.videos }
                next = fresh.next
            } else {
                // (Another tab or sort can be chosen before it answers: what comes is kept for the one it's of.)
                let key = listKey, shown = shownList
                guard let result = try? await YouTubeEngine.shared.channelTab(channelId, shorts: shown.shorts, sort: shown.sort) else { return sayNotUpdated() }
                loaded["\(shown.shorts)|\(shown.sort.rawValue)"] = (result.videos, result.next)
                guard listKey == key, shownList == shown else { return }
                withAnimation(.soft) { videos = result.videos }
                next = result.next
            }
        } catch {
            if page == nil { errorMessage = error.localizedDescription } else { sayNotUpdated() }
        }
    }

    /// What was here stays, and it's said that it's as it was.
    private func sayNotUpdated() { AppState.front?.announce("Couldn't Update", symbol: "wifi.exclamationmark") }

    #if os(tvOS)
    private static let headGap: CGFloat = 36
    private static let listGap: CGFloat = 40
    private let bannerHeight: CGFloat = 780

    /// Who it is, over its banner, which fades into the page behind the first videos.
    private func hero(_ page: ChannelPage) -> some View {
        VStack(alignment: .leading, spacing: 30) {
            HStack(alignment: .center, spacing: 40) {
                AvatarView(url: page.avatar, name: page.name, size: 184)
                    .overlay { Circle().stroke(.white.opacity(0.2), lineWidth: 6).padding(-3) }
                    .shadow(color: .black.opacity(0.5), radius: 40, y: 20)
                VStack(alignment: .leading, spacing: 10) {
                    Text(page.name).tvFont(78, weight: .bold, like: .title2, most: 1.3).tracking(-2).lineLimit(2).minimumScaleFactor(0.7).accessibilityAddTraits(.isHeader)
                    Text([page.handle, page.subscriberCount, page.videoCount].compactMap { $0 }.joined(separator: " · ")).font(.body).foregroundStyle(.muted).lineLimit(2)
                }
            }
            if let description = page.description, !description.isEmpty {
                DescriptionText(text: RichText.tidied(description), lines: 2).frame(maxWidth: 1060, alignment: .leading)
            }
        }
        .padding(.top, 130)
        .padding(.horizontal, Layout.sidePadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .focusSection()
        .background(alignment: .top) { banner(page) }
    }

    private func banner(_ page: ChannelPage) -> some View {
        Color.clear
            .frame(height: bannerHeight)
            .overlay { if let url = page.banner.flatMap(URL.init(string:)) { RemoteImage(url: url, maxPixels: 2560) { Color.clear }.scaledToFill() } }
            .overlay { LinearGradient(colors: [.black.opacity(0.74), .black.opacity(0)], startPoint: .leading, endPoint: UnitPoint(x: 0.74, y: 0.5)) }
            .clipped()
            .mask { LinearGradient(stops: [.init(color: .black, location: 0.3), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
            .padding(.horizontal, -200)
            .accessibilityHidden(true)
    }

    private var videoList: some View { VideoGrid(videos: videos) { Task { await loadMore() } } }
    #else
    private static let headGap: CGFloat = 22
    private static let listGap: CGFloat = 16
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var isCompact: Bool { sizeClass == .compact }
    #else
    private let isCompact = false
    #endif

    private func hero(_ page: ChannelPage) -> some View { ChannelHead(page: page, isCompact: isCompact) }

    /// The latest one big. Under it, rows on iPhone and a grid elsewhere.
    @ViewBuilder private var videoList: some View {
        if isCompact {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(videos) { video in
                    Group {
                        if video.id == videos.first?.id { VideoCard(video: video, progress: progress[video.id]).padding(.bottom, 6) } else { RelatedRow(video: video, pictureWidth: 152, progress: progress[video.id]) }
                    }
                    .onAppear { if video.id == videos.last?.id { Task { await loadMore() } } }
                }
            }
        } else {
            LeadGrid(items: videos, minimum: 230) { Task { await loadMore() } } card: { video in
                VideoCard(video: video, progress: progress[video.id])
            }
        }
    }
    @Environment(\.watchProgress) private var progress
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
            withAnimation(.soft) {
                page = fresh
                if showingSaved || videos.isEmpty { videos = fresh.videos }
            }
            if showingSaved || next == nil { next = fresh.next }
            loaded["false|Latest"] = (fresh.videos, fresh.next)
            ChannelCache.save(fresh)
            keepPicture(fresh.avatar)
        } catch {
            guard !Task.isCancelled else { return }
            if page == nil { errorMessage = error.localizedDescription } else { sayNotUpdated() }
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

    #if os(tvOS)
    private static let headerGap: CGFloat = 24
    #else
    private static let headerGap: CGFloat = 12
    #endif

    /// "Videos" (or a Videos/Shorts switch when Shorts are on), and how they're sorted.
    private var listHeader: some View {
        HStack(alignment: .center, spacing: Self.headerGap) {
            #if os(tvOS)
            if let page { SubscribeButton(channelId: page.id, name: page.name, avatarURL: page.avatar) }
            #endif
            if shortsEnabled {
                #if os(tvOS)
                ForEach([false, true], id: \.self) { shorts in
                    Button(shorts ? "Shorts" : "Videos") { showingShorts = shorts }
                        .buttonStyle(TVActionButtonStyle(fill: showingShorts == shorts ? .white.opacity(0.34) : nil))
                        .accessibilityAddTraits(showingShorts == shorts ? .isSelected : [])
                }
                #else
                PillTabs([(false, "Videos"), (true, "Shorts")], selection: $showingShorts)
                    .frame(width: 190)
                    .accessibilityLabel("Videos or Shorts")
                #endif
            } else {
                #if !os(tvOS)
                Text("Videos").sectionTitle()
                #endif
            }
            if isRefreshing || isSwitching {
                ProgressView().controlSize(.small).transition(.opacity)
                    .accessibilityLabel("Updating")
            }
            Spacer(minLength: 8)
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
            #if os(tvOS)
            Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }
                .buttonStyle(TVActionButtonStyle(round: true))
                .disabled(isRefreshing)
            #endif
        }
        .reachableRow()
        .onChange(of: sort) { Task { await switchList() } }
        .onChange(of: showingShorts) { Task { await switchList() } }
        .onChange(of: shortsEnabled) { if !shortsEnabled, showingShorts { showingShorts = false } }
        #if os(iOS)
        .feels(.tick, trigger: listKey)
        #endif
    }

    private func failedListNote(_ choice: ListChoice) -> some View {
        HStack(spacing: 12) {
            Label("Couldn't load \(choice.sort.label)\(choice.shorts ? " Shorts" : " videos").", systemImage: "exclamationmark.triangle")
                .font(.callout).foregroundStyle(.muted)
            Button("Try Again") {
                sort = choice.sort
                showingShorts = choice.shorts
            }
            .actionButtonStyle()
        }
        .transition(.opacity)
    }

    /// Shows the chosen tab and sort: from this visit's cache if seen, otherwise loaded (the current list
    /// stays, dimmed, until the new one arrives).
    private func switchList() async {
        moreFailed = false
        let key = listKey, chosen = ListChoice(shorts: showingShorts, sort: sort)
        guard chosen != shownList else { isSwitching = false; return }
        if failedList != nil { withAnimation(.press) { failedList = nil } }
        // Keep what's showing for when we come back to it.
        if let page, loaded["false|Latest"] == nil { loaded["false|Latest"] = (page.videos, page.next) }
        if let cached = loaded[key] {
            withAnimation(.press) { videos = cached.videos }
            next = cached.next
            shownList = chosen
            isSwitching = false
            return
        }
        isSwitching = true
        defer { if listKey == key { isSwitching = false } }
        let result = try? await YouTubeEngine.shared.channelTab(channelId, shorts: chosen.shorts, sort: chosen.sort)
        guard listKey == key else { return }
        guard let result else {
            // Back to the list that's showing, with a word about the other.
            isSwitching = false
            withAnimation(.press) {
                failedList = chosen
                sort = shownList.sort
                showingShorts = shownList.shorts
            }
            return
        }
        loaded[key] = (result.videos, result.next)
        shownList = chosen
        withAnimation(.press) { videos = result.videos }
        next = result.next
    }

    private func loadMore() async {
        // (Not of the old list while another is on its way: what came would be added to that one.)
        guard let token = next, !isLoadingMore, !isSwitching else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }
        next = nil
        moreFailed = false
        let key = listKey
        var asking = token
        // (A page can hold nothing new, and with no card to scroll to, nothing would ask for the one after.)
        for _ in 0..<3 {
            guard let more = try? await YouTubeEngine.shared.channelVideos(continuation: asking) else {
                // Not answered (offline for a moment): there's still more to ask for.
                if listKey == key { next = asking; moreFailed = true }
                return
            }
            guard listKey == key else { return }
            let known = Set(videos.map(\.id)), new = more.videos.filter { !known.contains($0.id) }
            videos += new
            next = more.next
            loaded[key] = (videos, next)
            guard new.isEmpty, let after = more.next else { return }
            asking = after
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
