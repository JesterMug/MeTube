#if !os(tvOS)
import SwiftUI

/// One choice of a row of them in the settings: filled when it's the one. All of it takes the press.
private struct PanelChip: View {
    let title: String
    let selected: Bool
    /// As wide as its share of the row.
    var fills = false

    var body: some View {
        Text(title)
            .font(.callout.weight(.semibold).monospacedDigit())
            .lineLimit(1)
            .minimumScaleFactor(fills ? 0.7 : 1)
            .fixedSize(horizontal: !fills, vertical: false)
            .padding(.horizontal, fills ? 4 : 14)
            .frame(maxWidth: fills ? .infinity : nil, minHeight: 36)
            .foregroundStyle(selected ? AnyShapeStyle(.background) : AnyShapeStyle(.primary))
            .background(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.primary.opacity(0.1)), in: .capsule)
            .contentShape(Rectangle().inset(by: -4))
    }
}

/// Quality, speed, audio, captions and sponsor skipping: a popover on the Mac, a sheet on iPhone.
struct PlaybackSettingsPanel: View {
    let session: PlaybackSession
    let channelName: String
    @AppStorage(PlaybackPreferences.sponsorBlockKey) private var skipSponsors = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                PanelHeader(text: "Quality")
                PanelRow(title: "Auto", note: session.autoNote,
                           selected: !session.isAudioOnly && session.qualityCap == 0) { session.setQualityCap(0) }
                ForEach(session.qualityOptions) { option in
                    PanelRow(title: option.label, note: option.height >= 1440 ? "VP9" : nil,
                               selected: !session.isAudioOnly && session.pickedHeight == option.height) {
                        session.setQualityCap(option.height)
                    }
                }
                PanelRow(title: "Audio Only", note: "No video, less data", selected: session.isAudioOnly) {
                    session.setAudioOnly(true)
                }
                Divider().padding(.vertical, 6)

                SpeedChoices(speed: session.speed, channelName: channelName) { session.setSpeed($0) }
                SleepTimerChoices()

                if !session.captionTracks.isEmpty {
                    // Rows with a checkmark, like Quality: it's obvious whether captions are on, and which.
                    Divider().padding(.vertical, 6)
                    PanelHeader(text: session.selectedCaption == nil ? "Captions · Off" : "Captions · On")
                    PanelRow(title: "Off", note: nil, selected: session.selectedCaption == nil) { session.selectCaption(nil) }
                    ForEach(session.captionTracks, id: \.self) { track in
                        PanelRow(title: track.name, note: DeviceCaptions.isDeviceTrack(track) ? "On this device" : track.isAuto ? "Auto-generated" : nil,
                                   selected: session.selectedCaption == track) {
                            session.noteCaptions()
                            session.selectCaption(track)
                        }
                    }
                }
                if session.audioOptions.count > 1 {
                    Divider().padding(.vertical, 6)
                    PanelHeader(text: "Audio")
                    ForEach(session.audioOptions, id: \.self) { option in
                        PanelRow(title: option.displayName, note: nil, selected: session.selectedAudio == option) { session.selectAudio(option) }
                    }
                }
                Divider().padding(.vertical, 6)
                Toggle("Loop this video", isOn: Binding(get: { session.loops }, set: { session.loops = $0 }))
                    .panelSwitch()
                Toggle("Skip sponsors", isOn: $skipSponsors)
                    .panelSwitch()
                    .tint(.green)
            }
            .padding(12)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

/// The same for YouTube's own player, which has fewer things to choose.
struct EmbeddedSettingsPanel: View {
    let playback: EmbeddedPlayback
    let channelName: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 6) {
                SpeedChoices(speed: playback.speed, channelName: channelName) { playback.setSpeed($0) }
                SleepTimerChoices()
                if !playback.captions.isEmpty {
                    Divider().padding(.vertical, 6)
                    PanelHeader(text: playback.caption == nil ? "Captions · Off" : "Captions · On")
                    PanelRow(title: "Off", selected: playback.caption == nil) { playback.showCaption(nil) }
                    ForEach(playback.captions) { each in
                        PanelRow(title: each.name, selected: playback.caption == each.id) { playback.showCaption(each.id) }
                    }
                }
            }
            .padding(12)
        }
        .scrollBounceBehavior(.basedOnSize)
    }
}

