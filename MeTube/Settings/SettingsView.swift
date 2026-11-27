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
    @AppStorage(PlaybackPreferences.showDislikesKey) private var showDislikes = true
    @AppStorage(PlaybackPreferences.deArrowKey) private var deArrow = false
    @AppStorage(AppleMusic.enabledKey) private var appleMusic = true
    @Query(filter: ChannelSettings.inProfile) private var channelSettings: [ChannelSettings]
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState
    #if !os(tvOS)
    @State private var picking = false
    @State private var pickKind = PickKind.takeout
    @State private var exporting = false
    @State private var backup: LibraryBackupDocument?
    #endif
    @State private var confirmClearSearches = false
    @State private var confirmResetRecap = false
    /// Just reset: the row says so for a few seconds.
    @State private var recapWasReset = false
    @AppStorage(WatchLog.enabledKey) private var recordsWatchTime = true
    @AppStorage(RecapSoundtrack.enabledKey) private var recapSoundtrack = true

    var body: some View {
        Form {
            ProfilesSection()

            #if !os(tvOS)
            Section("Appearance") {
                Picker("Appearance", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.label).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            #endif
            Section {
                Picker("Maximum Quality", selection: $quality) {
                    ForEach(VideoQuality.allCases) { Text($0.label).tag($0.rawValue) }
                }
                Picker("Default Speed", selection: $speed) {
                    ForEach(PlaybackPreferences.speeds, id: \.self) { Text(formatSpeed($0)).tag($0) }
                }
                LabeledContent("Channel Speeds") {
                    HStack {
                        Text(channelSettings.isEmpty ? "None" : "\(channelSettings.count) channel\(channelSettings.count == 1 ? "" : "s")")
                            .foregroundStyle(.muted)
                        if !channelSettings.isEmpty {
                            Button("Reset") {
                                channelSettings.forEach(context.delete)
                                try? context.save()
                            }
                        }
                    }
                }
            } header: {
                Text("Playback")
            }

            #if !os(tvOS)
            DownloadsSettingsSection()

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
            #endif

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
                Toggle("Show Like and Dislike Counts", isOn: $showDislikes)
                    #if !os(tvOS)
                    .tint(.metubeRed)
                    #endif
            } header: {
                Text("Content")
            } footer: {
                Text("DeArrow lookups don't reveal which video you're watching. Dislike counts are estimates.")
            }

            Section {
                Toggle("Skip Segments", isOn: $sponsorBlock)
                ForEach(SponsorCategory.allCases) { category in
                    CategoryToggle(category: category).disabled(!sponsorBlock)
                }
            } header: {
                Text("SponsorBlock")
            } footer: {
                Text("Lookups don't reveal which video you're watching.")
            }

            #if !os(tvOS)
            NotificationsSection()
            AppleIntelligenceSection()
            #endif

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
                Button("Clear Search History", systemImage: "magnifyingglass", role: .destructive) {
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
            } footer: {
                Text("Watch time is kept for your yearly recap, in your iCloud. Clearing history clears it too. The soundtrack plays your top song quietly under the recap.")
            }

            #if !os(tvOS)
            Section {
                Button("Import from YouTube…", systemImage: "square.and.arrow.down") { pick(.takeout) }
                    .disabled(appState.libraryWork != nil)
                Button("Back Up Library…", systemImage: "externaldrive") { Task { await backUp() } }
                    .disabled(appState.libraryWork != nil)
                    .fileExporter(isPresented: $exporting, document: backup, contentType: .json,
                                  defaultFilename: LibraryBackup.fileName) { result in
                        if case .failure(let error) = result { appState.reportExportFailure(error) }
                        backup = nil
                    }
                Button("Restore from Backup…", systemImage: "clock.arrow.circlepath") { pick(.backup) }
                    .disabled(appState.libraryWork != nil)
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
                Text("Import and Backup")
            } footer: {
                Text("\(Self.takeoutHint) Subscriptions, playlists, your YouTube Music library and watch history come in. Importing again adds what's new and removes what you've removed on YouTube since. A backup holds everything in KoTube: every profile, and your settings.")
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: pickKind.types) { result in
                guard case .success(let url) = result else { return }
                switch pickKind {
                case .takeout: appState.importFromTakeout(at: url, into: context)
                case .backup: appState.restoreBackup(from: url)
                }
            }
            #endif

            EngineSection()

            #if os(macOS)
            Section("Keyboard Shortcuts") {
                shortcut("Play or Pause", "Space or K")
                shortcut("Back or Forward 10 Seconds", "J  L")
                shortcut("Back or Forward 5 Seconds", "←  →")
                shortcut("Slower or Faster", "<  >")
                shortcut("Previous or Next Chapter", "[  ]")
            }
            #endif
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        #if os(tvOS)
        .toolbar(.hidden, for: .navigationBar)  // the tab bar already says where you are
        #endif
        #if os(macOS)
        .frame(width: 520)
        .frame(minHeight: 560)
        #endif
    }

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

    private func shortcut(_ title: String, _ keys: String) -> some View {
        LabeledContent(title) { Text(keys).monospaced().foregroundStyle(.muted) }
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

    var body: some View {
        Section {
            Toggle(isOn: $enabled) {
                Label("Use Apple Intelligence", systemImage: "apple.intelligence")
            }
            .disabled(status != .ready)
        } header: {
            Text("Apple Intelligence")
        } footer: {
            Text(status == .ready
                 ? "Writes your Recap, finds your interests for Search, understands what you're looking for in your library and picks from Watch Later. \(AppleIntelligence.statusDescription)"
                 : AppleIntelligence.statusDescription)
        }
    }
}
#endif

private struct EngineSection: View {
    @State private var updater = EngineUpdater.shared

    var body: some View {
        Section {
            LabeledContent("youtubei.js") {
                Text(updater.running.map { "\($0.version) · \($0.isBuiltIn ? "built in" : "downloaded")" } ?? "Loading…")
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
                    Task { await updater.check() }
                }
                .disabled(updater.isChecking)
                if updater.isChecking { ProgressView().controlSize(.small) }
                if updater.running?.isBuiltIn == false {
                    Spacer()
                    Button("Use Built-In Version") { updater.useBuiltIn() }
                }
            }
        } header: {
            Text("YouTube Engine")
        } footer: {
            Text("Updates itself when YouTube changes.")
        }
        .task { await updater.refreshRunning() }
    }
}

