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
    @State private var checkingCloud = false
    @State private var backups: [URL] = []
    @State private var cloudCheckResult: String?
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
        // Apple TV: one form.
        Form {
            ProfilesSection()
            playbackSection
            contentSection
            sponsorSection
            historySection
            EngineSection()
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .toolbar(.hidden, for: .navigationBar)  // the sidebar's pill already says where you are
        // A focused row turns white: buttons take the text colour (dark there), not the app's white tint,
        // which left their words invisible.
        .tint(Color.primary)
        #endif
    }

    #if os(macOS)
    /// The tab the Settings window was last left on.
    @AppStorage("settings.tab") private var macTab = "general"

    /// The Mac's Settings window: a tab for each part, each a grouped form.
    private var macTabs: some View {
        TabView(selection: $macTab) {
            Tab("General", systemImage: "gearshape", value: "general") {
                macPage {
                    ProfilesSection()
                    appearanceSection
                    contentSection
                }
            }
            Tab("Playback", systemImage: "play.rectangle", value: "playback") {
                macPage {
                    playbackSection
                    miniPlayerSection
                    DataSaverSection()
                    sponsorSection
                }
            }
            Tab("Library", systemImage: "books.vertical", value: "library") {
                macPage {
                    historySection
                    importSection
                    DownloadsSettingsSection()
                }
            }
            Tab("Notifications", systemImage: "bell.badge", value: "notifications") {
                macPage(height: 320) { NotificationsSection() }
            }
            Tab("Apple Intelligence", systemImage: "apple.intelligence", value: "intelligence") {
                macPage(height: 300) { AppleIntelligenceSection() }
            }
            Tab("Advanced", systemImage: "gearshape.2", value: "advanced") {
                macPage {
                    EngineSection()
                    shortcutsSection
                }
            }
        }
        .frame(width: 560)
    }

    /// A tab's form, the window as tall as the tab needs (it changes height from tab to tab, as Mac
    /// settings windows do; a longer tab scrolls).
    private func macPage(height: CGFloat = 560, @ViewBuilder _ content: () -> some View) -> some View {
        Form { content() }
            .formStyle(.grouped)
            .frame(height: height)
    }
    #endif

    #if os(iOS)
    /// iPhone and iPad: profiles across the top, then a row for each part of Settings, each opening a
    /// page of its own.
    private var phoneHome: some View {
        List {
            Section {
                ProfileStrip()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }
            Section {
                settingsLink("Profiles", "person.2.fill", Color.green) {
                    ProfilesSection(showsEditButtons: true)
                }
                settingsLink("Playback", "play.fill", Color.red) {
                    playbackSection
                    miniPlayerSection
                    DataSaverSection()
                    DownloadsSettingsSection()
                }
                settingsLink("Home and Appearance", "circle.lefthalf.filled", Color.orange) {
                    appearanceSection
                    contentSection
                }
                settingsLink("Notifications", "bell.badge.fill", Color.pink) {
                    NotificationsSection()
                }
                settingsLink("Apple Intelligence", "apple.intelligence",
                             LinearGradient(colors: [.orange, .pink, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)) {
                    AppleIntelligenceSection()
                }
            }
            Section {
                settingsLink("Skip Sponsors", "forward.end.fill", Color.indigo, value: sponsorBlock ? "On" : "Off") {
                    sponsorSection
                }
                settingsLink("History and Recap", "clock.arrow.circlepath", Color.cyan) {
                    historySection
                }
                settingsLink("Import and Backup", "square.and.arrow.down.fill", Color.blue) {
                    importSection
                }
                settingsLink("YouTube Engine", "gearshape.2.fill", Color.gray) {
                    EngineSection()
                }
            } footer: {
                Text("KoTube \(WhatsNew.current)")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
            }
        }
        .navigationTitle("Settings")
    }

    /// A row that opens a page of settings: a coloured icon, the name, and (for a switch) its state.
    private func settingsLink<Page: View>(_ title: String, _ symbol: String, _ fill: some ShapeStyle, value: String? = nil,
                                          @ViewBuilder page: @escaping () -> Page) -> some View {
        NavigationLink {
            Form { page() }
                .environment(\.settingsPageTitle, title)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        } label: {
            LabeledContent {
                if let value { Text(value) }
            } label: {
                Label {
                    Text(title)
                } icon: {
                    Image(systemName: symbol)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(fill, in: .rect(cornerRadius: 8, style: .continuous))
                }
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
                            .confirmationDialog("Reset channel speeds?", isPresented: $confirmResetSpeeds, titleVisibility: .visible) {
                                Button("Reset Speeds", role: .destructive) { withAnimation(.smooth) { context.resetChannelSpeeds() } }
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
                                    set: { on in withAnimation(.smooth) { HomeRows.shared[keyPath: row] = on } }))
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
                .sensoryFeedback(.success, trigger: recapWasReset) { _, now in now }
                .confirmationDialog("Reset your Recap?", isPresented: $confirmResetRecap, titleVisibility: .visible) {
                    Button("Reset Recap") {
                        Task {
                            await RecapWriter.shared.reset(profile: Profiles.currentId)
                            withAnimation(.smooth(duration: 0.3)) { recapWasReset = true }
                            try? await Task.sleep(for: .seconds(4))
                            withAnimation(.smooth(duration: 0.3)) { recapWasReset = false }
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
            .confirmationDialog("Clear search history?", isPresented: $confirmClearSearches, titleVisibility: .visible) {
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

    /// Brings this device and iCloud back in step (see `LibraryGuard.repair`), and says what it did.
    @ViewBuilder private var iCloudCheckUp: some View {
        Button("Repair iCloud Sync", systemImage: "arrow.triangle.2.circlepath.icloud") {
            checkingCloud = true
            cloudCheckResult = nil
            Task {
                let said = await LibraryGuard.repair()
                checkingCloud = false
                withAnimation(.smooth) { cloudCheckResult = said }
            }
        }
        .disabled(checkingCloud)
        let behind = DeviceVersions.behind()
        if !behind.isEmpty {
            Label("Update KoTube on your \(behind.formatted(.list(type: .and))) to keep everything in step.", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                .font(.callout)
                .foregroundStyle(.muted)
        }
        if checkingCloud {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Repairing…").foregroundStyle(.muted)
            }
        } else if let cloudCheckResult {
            Text(cloudCheckResult).font(.callout).foregroundStyle(.muted)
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
                .fileExporter(isPresented: $exporting, document: backup, contentType: .json,
                              defaultFilename: LibraryBackup.fileName) { result in
                    if case .failure(let error) = result { appState.reportExportFailure(error) }
                    backup = nil
                }
            Button("Restore from Backup…", systemImage: "clock.arrow.circlepath") { pick(.backup) }
                .disabled(appState.libraryWork != nil)
                .fileImporter(isPresented: $picking, allowedContentTypes: pickKind.types) { result in
                    guard case .success(let url) = result else { return }
                    switch pickKind {
                    case .takeout: appState.importFromTakeout(at: url, into: context)
                    case .backup: appState.restoreBackup(from: url)
                    }
                }
            automaticBackups
            if LibraryStore.isSyncing && LibraryStore.hasCloudEntitlement { iCloudCheckUp }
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
                        .background(.primary.opacity(0.1), in: .rect(cornerRadius: 6, style: .continuous))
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

/// Which youtubei.js is running, when it was last checked, and a manual check.
#if !os(tvOS)
/// The one switch for every Apple Intelligence feature, with why it's unavailable when it is.
private struct AppleIntelligenceSection: View {
    @AppStorage(AppleIntelligence.enabledKey) private var enabled = true
    private let status = AppleIntelligence.status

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
        PersonalisationSection()
    }
}
#endif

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
            .animation(.smooth, value: dns.status)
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
        .animation(.smooth, value: saves)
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
                .confirmationDialog("Delete all downloads?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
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
                .alert("Notifications Are Off", isPresented: $deniedAlert) {
                    Button("OK", role: .cancel) {}
                } message: {
                    Text("Allow notifications for KoTube in System Settings to hear about new videos.")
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
            LabeledContent(title, value: value)
        }
        // The menu is the row, rather than a button inside one.
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets())
        // The system's own colours: the form's text-coloured tint left a focused row's words white on white.
        .tint(nil)
        #else
        Picker(title, selection: $selection, content: choices)
        #endif
    }
}
