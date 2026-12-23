import Combine
import SwiftData
import SwiftUI

/// Recap: this year's story up top, then each month, earlier years, and (with more than one profile)
/// how everyone's year compares. Each one opens as a story.
struct RecapHubView: View {
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    @Environment(AppState.self) private var appState
    @State private var availability: [RecapAvailability]?
    @State private var household: [RecapHouseholdEntry] = []
    @State private var presented: RecapPeriod?
    /// On screen (not under a video or another page), and whether the figures changed while it wasn't.
    @State private var isShowing = true
    @State private var isStale = false
    private static let recordingSetting = WatchedSetting(WatchLog.enabledKey, default: true)
    private var recording: Bool { Self.recordingSetting.value }
    /// YouTube is still being asked which of the videos were songs and podcast episodes.
    @State private var learningKinds = false
    #if !os(tvOS)
    /// The year on show (iPhone, iPad and Mac), picked from the menu in the bar; nil is the latest.
    @State private var chosenYear: Int?
    #endif

    private var thisYear: RecapPeriod { .year(of: .now) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Layout.sectionSpacing) {
                if let availability {
                    if availability.isEmpty {
                        empty
                    } else {
                        if learningKinds || RecapWriter.shared.isWriting {
                            gettingReady.transition(.opacity.combined(with: .move(edge: .top)))
                        }
                        sections(availability)
                    }
                    // Arrives with the page, in its place: shown while loading, it slid down across
                    // the tiles as they appeared.
                    footer
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 240)
                }
            }
            .padding(.horizontal, Layout.sidePadding).padding(.vertical, Layout.pagePadding)
            // The "getting ready" note goes smoothly, the page sliding up after it rather than jumping.
            .animation(.smooth(duration: 0.4), value: learningKinds || RecapWriter.shared.isWriting)
        }
        // The figures follow the library by themselves (see the save observer below); pulling down, or
        // the Mac's Refresh, asks for them now.
        #if !os(tvOS)
        .refreshable { await refresh() }
        .reloadsOnRequest { await refresh() }
        #endif
        #if os(macOS)
        .navigationSubtitle("Your watching, looked back on")
        .toolbar {
            let years = availableYears
            if years.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    Picker("Year", selection: Binding(get: { shownYear ?? thisYear.year }, set: { year in
                        withAnimation(.smooth(duration: 0.3)) { chosenYear = year }
                    })) {
                        ForEach(years, id: \.self) { year in Text(String(year)).tag(year) }
                    }
                    .pickerStyle(.menu)
                    .fixedSize()
                    .help("Which year to show")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    .help("Refresh")
            }
        }
        #endif
        .navigationTitle(tvUntitled("Recap"))
        #if os(iOS)
        .toolbar {
            let years = availableYears
            if years.count > 1 {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Year", selection: Binding(get: { shownYear ?? thisYear.year }, set: { chosenYear = $0 })) {
                            ForEach(years, id: \.self) { year in Text(String(year)).tag(year) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(String(shownYear ?? thisYear.year)).monospacedDigit()
                            Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
                        }
                    }
                    .accessibilityLabel("Year")
                    .accessibilityValue(String(shownYear ?? thisYear.year))
                }
            }
        }
        .sensoryFeedback(.selection, trigger: chosenYear)
        #endif
        .task {
            await load()
            // Once per visit (not on the reloads below): this year's captions start being written
            // while you look at the page, so the story has them when it's played.
            if availability?.contains(where: { $0.period == thisYear }) == true {
                RecapWriter.shared.prepare(thisYear, profile: Profiles.currentId)
            }
            await learnKinds()
        }
        // Saves while this page is up (a video finishing in the mini player, iCloud) refresh the figures.
        // Not while another page is over this one (a video playing saves as it goes): once, on return.
        .onReceive(NotificationCenter.libraryChanged.debounce(for: .seconds(2), scheduler: RunLoop.main)) {
            if isShowing { Task { await load() } } else { isStale = true }
        }
        .onPageShowing { showing in
            isShowing = showing
            if showing, isStale { isStale = false; Task { await load() } }
        }
        #if !os(macOS)
        .fullScreenCover(item: $presented) { period in
            RecapStoryView(period: period, owner: RecapOwner(currentProfile))
        }
        #endif
    }

    /// Plays a story: full screen on iPhone, iPad and Apple TV; over the whole window on the Mac (the
    /// window shows it, see `RootView`).
    private func present(_ period: RecapPeriod) {
        #if os(macOS)
        withAnimation(.smooth(duration: 0.35)) { appState.presentedRecap = period }
        #else
        presented = period
        #endif
    }

    private var currentProfile: Profile? {
        let id = Profiles.currentId
        return profiles.profile(id)
    }

    private func load() async {
        let maintenance = await LibraryMaintenance.background()
        let found = await maintenance.recapAvailability(profile: Profiles.currentId)
        let everyone = await maintenance.recapHousehold(for: thisYear)
        guard found != availability || everyone != household else { return }
        withAnimation(.smooth(duration: 0.3)) {
            availability = found
            household = everyone
        }
        #if DEBUG
        if DemoLaunch.value("--demo-recap-card") != nil, presented == nil, appState.presentedRecap == nil,
           found.contains(where: { $0.period == thisYear }) {
            present(thisYear)
        }
        #endif
    }

    /// Pull to refresh, and the Mac's Refresh: the figures now, with anything YouTube hasn't been
    /// asked about yet (which videos were songs, which were podcast episodes) asked first.
    private func refresh() async {
        // The figures at once (so the pull ends); asking YouTube can take half a minute, and the
        // figures are read again if that learned anything.
        await load()
        Task { if await VideoKinds.catchUp() { await load() } }
    }

    /// While the page is up, asks YouTube what the videos in the log are, a batch at a time, so the
    /// story knows the music and the podcasts by the time it's played.
    private func learnKinds() async {
        var learned = false
        for _ in 0..<6 {
            guard !Task.isCancelled, isShowing, await VideoKinds.catchUp() else { break }
            learned = true
            if !learningKinds { withAnimation(.smooth(duration: 0.3)) { learningKinds = true } }
        }
        if learningKinds { withAnimation(.smooth(duration: 0.3)) { learningKinds = false } }
        // Captions once, at the end: written after each batch, Apple Intelligence ran six times over.
        if learned { RecapWriter.shared.prepare(thisYear, profile: Profiles.currentId) }
    }

    // MARK: Sections

    /// "Years" first: each year's full recap, this year's as the big card. Then a heading per year
    /// ("2027", "2026", newest first) with that year's months under it.
    @ViewBuilder private func sections(_ availability: [RecapAvailability]) -> some View {
        #if os(tvOS)
        allSections(availability)
        #else
        phoneSections(availability)
        #endif
    }

    #if !os(tvOS)
    private var availableYears: [Int] {
        Array(Set((availability ?? []).filter(\.period.isYear).map(\.period.year))).sorted(by: >)
    }

    /// The chosen year, or this year when it has anything, or the latest that does.
    private var shownYear: Int? {
        let years = availableYears
        if let chosenYear, years.contains(chosenYear) { return chosenYear }
        return years.contains(thisYear.year) ? thisYear.year : years.first
    }

    /// One year at a time (the menu in the bar picks it), as a big card that plays the year, then its
    /// months: in a row on iPhone and iPad, a grid on the Mac.
    @ViewBuilder private func phoneSections(_ availability: [RecapAvailability]) -> some View {
        let year = shownYear
        if let entry = availability.first(where: { $0.period.isYear && $0.period.year == year }) {
            Button { present(entry.period) } label: { RecapYearCard(entry: entry, isCurrent: entry.period == thisYear) }
                .recapTileStyle()
        }
        let months = availability.filter { !$0.period.isYear && $0.period.year == year }
        if !months.isEmpty {
            section("Month by Month") {
                #if os(macOS)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 240), spacing: 12)], spacing: 12) {
                    ForEach(months) { month in
                        Button { present(month.period) } label: { RecapMonthCard(entry: month) }
                            .recapTileStyle()
                    }
                }
                #else
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 10) {
                        ForEach(months) { month in
                            Button { present(month.period) } label: { RecapMonthCard(entry: month) }
                                .recapTileStyle()
                        }
                    }
                    .padding(.horizontal, Layout.sidePadding)
                }
                .scrollIndicators(.hidden)
                .shelfScrolling()
                .padding(.horizontal, -Layout.sidePadding)
                #endif
            }
        }
        if household.count > 1, year == thisYear.year {
            section("Everyone in \(thisYear.title)") { HouseholdChart(entries: household, profiles: profiles) }
        }
    }
    #endif

    @ViewBuilder private func allSections(_ availability: [RecapAvailability]) -> some View {
        let years = availability.filter(\.period.isYear)
        let featured = years.first { $0.period == thisYear } ?? years.first
        let earlier = years.filter { $0.period != featured?.period }
        let monthsByYear = Dictionary(grouping: availability.filter { !$0.period.isYear }, by: \.period.year)

        if let featured {
            section("Years") {
                Button { present(featured.period) } label: { RecapHero(entry: featured, isCurrent: featured.period == thisYear) }
                    .recapTileStyle()
                if !earlier.isEmpty { tiles(earlier) }
            }
        }
        ForEach(monthsByYear.keys.sorted(by: >), id: \.self) { year in
            section(String(year)) { tiles(monthsByYear[year] ?? []) }
        }
        if household.count > 1 {
            section("Everyone in \(thisYear.title)") { HouseholdChart(entries: household, profiles: profiles) }
        }
    }

    private func tiles(_ entries: [RecapAvailability]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.tileMinimum), spacing: Self.tileSpacing)], spacing: Self.tileSpacing) {
            ForEach(entries) { entry in
                Button { present(entry.period) } label: { RecapTile(entry: entry) }
                    .recapTileStyle()
            }
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).sectionTitle()
            content()
        }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("No Recap Yet", systemImage: "sparkles")
        } description: {
            Text("Your recap fills in as you watch: your top channels and videos, when you watch, and more.")
        }
        .frame(maxWidth: .infinity, minHeight: 320)
    }

    /// Shown while the story is still gaining things: it can be played meanwhile, and says so.
    private var gettingReady: some View {
        HStack(alignment: .top, spacing: 12) {
            ProgressView()
                #if os(macOS)
                .controlSize(.small)
                #endif
            VStack(alignment: .leading, spacing: 3) {
                Text("Still Getting Your Recap Ready").font(.subheadline.weight(.semibold))
                Text(RecapWriter.shared.isWriting && !learningKinds
                     ? "Apple Intelligence is adding its touches. You can play it now, and they appear when they're done."
                     : "Your songs, podcasts and personal touches are still being worked out. You can play it now, and it fills in as they arrive.")
                    .font(.footnote)
                    .foregroundStyle(.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(Self.noticePadding)
        .quietCard()
        .accessibilityElement(children: .combine)
        .transition(.opacity)
    }

    #if os(tvOS)
    private static let noticePadding: CGFloat = 28
    #else
    private static let noticePadding: CGFloat = 14
    #endif

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !recording {
                Label("Record Watch Time is off in Settings › History, so nothing new is being added.", systemImage: "pause.circle")
                    .font(.footnote.weight(.semibold))
            }
            Text("Recaps are made from your watch history.")
                .font(.footnote)
                .foregroundStyle(.muted)
        }
    }

    #if os(tvOS)
    private static let tileMinimum: CGFloat = 300
    private static let tileSpacing: CGFloat = 48
    #else
    private static let tileMinimum: CGFloat = 150
    private static let tileSpacing: CGFloat = 12
    #endif
}

