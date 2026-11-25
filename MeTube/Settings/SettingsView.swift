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
    @AppStorage(PlaybackPreferences.showDislikesKey) private var showDislikes = true
    @AppStorage(PlaybackPreferences.deArrowKey) private var deArrow = true
    @Query private var channelSettings: [ChannelSettings]
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState
    @State private var choosingTakeout = false

    var body: some View {
        Form {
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
            } footer: {
                Text("Videos play at the speed you last chose for their channel; other channels use the default speed. Quality adapts to your connection up to the maximum.")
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
            } footer: {
                #if os(iOS)
                Text("With Mini Player, a video keeps playing in a bar above the tabs while you browse; tap it to go back, swipe it away to stop. Background Playback keeps the sound going when you lock your iPhone or switch apps, with controls on the Lock Screen.")
                #else
                Text("With Mini Player, a video keeps playing in a bar at the bottom of the window while you browse. Media keys and Control Center control it too.")
                #endif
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
                Text("Shorts are hidden everywhere unless Show Shorts is on; then they appear in your subscriptions and search, and channels get a Shorts section. Better Titles and Thumbnails uses DeArrow's community-written titles and thumbnails in place of clickbait (lookups send a 4-character hash prefix, not the video ID). Like and dislike counts come from Return YouTube Dislike, which is sent the video's ID.")
            }

            Section {
                Toggle("Skip Segments", isOn: $sponsorBlock)
                ForEach(SponsorCategory.allCases) { category in
                    CategoryToggle(category: category).disabled(!sponsorBlock)
                }
            } header: {
                Text("SponsorBlock")
            } footer: {
                Text("Segments are submitted by the SponsorBlock community (sponsor.ajay.app). Lookups send only a 4-character hash prefix, never the video ID. After a skip, choose Undo to watch the segment.")
            }

            #if !os(tvOS)
            Section {
                Button("Import from YouTube…", systemImage: "square.and.arrow.down") { choosingTakeout = true }
            } header: {
                Text("Import")
            } footer: {
                Text("Bring in subscriptions, playlists (with Watch Later and Liked videos) and watch history from a Google Takeout export: takeout.google.com → YouTube and YouTube Music, with history as JSON. Choose the unzipped Takeout folder.")
            }
            .fileImporter(isPresented: $choosingTakeout, allowedContentTypes: takeoutTypes) { result in
                if case .success(let url) = result { appState.importFromTakeout(at: url, into: context) }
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
        #if os(macOS)
        .frame(width: 520)
        .frame(minHeight: 560)
        #endif
    }

    #if !os(tvOS)
    private var takeoutTypes: [UTType] {
        #if os(macOS)
        [.folder, .zip]
        #else
        [.folder]
        #endif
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
            Text("KoTube checks for a new youtubei.js twice a day and switches to it only after it passes checks against YouTube: search, playback past the first minute, watch pages and channels. If YouTube breaks something, a fix usually arrives this way without a new app build.")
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
        } header: {
            Text("Downloads")
        } footer: {
            Text("Downloads stay on this device. With Remove Watched Downloads on, a download is deleted once you've watched it to the end.")
        }
        .confirmationDialog("Delete all downloads?", isPresented: $confirmDeleteAll) {
            Button("Delete \(formatBytes(downloads.totalBytes))", role: .destructive) { downloads.removeAll() }
        }
    }
}
#endif
