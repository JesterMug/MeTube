import SwiftData
import SwiftUI

/// Mac: the Settings window (⌘,). iPhone and Apple TV: the Settings tab.
struct SettingsView: View {
    @AppStorage(PlaybackPreferences.qualityKey) private var quality = VideoQuality.auto.rawValue
    @AppStorage(PlaybackPreferences.speedKey) private var speed = 1.0
    @AppStorage(PlaybackPreferences.sponsorBlockKey) private var sponsorBlock = true
    @Query private var channelSettings: [ChannelSettings]
    @Environment(\.modelContext) private var context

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
                            .foregroundStyle(.secondary)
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

    private func shortcut(_ title: String, _ keys: String) -> some View {
        LabeledContent(title) { Text(keys).monospaced().foregroundStyle(.secondary) }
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
