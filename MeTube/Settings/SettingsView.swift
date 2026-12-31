import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Mac: the Settings window (⌘,). iPhone and Apple TV: the Settings tab.
struct SettingsView: View {
    @AppStorage(PlaybackPreferences.qualityKey) private var quality = VideoQuality.auto.rawValue
    @AppStorage(PlaybackPreferences.speedKey) private var speed = 1.0
    @AppStorage(PlaybackPreferences.sponsorBlockKey) private var sponsorBlock = true
    @AppStorage(PlaybackPreferences.backgroundKey) private var backgroundPlayback = true
    @AppStorage(PlaybackPreferences.miniPlayerKey) private var keepsPlaying = true
    @AppStorage(PlaybackPreferences.showShortsKey) private var showShorts = false
    @AppStorage(PlaybackPreferences.appearanceKey) private var appearance = AppAppearance.system.rawValue
    @AppStorage(HeroPicture.stillKey) private var continueStill = false
    @AppStorage(PlaybackPreferences.showDislikesKey) private var showDislikes = true
    @AppStorage(PlaybackPreferences.deArrowKey) private var deArrow = false
    @AppStorage(AppleMusic.enabledKey) private var appleMusic = true
    @Query(filter: ChannelSettings.inProfile) private var channelSettings: [ChannelSettings]
    @State private var confirmResetSpeeds = false
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState
    #if !os(tvOS)
    @State private var picking = false
    @State private var pickKind = PickKind.takeout
    @State private var exporting = false
    @State private var backups: [URL] = []
    @State private var backup: LibraryBackupDocument?
    #endif
    @State private var confirmClearSearches = false
    @State private var confirmResetRecap = false
    /// Just reset: the row says so for a few seconds.
    @State private var recapWasReset = false
    @AppStorage(WatchLog.enabledKey) private var recordsWatchTime = true
    @AppStorage(RecapSoundtrack.enabledKey) private var recapSoundtrack = true

    var body: some View {
        #if os(iOS)
        phoneHome
        #elseif os(macOS)
        macTabs
        #else
        // Apple TV: whose settings on the left, and one form.
        HStack(spacing: 60) {
            TVSettingsProfile()
        Form {
            ProfilesSection()
            playbackSection
            contentSection
            sponsorSection
            historySection
            CloudSettingsSection()
            EngineSection()
        }
        .formStyle(.grouped)
        .clearOfPageName()
        .scrollClipDisabled()
        }
        .houseLights()
        .navigationTitle("Settings")
        .toolbar(.hidden, for: .navigationBar)  // the sidebar's pill already says where you are
        #endif
    }

    #if os(macOS)
    /// The tab the Settings window was last left on.
    @AppStorage("settings.tab") private var macTab = "general"

    private static let macPages: [(id: String, name: String, symbol: String)] = [
        ("general", "General", "slider.horizontal.3"), ("playback", "Playback", "play.rectangle"), ("library", "Library", "books.vertical"),
        ("notifications", "Notifications", "bell"), ("intelligence", "Intelligence", "apple.intelligence"), ("advanced", "Advanced", "cpu"),
    ]

    /// The Mac's Settings window: a page for each part, its settings side by side, so nearly all of them are seen at once.
    private var macTabs: some View {
        VStack(spacing: 0) {
            SettingsTabs(pages: Self.macPages, page: $macTab).padding(.top, 6).padding(.bottom, 10)
            Group {
                switch macTab {
                case "playback":
                    macPage {
                        playbackSection
                        miniPlayerSection
                        DataSaverSection()
                    } beside: { sponsorSection }
                case "library":
                    macPage {
                        CloudSettingsSection()
                        historySection
                    } beside: {
                        importSection
                        DownloadsSettingsSection()
                    }
                case "notifications": macForm { NotificationsSection() }.frame(width: 560)
                case "intelligence": macForm { AppleIntelligenceSection() }.frame(width: 560)
                case "advanced":
                    macPage { EngineSection() } beside: { shortcutsSection }
                default:
                    macPage {
                        ProfilesSection(showsEditButtons: true, isTitled: true)
                        appearanceSection
                    } beside: { contentSection }
                }
            }
            .id(macTab)
            .transition(.opacity)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(width: 940, height: 640)
        .houseLights()
    }

    private func macPage(@ViewBuilder _ content: () -> some View, @ViewBuilder beside: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 0) {
            macForm(content)
            macForm(beside)
        }
        .padding(.horizontal, 14)
    }

    private func macForm(@ViewBuilder _ content: () -> some View) -> some View {
        Form { content() }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
    }
    #endif

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// The page showing beside the list (iPad).
    @State private var shownPage = Page.playback