private extension View {
    @ViewBuilder func recapTileStyle() -> some View {
        #if os(tvOS)
        buttonStyle(.tvTile)
        #else
        buttonStyle(.pressable).hoverLift()
        #endif
    }
}

/// The year's big card.
private struct RecapHero: View {
    let entry: RecapAvailability
    let isCurrent: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6 * RecapMetrics.scale) {
            HStack {
                Label("Recap", systemImage: "sparkles").font(RecapMetrics.font(14, .bold)).opacity(0.85)
                Spacer()
                Image(systemName: "play.fill")
                    .font(RecapMetrics.font(16, .bold))
                    .padding(12 * RecapMetrics.scale)
                    .background(.white.opacity(0.2), in: .circle)
            }
            Spacer(minLength: 28 * RecapMetrics.scale)
            Text("Your").font(RecapMetrics.font(26, .bold))
            Text(entry.period.title).font(RecapMetrics.font(72, .black, rounded: true)).lineLimit(1).minimumScaleFactor(0.5)
            Text((isCurrent ? "So far: " : "") + detail)
                .font(RecapMetrics.font(15, .semibold))
                .opacity(0.85)
        }
        .foregroundStyle(.white)
        .padding(22 * RecapMetrics.scale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { RecapBackground(theme: RecapCard.intro.theme, animated: false) }
        .clipShape(.rect(cornerRadius: 28, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Your \(entry.period.title) Recap. \(detail)")
        .accessibilityHint("Plays the story")
    }

    private var detail: String {
        entry.seconds >= 60
            ? "\(RecapFormat.duration(entry.seconds)) watched"
            : RecapFormat.count(entry.videos, "video")
    }
}

/// A month or an earlier year.
private struct RecapTile: View {
    let entry: RecapAvailability

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Spacer(minLength: 34 * RecapMetrics.scale)
            if case .month = entry.period {
                Text(entry.period.shortTitle).font(RecapMetrics.font(19, .heavy)).lineLimit(1).minimumScaleFactor(0.7)
            } else {
                Text(entry.period.title).font(RecapMetrics.font(30, .black, rounded: true))
            }
            Text(entry.seconds >= 60 ? RecapFormat.duration(entry.seconds) : RecapFormat.count(entry.videos, "video"))
                .font(RecapMetrics.font(13, .semibold))
                .opacity(0.85)
        }
        .foregroundStyle(.white)
        .padding(16 * RecapMetrics.scale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.linear, in: .rect(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
        // With its year, which the tile itself no longer repeats under the year's heading.
        .accessibilityLabel("\(entry.period.title), \(entry.seconds >= 60 ? RecapFormat.duration(entry.seconds) : RecapFormat.count(entry.videos, "video"))")
    }

    private var theme: RecapTheme { Self.theme(for: entry.period) }

    /// Each month in its own colour.
    static func theme(for period: RecapPeriod) -> RecapTheme {
        let cards: [RecapCard] = [.time, .topChannel, .channels, .videos, .clock, .rhythm, .finish, .discoveries, .personality, .intro, .koTube, .summary]
        switch period {
        case .month(_, let month): return cards[(month - 1) % cards.count].theme
        case .year(let year): return cards[year % cards.count].theme
        }
    }
}

#if !os(tvOS)
/// The year's card: its time, videos and channels, and Play Your Recap. Tall on iPhone and iPad;
/// across the width on the Mac, the year on the left and the figures on the right.
private struct RecapYearCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let entry: RecapAvailability
    let isCurrent: Bool

    var body: some View {
        #if os(macOS)
        wide
        #else
        tall
        #endif
    }

    #if os(macOS)
    private var wide: some View {
        let time = RecapFormat.headline(entry.seconds)
        return HStack(alignment: .bottom, spacing: 32) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Your Year on KoTube")
                    .font(.footnote.weight(.bold))
                    .textCase(.uppercase)
                    .tracking(1)
                    .opacity(0.85)
                Text(entry.period.title)
                    .font(.system(size: 96, weight: .black, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                if isCurrent {
                    Text("So far this year").font(.headline).opacity(0.85)
                }
                if let top = entry.topChannel {
                    Text("Mostly \(top)")
                        .font(.subheadline.weight(.semibold))
                        .opacity(0.85)
                        .lineLimit(1)
                        .padding(.top, 10)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 12) {
                HStack(spacing: 8) {
                    stat(time.value.formatted(.number.precision(.fractionLength(time.digits))), "\(time.unit) watched")
                    stat(entry.videos.formatted(), entry.videos == 1 ? "video" : "videos")
                    if entry.channels > 0 { stat(entry.channels.formatted(), entry.channels == 1 ? "channel" : "channels") }
                }
                Label("Play Your Recap", systemImage: "play.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 44)
                    .background(.white, in: .capsule)
                    .foregroundStyle(.black)
            }
            .frame(maxWidth: 420)
        }
        .foregroundStyle(.white)
        .padding(28)
        .frame(maxWidth: .infinity, minHeight: 300, alignment: .bottomLeading)
        .background { RecapBackground(theme: RecapCard.intro.theme, animated: false) }
        .clipShape(.rect(cornerRadius: 28, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Your \(entry.period.title) Recap. \(RecapFormat.duration(entry.seconds)) watched, \(RecapFormat.count(entry.videos, "video")).")
        .accessibilityHint("Plays the story")
    }
    #endif

    private var tall: some View {
        let time = RecapFormat.headline(entry.seconds)
        return VStack(alignment: .leading, spacing: 0) {
            Text("Your Year on KoTube")
                .font(.footnote.weight(.bold))
                .textCase(.uppercase)
                .tracking(1)
                .opacity(0.85)
            Text(entry.period.title)
                .font(.system(size: 84, weight: .black, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            if isCurrent {
                Text("So far this year").font(.subheadline.weight(.semibold)).opacity(0.85)
            }
            Spacer(minLength: 32)
            // One under another at the largest text sizes, where three across had no room.
            let figures = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
            figures {
                stat(time.value.formatted(.number.precision(.fractionLength(time.digits))), "\(time.unit) watched")
                stat(entry.videos.formatted(), entry.videos == 1 ? "video" : "videos")
                if entry.channels > 0 { stat(entry.channels.formatted(), entry.channels == 1 ? "channel" : "channels") }
            }
            Label("Play Your Recap", systemImage: "play.fill")
                .font(.headline)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 50)
                .background(.white, in: .capsule)
                .foregroundStyle(.black)
                .padding(.top, 14)
        }
        .foregroundStyle(.white)
        .padding(22)
        .frame(maxWidth: .infinity, minHeight: 380, alignment: .leading)
        .background { RecapBackground(theme: RecapCard.intro.theme, animated: false) }
        .clipShape(.rect(cornerRadius: 28, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Your \(entry.period.title) Recap. \(RecapFormat.duration(entry.seconds)) watched, \(RecapFormat.count(entry.videos, "video")).")
        .accessibilityHint("Plays the story")
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.title3.weight(.heavy)).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(.caption).opacity(0.85).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.white.opacity(0.16), in: .rect(cornerRadius: 14, style: .continuous))
    }
}

/// A month under the year: its time, and the channel it was mostly.
private struct RecapMonthCard: View {
    /// The card grows with its words.
    @ScaledMetric(relativeTo: .title3) private var textScale: CGFloat = 1
    let entry: RecapAvailability

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(entry.period.shortTitle).font(.subheadline.weight(.bold))
            Spacer(minLength: 12)
            Text(entry.seconds >= 60 ? RecapFormat.duration(entry.seconds) : RecapFormat.count(entry.videos, "video"))
                .font(.title3.weight(.heavy))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let top = entry.topChannel {
                // One line, so every card's figures sit at the same height.
                Text("Mostly \(top)").font(.caption).opacity(0.85).lineLimit(1)
            }
        }
        .foregroundStyle(.white)
        .padding(14)
        #if os(macOS)
        .frame(maxWidth: .infinity, minHeight: 150, maxHeight: 150, alignment: .leading)
        #else
        .frame(width: min(156 * max(1, textScale), 300), height: min(168 * max(1, textScale), 320), alignment: .leading)
        #endif
        .background(RecapTile.theme(for: entry.period).linear, in: .rect(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityHint("Plays the month's story")
    }
}
#endif

/// Each profile's time this year, side by side.
private struct HouseholdChart: View {
    let entries: [RecapHouseholdEntry]
    let profiles: [Profile]

    var body: some View {
        let most = max(entries.first?.seconds ?? 1, 1)
        VStack(spacing: 14) {
            ForEach(entries) { entry in
                let profile = profiles.profile(entry.profileId)
                HStack(spacing: 12) {
                    ProfileAvatar(profile: profile, size: 36 * RecapMetrics.scale)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(profile?.name ?? Profiles.mainDefaultName).font(.headline)
                            Spacer()
                            Text(RecapFormat.duration(entry.seconds)).font(.subheadline.weight(.semibold)).foregroundStyle(.muted)
                        }
                        GeometryReader { geometry in
                            Capsule()
                                .fill((profile?.color ?? Profiles.color(0)).gradient)
                                .frame(width: max(6, geometry.size.width * entry.seconds / most))
                        }
                        .frame(height: 8)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Library's way in: a wide card above Watch Later and the rest.
struct RecapBanner: View {
    /// Sized like the Library tiles around it (Apple TV's are read from across the room).
    #if os(tvOS)
    fileprivate static let scale: CGFloat = 2.1
    #else
    fileprivate static let scale: CGFloat = RecapMetrics.scale
    #endif
    /// With the text size, as the tiles below it.
    @ScaledMetric(relativeTo: .headline) private var textScale: CGFloat = 1
    @Environment(\.dynamicTypeSize) private var typeSize

    private func font(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size * Self.scale * textScale, weight: weight)
    }

    var body: some View {
        HStack(spacing: 14 * RecapMetrics.scale) {
            Image(systemName: "sparkles")
                .font(.system(size: 26 * Self.scale * min(textScale, 1.4), weight: .semibold))
                .symbolEffect(.pulse, options: .repeat(2))
            VStack(alignment: .leading, spacing: 2) {
                Text("Your \(RecapPeriod.year(of: .now).title) Recap").font(font(17, .bold))
                Text("Top channels, favourite videos, your viewing personality and more")
                    .font(font(13))
                    .opacity(0.8)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward").font(.system(size: 14 * Self.scale, weight: .semibold)).opacity(0.7)
        }
        .foregroundStyle(.white)
        .padding(16 * RecapBanner.scale)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { RecapBackground(theme: RecapCard.intro.theme, animated: false) }
        .clipShape(.rect(cornerRadius: 24, style: .continuous))
    }
}