#if !os(tvOS)
/// Settings › Downloads: auto-tidy, space used, delete all.
private struct DownloadsSettingsSection: View {
    private let downloads = DownloadManager.shared
    @State private var confirmDeleteAll = false

    var body: some View {
        Section {
            Toggle("Remove Watched Downloads", isOn: Binding(get: { downloads.autoTidy }, set: { downloads.autoTidy = $0 }))
                .tint(.metubeRed)
            LabeledContent("Space Used", value: formatBytes(downloads.totalBytes))
            Button("Delete All Downloads…", role: .destructive) { confirmDeleteAll = true }
                .disabled(downloads.items.isEmpty)
                .confirmationDialog("Delete all downloads?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                    Button("Delete \(formatBytes(downloads.totalBytes))", role: .destructive) { downloads.removeAll() }
                } message: {
                    Text("They're removed from this device only.")
                }
        } header: {
            Text("Downloads")
        } footer: {
            Text("Kept on this device only.")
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

    var body: some View {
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
            if !allChannels {
                LabeledContent("Channels with the Bell", value: belled.isEmpty ? "None" : "\(belled.count)")
            }
        } header: {
            Text("New Video Notifications")
        } footer: {
            Text("Or tap the bell next to Subscribe on a channel.")
        }
        .alert("Notifications Are Off", isPresented: $deniedAlert) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Allow notifications for KoTube in System Settings to hear about new videos.")
        }
    }
}
#endif