    enum Page: String, CaseIterable, Identifiable {
        case profiles = "Profiles", playback = "Playback", home = "Home and Appearance", notifications = "Notifications", intelligence = "Apple Intelligence"
        case sponsors = "Skip Sponsors", history = "History and Recap", cloud = "iCloud", backup = "Import and Backup", engine = "YouTube Engine"
        var id: String { rawValue }

        static let first: [Page] = [.profiles, .playback, .home, .notifications, .intelligence]
        static let second: [Page] = [.sponsors, .history, .cloud, .backup, .engine]

        var symbol: String {
            switch self {
            case .profiles: "person.2.fill"
            case .playback: "play.fill"
            case .home: "circle.lefthalf.filled"
            case .notifications: "bell.badge.fill"
            case .intelligence: "apple.intelligence"
            case .sponsors: "forward.end.fill"
            case .history: "clock.arrow.circlepath"
            case .cloud: "icloud.fill"
            case .backup: "square.and.arrow.down.fill"
            case .engine: "gearshape.2.fill"
            }
        }

        var fill: AnyShapeStyle {
            switch self {
            case .profiles: AnyShapeStyle(Color.green)
            case .playback: AnyShapeStyle(Color.red)
            case .home: AnyShapeStyle(Color.orange)
            case .notifications: AnyShapeStyle(Color.pink)
            case .intelligence: AnyShapeStyle(LinearGradient(colors: [.orange, .pink, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
            case .sponsors: AnyShapeStyle(Color.indigo)
            case .history: AnyShapeStyle(Color.cyan)
            case .cloud: AnyShapeStyle(Color.blue)
            case .backup: AnyShapeStyle(Color.brown)
            case .engine: AnyShapeStyle(Color.gray)
            }
        }
    }

    private func value(of page: Page) -> String? {
        switch page {
        case .sponsors: sponsorBlock ? "On" : "Off"
        case .cloud: CloudSettingsSection.shortState
        default: nil
        }
    }

    @ViewBuilder private func content(of page: Page) -> some View {
        switch page {
        case .profiles: ProfilesSection(showsEditButtons: true)
        case .playback:
            playbackSection
            miniPlayerSection
            DataSaverSection()
            DownloadsSettingsSection()
        case .home:
            appearanceSection
            contentSection
        case .notifications: NotificationsSection()
        case .intelligence: AppleIntelligenceSection()
        case .sponsors: sponsorSection
        case .history: historySection
        case .cloud: CloudSettingsSection()
        case .backup: importSection
        case .engine: EngineSection()
        }
    }

    @ViewBuilder private var phoneHome: some View {
        if sizeClass == .compact { phoneList } else { padHome }
    }

    /// iPhone: profiles across the top, then a row for each part of Settings, each opening a page of its own.
    private var phoneList: some View {
        List {
            Section {
                ProfileStrip()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            Section { ForEach(Page.first) { settingsLink($0) } }.listRowBackground(Self.rows)
            Section { ForEach(Page.second) { settingsLink($0) } } footer: { version }.listRowBackground(Self.rows)
        }
        .scrollContentBackground(.hidden)
        .houseLights()
        .navigationTitle("Settings")
    }

    /// iPad: the parts at the side, and the one chosen beside them.
    private var padHome: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Settings").font(.largeTitle.weight(.bold)).tracking(-0.8).padding(.leading, 12).accessibilityAddTraits(.isHeader)
                    ProfileStrip().padding(.vertical, 6)
                    ForEach(Page.allCases) { page in
                        Button { withAnimation(.press) { shownPage = page } } label: {
                            HStack(spacing: 13) {
                                icon(page)
                                Text(page.rawValue).font(.body.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
                                if let value = value(of: page) { Text(value).font(.subheadline).foregroundStyle(.muted) }
                            }
                            .padding(.horizontal, 12)
                            .frame(minHeight: 50)
                            .background(.primary.opacity(shownPage == page ? 0.12 : 0), in: .rect(cornerRadius: Corner.card, style: .continuous))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(shownPage == page ? .isSelected : [])
                    }
                    version.padding(.leading, 12)
                }
                .padding(.vertical, 20).padding(.leading, 24)
            }
            .scrollIndicators(.hidden)
            .frame(width: 344)
            VStack(alignment: .leading, spacing: 0) {
                Text(shownPage.rawValue).font(.title2.weight(.bold)).tracking(-0.4).padding(.leading, 20).padding(.top, 26).accessibilityAddTraits(.isHeader)
                Form { content(of: shownPage).listRowBackground(Self.rows) }
                    .environment(\.settingsPageTitle, shownPage.rawValue)
                    .scrollContentBackground(.hidden)
                    .contentMargins(.top, 14, for: .scrollContent)
            }
            .id(shownPage)
            .transition(.opacity)
        }
        .houseLights()
        .namesItself()
        .navigationTitle("Settings")
        .feels(.tick, trigger: shownPage)
    }

    private static let rows = Color.primary.opacity(0.07)

    private var version: some View {
        Text("KoTube \(WhatsNew.current)").font(.footnote).foregroundStyle(.muted)
            .frame(maxWidth: sizeClass == .compact ? .infinity : nil)
            .padding(.top, 8)
    }

    private func icon(_ page: Page) -> some View {
        Image(systemName: page.symbol)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 32, height: 32)
            .background(page.fill, in: .rect(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
    }

    private func settingsLink(_ page: Page) -> some View {
        NavigationLink {
            Form { content(of: page).listRowBackground(Self.rows) }
                .environment(\.settingsPageTitle, page.rawValue)
                .scrollContentBackground(.hidden)
                .houseLights()
                .navigationTitle(page.rawValue)
                .navigationBarTitleDisplayMode(.inline)
        } label: {
            LabeledContent {
                if let value = value(of: page) { Text(value) }
            } label: {
                Label { Text(page.rawValue) } icon: { icon(page) }
            }
        }
    }
    #endif

    #if !os(tvOS)
    /// Light, dark or the system's.
    @ViewBuilder private var appearanceSection: some View {
        #if os(macOS)
        // A labelled row like the others, its choices on the right.
        Section {
            LabeledContent("Appearance") {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
        #else
        Section("Appearance") {
            Picker("Appearance", selection: $appearance) {
                ForEach(AppAppearance.allCases) { Text($0.label).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        #endif
    }

    #endif

    /// Quality, speed, and speeds kept per channel.
    @ViewBuilder private var playbackSection: some View {
        Section {
            // A height picked in the player shows as the choice it matches here.
            ChoiceSetting("Quality", value: VideoQuality(nearest: quality).label, selection: Binding(get: { VideoQuality(nearest: quality) }, set: { quality = $0.rawValue })) {
                ForEach(VideoQuality.allCases) { Text($0.label).tag($0) }
            }
            ChoiceSetting("Default Speed", value: formatSpeed(speed), selection: $speed) {
                ForEach(PlaybackPreferences.speeds, id: \.self) { Text(formatSpeed($0)).tag($0) }
            }
            LabeledContent("Channel Speeds") {
                HStack {
                    // (The same records keep each channel's bell: only those with a speed of their own count.)
                    let count = Set(channelSettings.filter { $0.speed != 1 }.map(\.channelId)).count
                    Text(count == 0 ? "None" : "\(count) channel\(count == 1 ? "" : "s")")
                        .foregroundStyle(.muted)
                    if count > 0 {
                        Button("Reset") { confirmResetSpeeds = true }
                            .confirmationDialog("Reset channel speeds?", isPresented: $confirmResetSpeeds.clearOfVideo(), titleVisibility: .visible) {
                                Button("Reset Speeds", role: .destructive) { withAnimation(.soft) { context.resetChannelSpeeds() } }
                            } message: {
                                Text("Every channel plays at your default speed again, on all your devices. Notifications stay as they are.")
                            }
                    }
                }
            }
        } header: {
            SettingsHeading("Playback")
        } footer: {
            Text("A quality picked while watching stays for the next videos. Pick Auto to let each video choose.")
        }
    }

    #if !os(tvOS)
    /// What leaving a video does, and playing in the background.
    @ViewBuilder private var miniPlayerSection: some View {
        Section {
            Picker("When Leaving a Video", selection: $keepsPlaying) {
                Text("Mini Player").tag(true)
                Text("Pause").tag(false)
            }
            #if os(iOS)
            Toggle("Background Playback", isOn: $backgroundPlayback)
                .tint(.metubeRed)
                .onChange(of: backgroundPlayback) { NowPlaying.shared.applyBackgroundPolicy() }
            #endif
        } header: {
            Text("Mini Player")
        }
    }

    #endif

    /// One of Home's rows, on or off.
    private func homeRowToggle(_ title: LocalizedStringKey, _ row: ReferenceWritableKeyPath<HomeRows, Bool>) -> some View {
        Toggle(title, isOn: Binding(get: { HomeRows.shared[keyPath: row] },
                                    set: { on in withAnimation(.soft) { HomeRows.shared[keyPath: row] = on } }))
            #if !os(tvOS)
            .tint(.metubeRed)
            #endif
    }

    /// Home's own rows, then Shorts, Apple Music, titles and counts.
    @ViewBuilder private var contentSection: some View {
        Section {
            homeRowToggle("Top Picks for You", \.topPicks)
            homeRowToggle("Continue Watching", \.continueWatching)
            if HomeRows.shared.continueWatching {
                ChoiceSetting("Continue Watching Shows", value: continueStill ? "Where You Left Off" : "Thumbnail", selection: $continueStill) {
                    Text("Thumbnail").tag(false)
                    Text("Where You Left Off").tag(true)
                }
            }
            #if !os(tvOS)
            homeRowToggle("Continue Listening", \.continueListening)
            #endif
        } header: {
            Text("Home")
        }
        Section {
            Toggle("Show Shorts", isOn: $showShorts)
                #if !os(tvOS)
                .tint(.metubeRed)
                #endif
                .onChange(of: showShorts) {
                    YouTubeEngine.shared.applyShortsPreference()
                    SearchCache.clear()
                    appState.requestFeedRefresh()
                }
            #if !os(tvOS)
            Toggle("Found on Apple Music", isOn: $appleMusic).tint(.metubeRed)
            #endif
            Toggle("Better Titles and Thumbnails", isOn: $deArrow)
                #if !os(tvOS)
                .tint(.metubeRed)
                #endif
            Toggle(isOn: $showDislikes) {
                Text("Show Like and Dislike Counts")
                Text("From Return YouTube Dislike, which is sent the ID of each video you open.")
            }
                #if !os(tvOS)
                .tint(.metubeRed)
                #endif
        } header: {
            Text("Content")
        }
    }

    /// SponsorBlock: whether to skip, and which kinds of segment.
    @ViewBuilder private var sponsorSection: some View {
        Section {
            Toggle("Skip Segments", isOn: $sponsorBlock)
            ForEach(SponsorCategory.allCases) { category in
                CategoryToggle(category: category).disabled(!sponsorBlock)
            }
        } header: {
            Text("SponsorBlock")
        }
    }

    /// Watch time, Recap and search history.
    @ViewBuilder private var historySection: some View {
        Section {
            Toggle("Record Watch Time", isOn: $recordsWatchTime)
            Toggle("Recap Soundtrack", isOn: $recapSoundtrack)
            #if !os(tvOS)
            // Only where it can be written again: Apple Intelligence does the writing.
            if AppleIntelligence.isReady || recapWasReset {
            Button(recapWasReset ? "Recap Reset" : "Reset Recap…", systemImage: recapWasReset ? "checkmark.circle.fill" : "arrow.counterclockwise") {
                confirmResetRecap = true
            }
                .contentTransition(.symbolEffect(.replace))
                .disabled(recapWasReset)
                .feels(.done, trigger: recapWasReset) { _, now in now }
                .confirmationDialog("Reset your Recap?", isPresented: $confirmResetRecap.clearOfVideo(), titleVisibility: .visible) {
                    Button("Reset Recap") {
                        Task {
                            await RecapWriter.shared.reset(profile: Profiles.currentId)
                            withAnimation(.soft) { recapWasReset = true }
                            try? await Task.sleep(for: .seconds(4))
                            withAnimation(.soft) { recapWasReset = false }
                        }
                    }
                } message: {
                    Text("Its titles and personal touches are written again from your watch history. Nothing you watched is removed.")
                }
            }
            #endif
            Button("Clear Search History", systemImage: "magnifyingglass", role: ButtonRole.destructiveRow) {
                confirmClearSearches = true
            }
            .disabled(RecentSearches.shared.items.isEmpty)
            .confirmationDialog("Clear search history?", isPresented: $confirmClearSearches.clearOfVideo(), titleVisibility: .visible) {
                Button("Clear Search History", role: .destructive) { RecentSearches.shared.clear() }
            } message: {
                Text("Your recent searches are removed from this device.")
            }
        } header: {
            Text("History")
        }
    }

    #if !os(tvOS)
    /// The daily backups kept on this device (see `LibraryGuard`): one restored is merged into the library.
    @ViewBuilder private var automaticBackups: some View {
        Group {
        if !backups.isEmpty {
            Menu {
                ForEach(backups, id: \.self) { backup in
                    Button(LibraryGuard.date(of: backup)?.formatted(date: .abbreviated, time: .shortened) ?? backup.lastPathComponent) {
                        restoreAutomatic(backup)
                    }
                }
            } label: {
                Label("Restore Automatic Backup", systemImage: "clock.badge.checkmark")
            }
            .disabled(appState.libraryWork != nil)
        }
        }
        // (Read from disk when the page appears, not on every redraw.)
        .task { backups = LibraryGuard.backups() }
    }

    private func restoreAutomatic(_ backup: URL) {
        Task {
            do {
                let data = try await Task.detached { try LibraryGuard.contents(of: backup) }.value
                let file = URL.temporaryDirectory.appending(path: "KoTube Automatic Backup.json")
                try data.write(to: file, options: .atomic)
                appState.restoreBackup(from: file, applyingSettings: false, deletingAfter: true)
            } catch {
                appState.alert = AppState.AlertMessage(title: "Couldn't Restore", message: error.localizedDescription)
            }
        }
    }

    /// Importing, backing up and restoring the library.
    @ViewBuilder private var importSection: some View {
        Section {
            Button("Import from YouTube…", systemImage: "square.and.arrow.down") { pick(.takeout) }
                .disabled(appState.libraryWork != nil)
            #if os(macOS)
            Button("Import from FreeTube…", systemImage: "tray.and.arrow.down") { appState.importFromFreeTube(into: context) }
                .disabled(appState.libraryWork != nil)
            #endif
            Button("Back Up Library…", systemImage: "externaldrive") { Task { await backUp() } }
                .disabled(appState.libraryWork != nil)
                .fileExporter(isPresented: $exporting.clearOfVideo(), document: backup, contentType: .json,
                              defaultFilename: LibraryBackup.fileName) { result in
                    if case .failure(let error) = result { appState.reportExportFailure(error) }
                    backup = nil
                }
            Button("Restore from Backup…", systemImage: "clock.arrow.circlepath") { pick(.backup) }
                .disabled(appState.libraryWork != nil)
                .fileImporter(isPresented: $picking.clearOfVideo(), allowedContentTypes: pickKind.types) { result in
                    guard case .success(let url) = result else { return }
                    switch pickKind {
                    case .takeout: appState.importFromTakeout(at: url, into: context)
                    case .backup: appState.restoreBackup(from: url)
                    }
                }
            automaticBackups
            if let work = appState.libraryWork {
                if let fraction = appState.libraryProgress {
                    ProgressView(value: fraction) { Text(work).foregroundStyle(.muted) }
                } else {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text(work).foregroundStyle(.muted)
                    }
                }
            } else if let titles = appState.titlesWork {
                ProgressView(value: Double(titles.done), total: Double(max(titles.total, 1))) {
                    Text("Fetching video titles: \(titles.done.formatted()) of \(titles.total.formatted())").foregroundStyle(.muted)
                }
            }
        } header: {
            SettingsHeading("Import and Backup")
        } footer: {
            Text(Self.takeoutHint)
        }
    }

    #endif

    #if os(macOS)
    /// The main player keys.
    @ViewBuilder private var shortcutsSection: some View {
        Section {
            shortcut("Play or Pause", "Space", "K")
            shortcut("Back or Forward 10 Seconds", "J", "L")
            shortcut("Back or Forward 5 Seconds", "←", "→")
            shortcut("Slower or Faster", "<", ">")
            shortcut("Previous or Next Chapter", "[", "]")
            shortcut("Mute", "M")
            shortcut("Captions", "C")
            shortcut("Loop", "R")
            shortcut("Theatre", "T")
            shortcut("Full Screen", "F")
            shortcut("Picture in Picture", "I")
            shortcut("All Shortcuts", "?")
        } header: {
            Text("Keyboard Shortcuts")
        } footer: {
            Text("While a video is playing.")
        }
    }

    #endif

    #if !os(tvOS)
    /// What the file picker is choosing.
    private enum PickKind {
        case takeout, backup

        var types: [UTType] {
            switch self {
            #if os(macOS)
            case .takeout: [.folder, .zip]
            #else
            case .takeout: [.folder]
            #endif
            case .backup: [.json]
            }
        }
    }

    #if os(macOS)
    private static let takeoutHint = "Choose the .zip or the unzipped folder from takeout.google.com."
    #else
    private static let takeoutHint = "Choose the unzipped folder from takeout.google.com."
    #endif

    private func pick(_ kind: PickKind) {
        pickKind = kind
        picking = true
    }

    private func backUp() async {
        guard let made = await appState.makeBackup() else { return }
        backup = made
        exporting = true
    }
    #endif

    /// A shortcut and its keys, each as a key cap (as under the player).
    private func shortcut(_ title: String, _ keys: String...) -> some View {
        LabeledContent(title) {
            HStack(spacing: 4) {
                ForEach(keys, id: \.self) { key in
                    Text(key)
                        .font(.system(size: 11.5, weight: .semibold))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(.primary.opacity(0.1), in: .rect(cornerRadius: Corner.small, style: .continuous))
                        .foregroundStyle(.primary.opacity(0.85))
                }
            }
            .accessibilityElement(children: .combine)
        }
    }
}

private struct CategoryToggle: View {
    let category: SponsorCategory
    @AppStorage private var isOn: Bool

    init(category: SponsorCategory) {
        self.category = category
        _isOn = AppStorage(wrappedValue: category.skipsByDefault, category.settingsKey)
    }

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(category.label)
            #if !os(tvOS)
            Text(category.detail)
            #endif
        }
    }
}

#if !os(tvOS)
/// The one switch for every Apple Intelligence feature, with why it's unavailable when it is.
private struct AppleIntelligenceSection: View {
    @AppStorage(AppleIntelligence.enabledKey) private var enabled = true
    @Environment(\.scenePhase) private var scenePhase
    @State private var status = AppleIntelligence.status

    /// What it gives you, said under the switch.
    private static let uses = "Better picks from what videos are about, Pick for Me by mood, and searching your library in your own words. It also writes your Recap and names your mixes."

    var body: some View {
        Section {
            Toggle(isOn: $enabled) {
                Label("Use Apple Intelligence", systemImage: "apple.intelligence")
            }
            .disabled(status != .ready)
        } header: {
            SettingsHeading("Apple Intelligence")
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                // Why it can't be used here, when it can't.
                if status != .ready { Text(AppleIntelligence.statusDescription) }
                Text(Self.uses)
            }
        }
        // (Turned on in the system's settings and come back, or just downloaded.)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            while !Task.isCancelled {
                status = AppleIntelligence.freshStatus()
                guard status != .ready else { return }
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .onChange(of: enabled) { _, isOn in if !isOn { GetToKnow.shared.stop() } }
        PersonalisationSection()
    }
}
#endif

/// Which youtubei.js is running, when it was last checked, and a manual check.
private struct EngineSection: View {
    @State private var updater = EngineUpdater.shared
    @State private var dns = EncryptedDNS.shared

    var body: some View {
        Section {
            LabeledContent("youtubei.js") {
                Text(updater.running.map { "\($0.version) · \($0.isBuiltIn ? "built in" : $0.isPack ? "from Apple" : "downloaded")" } ?? "Loading…")
                    .monospacedDigit()
            }
            LabeledContent("Last Checked") {
                Text(updater.lastChecked.map { relativeDate($0) } ?? "Never")
            }
            if let message = updater.message {
                Text(message).foregroundStyle(.muted)
            }
            HStack {
                Button(updater.isChecking ? "Checking…" : "Check for Update") {
                    Task { await updater.checkEverything() }
                }
                .settingsButton()
                .disabled(updater.isChecking)
                if updater.isChecking { ProgressView().controlSize(.small) }
                if let running = updater.running, !running.isBuiltIn, !running.isPack {
                    Spacer()
                    Button("Use Built-In Version") { updater.useBuiltIn() }
                        .settingsButton()
                }
            }
        } header: {
            SettingsHeading("YouTube Engine")
        }
        .task { await updater.refreshRunning() }
        Section {
            ChoiceSetting("Encrypted DNS", value: dns.provider.label, selection: Binding(get: { dns.provider }, set: { dns.provider = $0 })) {
                ForEach(EncryptedDNS.Provider.allCases) { Text($0.label).tag($0) }
            }
            // Animated on its own: on the whole section, the animation also caught the picker's page
            // on Apple TV, which opened blank, and Back then left the app.
            Group {
            switch dns.status {
            case .off:
                EmptyView()
            case .checking:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking it works on this network…").foregroundStyle(.muted)
                }
            case .on:
                Label("Lookups are going to \(dns.provider.label)", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .byDevice:
                Label("Encrypted by this device’s own DNS, which comes first", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            case .unavailable:
                Label("\(dns.provider.label) isn't answering on this network. Its own lookups are used for now.",
                      systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Button("Try Again") { dns.start() }
                    .settingsButton()
            }
            }
            .animation(.soft, value: dns.status)
        } footer: {
            Text("Looks up servers' addresses over an encrypted connection, so the network you're on can't see which ones KoTube contacts. Video streams are fetched by the system's player, which uses the network's own lookups.")
        }
    }
}

#if !os(tvOS)
/// Settings › Data Saver.
private struct DataSaverSection: View {
    @AppStorage(DataSaver.key) private var saves = false
    @AppStorage(DataSaver.fullScreenKey) private var fullScreenHeight = 720
    @AppStorage(DataSaver.pageKey) private var pageHeight = 480
    @AppStorage(DataSaver.commentsKey) private var holdsComments = true
    @AppStorage(DataSaver.picturesKey) private var smallPictures = true

    var body: some View {
        Section {
            Toggle("Data Saver", isOn: $saves)
                .tint(.metubeRed)
                .onChange(of: saves) { DataSaver.refresh() }
            // What it does: shown while it's on.
            if saves {
                ChoiceSetting("Highest in Full Screen", value: "\(fullScreenHeight)p", selection: $fullScreenHeight) {
                    ForEach(DataSaver.heights, id: \.self) { Text("\($0)p").tag($0) }
                }
                ChoiceSetting("Highest Elsewhere", value: "\(pageHeight)p", selection: $pageHeight) {
                    ForEach(DataSaver.heights, id: \.self) { Text("\($0)p").tag($0) }
                }
                Toggle("Load Comments When Opened", isOn: $holdsComments).tint(.metubeRed)
                Toggle("Smaller Thumbnails", isOn: $smallPictures).tint(.metubeRed)
            }
            #if os(iOS)
            LabeledContent("Mobile Data This Month", value: DataUsage.mobileThisMonth > 0 ? formatBytes(DataUsage.mobileThisMonth) : "None")
            #endif
        } header: {
            Text("Data")
        } footer: {
            #if os(iOS)
            Text(saves ? "Works on mobile data, a hotspot or in Low Data Mode. Elsewhere means the video page and Picture in Picture. A quality you pick while watching comes first."
                       : "Uses less data on mobile data, a hotspot or in Low Data Mode.")
            #else
            Text(saves ? "Works on a hotspot or in Low Data Mode. Elsewhere means the video page and Picture in Picture. A quality you pick while watching comes first."
                       : "Uses less data on a hotspot or in Low Data Mode.")
            #endif
        }
        .animation(.soft, value: saves)
        // A new highest takes effect on what's playing at once.
        .onChange(of: fullScreenHeight) { DataSaver.changedSettings() }
        .onChange(of: pageHeight) { DataSaver.changedSettings() }
    }
}
#endif

#if !os(tvOS)
/// Settings › Downloads: auto-tidy, space used, delete all.
private struct DownloadsSettingsSection: View {
    private let downloads = DownloadManager.shared
    @State private var confirmDeleteAll = false
    @AppStorage(DownloadShrinker.enabledKey) private var shrinks = true

    var body: some View {
        Section {
            Toggle("Optimise Downloads", isOn: $shrinks)
                .tint(.metubeRed)
                .onChange(of: shrinks) { _, on in if on { DownloadShrinker.shared.start() } else { DownloadShrinker.shared.stop() } }
            Toggle("Remove Watched Downloads", isOn: Binding(get: { downloads.autoTidy }, set: { downloads.autoTidy = $0 }))
                .tint(.metubeRed)
            LabeledContent("Space Used", value: downloads.totalBytes > 0 ? formatBytes(downloads.totalBytes) : "None")
            if downloads.savedBytes > 0 { LabeledContent("Space Saved", value: formatBytes(downloads.savedBytes)) }
            Button("Delete All Downloads…", role: .destructive) { confirmDeleteAll = true }
                .disabled(downloads.items.isEmpty)
                .confirmationDialog("Delete all downloads?", isPresented: $confirmDeleteAll.clearOfVideo(), titleVisibility: .visible) {
                    Button("Delete \(formatBytes(downloads.totalBytes))", role: .destructive) { downloads.remove(all: downloads.items.map(\.id)) }
                } message: {
                    Text("They're removed from this device only.")
                }
        } header: {
            Text("Downloads")
        } footer: {
            Text("Finished downloads are made smaller at the same quality while charging.")
        }
    }
}
#endif

#if !os(tvOS)
/// New-video notifications: every subscription, or only the channels whose bell is on.
private struct NotificationsSection: View {
    @AppStorage private var allChannels: Bool
    @Query private var belled: [ChannelSettings]
    @State private var deniedAlert = false

    init() {
        _allChannels = AppStorage(wrappedValue: false, UploadNotifier.allChannelsKeyForProfile)
        let profile = Profiles.currentId
        _belled = Query(filter: #Predicate<ChannelSettings> { $0.notifies && $0.profileId == profile })
    }

    @AppStorage(UploadNotifier.thisDeviceKey) private var onThisDevice = true

    private static var deviceName: String {
        #if os(macOS)
        "This Mac"
        #else
        UIDevice.current.userInterfaceIdiom == .pad ? "This iPad" : "This iPhone"
        #endif
    }

    var body: some View {
        Section {
            Toggle("Notify on \(Self.deviceName)", isOn: $onThisDevice)
        } footer: {
            Text("The channels you choose are the same on all your devices. Turn this off on the ones that should stay quiet.")
        }
        Section {
            Toggle("All Subscriptions", isOn: Binding(get: { allChannels }, set: { on in
                guard on else { allChannels = false; return }
                Task {
                    if await UploadNotifier.shared.requestPermission() {
                        allChannels = true
                        #if os(iOS)
                        UploadNotifier.shared.scheduleBackgroundCheck(nowWatching: true)
                        #endif
                    } else {
                        deniedAlert = true
                    }
                }
            }))
                .alert("Notifications Are Off", isPresented: $deniedAlert.clearOfVideo()) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Allow notifications for KoTube in \(AppleIntelligence.settingsName) to hear about new videos.")
                }
            if !allChannels {
                LabeledContent("Channels with the Bell", value: belled.isEmpty ? "None" : "\(belled.count)")
            }
        } header: {
            Text("New Video Notifications")
        }
        .disabled(!onThisDevice)
    }
}
#endif

extension EnvironmentValues {
    /// The Settings page these sections are on (iPhone and iPad give each part a page of its own).
    @Entry var settingsPageTitle: String? = nil
}

/// A section's heading, left out on a page of the same name ("Playback" under "Playback").
struct SettingsHeading: View {
    let title: String
    @Environment(\.settingsPageTitle) private var page

    init(_ title: String) { self.title = title }

    var body: some View {
        if page != title { Text(title) }
    }
}

#if os(macOS)
/// The parts of the Mac's Settings, the one showing marked by a shape that slides between them.
private struct SettingsTabs: View {
    let pages: [(id: String, name: String, symbol: String)]
    @Binding var page: String
    @Namespace private var space

    var body: some View {
        HStack(spacing: 0) {
            ForEach(pages, id: \.id) { item in
                let isShown = page == item.id
                Button { withAnimation(.click) { page = item.id } } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.symbol).font(.system(size: 18, weight: .medium)).frame(height: 22)
                        Text(item.name).font(.caption.weight(.semibold))
                    }
                    .frame(width: 104, height: 56)
                    .background {
                        if isShown { RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.primary.opacity(0.14)).matchedGeometryEffect(id: "shown", in: space) }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isShown ? .isSelected : [])
            }
        }
        .padding(5)
        .glassEffect(.regular, in: .rect(cornerRadius: 25, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings")
    }
}
#endif

/// A setting with a few choices. On Apple TV the row opens them in place: pushed as a page of their own
/// from Settings, they came up blank, and Back then left the app.
struct ChoiceSetting<Selection: Hashable, Choices: View>: View {
    let title: LocalizedStringKey
    /// What the row shows as chosen (Apple TV).
    let value: String
    @Binding var selection: Selection
    @ViewBuilder let choices: () -> Choices

    init(_ title: LocalizedStringKey, value: String, selection: Binding<Selection>, @ViewBuilder choices: @escaping () -> Choices) {
        self.title = title
        self.value = value
        _selection = selection
        self.choices = choices
    }

    var body: some View {
        #if os(tvOS)
        Menu {
            Picker(title, selection: $selection, content: choices)
                .pickerStyle(.inline)
        } label: {
            // (A menu's own margin is wider than a row's: in line with the rows around it.)
            LabeledContent(title, value: value).padding(.leading, -10)
        }
        // The menu is the row, rather than a button inside one.
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
        // The system's own colours: with a tint, a focused row's words stayed white on white.
        .tint(nil)
        #else
        Picker(title, selection: $selection, content: choices)
        #endif
    }
}

#if os(tvOS)
/// Whose settings these are.
private struct TVSettingsProfile: View {
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    private var current: Profile? { profiles.profile(ProfileState.shared.currentId) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ProfileAvatar(profile: current, size: 192).padding(.bottom, 20)
            Text(current?.name ?? Profiles.mainDefaultName).tvFont(60, weight: .bold, like: .title2, most: 1.3).tracking(-1.4).lineLimit(2).minimumScaleFactor(0.6)
                .accessibilityAddTraits(.isHeader)
            Text("KoTube \(WhatsNew.current)").font(.body).foregroundStyle(.muted)
        }
        .frame(width: 540, alignment: .leading)
    }
}
#endif