#if os(iOS)
/// The settings as a sheet: as tall as what's in them, or half the screen when there's more.
private struct PanelSheet: ViewModifier {
    @State private var height: CGFloat = 220
    /// Clear of the sheet's handle.
    private static let top: CGFloat = 18

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, tall in height = tall + Self.top }
            .padding(.top, Self.top)
            .presentationDetents(height < 400 ? [.height(height)] : [.medium, .large])
            .presentationDragIndicator(.visible)
    }
}

extension View {
    func panelSheet() -> some View { modifier(PanelSheet()) }
}
#endif

// MARK: - Pieces

private extension View {
    /// A switch in the settings, a row of its own.
    func panelSwitch() -> some View {
        #if os(iOS)
        padding(.horizontal, 10).frame(minHeight: 40)
        #else
        padding(.horizontal, 10)
        #endif
    }
}

private struct SpeedChoices: View {
    let speed: Double
    let channelName: String
    let choose: (Double) -> Void
    /// The usual ones, and the one it's at when that's another (2.5×, chosen in Settings).
    private var shown: [Double] {
        PlaybackPreferences.speeds.filter { ($0 >= 0.75 && $0 <= 2) || abs(speed - $0) < 0.01 }
    }

    var body: some View {
        PanelHeader(text: channelName.isEmpty ? "Speed" : "Speed · remembered for \(channelName)")
        HStack(spacing: 6) {
            ForEach(shown, id: \.self) { each in
                let selected = abs(speed - each) < 0.01
                Button { choose(each) } label: {
                    PanelChip(title: each == 1 ? "1×" : each.formatted(.number.precision(.fractionLength(0...2))), selected: selected, fills: true)
                }
                .buttonStyle(.bouncy)
                .accessibilityLabel(each == 1 ? "Normal speed" : "\(each.formatted()) times speed")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.horizontal, 6)
    }
}

/// Off, 15–90 minutes, or the end of this video; counts down while set.
private struct SleepTimerChoices: View {
    var body: some View {
        let timer = SleepTimer.shared
        VStack(alignment: .leading, spacing: 6) {
            Divider().padding(.vertical, 6)
            TimelineView(.periodic(from: .now, by: 30)) { context in
                PanelHeader(text: timer.remaining(at: context.date).map { "Sleep Timer · \($0)" } ?? "Sleep Timer")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    chip("Off", selected: timer.mode == .off) { timer.set(.off) }
                    ForEach(SleepTimer.choices, id: \.self) { minutes in
                        chip("\(minutes)m", selected: timer.mode == .minutes(minutes)) { timer.set(.minutes(minutes)) }
                    }
                    chip("End of Video", selected: timer.mode == .endOfVideo) { timer.set(.endOfVideo) }
                }
                .padding(.horizontal, 6)
            }
        }
        .feels(.tick, trigger: timer.mode)
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { PanelChip(title: title, selected: selected) }
            .buttonStyle(.bouncy)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct PanelHeader: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.caption.weight(.bold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.top, 4)
            .accessibilityAddTraits(.isHeader)
    }
}

/// One of a list of choices, ticked when it's the one.
private struct PanelRow: View {
    let title: String
    var note: String?
    let selected: Bool
    let action: () -> Void

    #if os(iOS)
    private static let height: CGFloat = 44
    #else
    private static let height: CGFloat = 34
    #endif

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "checkmark").font(.footnote.weight(.bold)).opacity(selected ? 1 : 0)
                Text(title).fontWeight(.semibold)
                Spacer()
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 10)
            .frame(minHeight: Self.height)
            .background(selected ? AnyShapeStyle(.primary.opacity(0.1)) : AnyShapeStyle(.clear), in: .rect(cornerRadius: Corner.picture, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.bouncy)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
#endif
