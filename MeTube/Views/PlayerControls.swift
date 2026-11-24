import SwiftUI

#if !os(tvOS)
/// Toolbar menu on the watch page: quality cap and speed (remembered for the channel).
/// Apple TV puts the same choices in the player's transport bar instead.
struct PlaybackOptionsMenu: View {
    let session: PlaybackSession?
    let channelName: String

    var body: some View {
        Menu {
            if let session {
                Picker(selection: Binding(get: { session.quality }, set: { session.setQuality($0) })) {
                    ForEach(VideoQuality.allCases) { Text($0.label).tag($0) }
                } label: {
                    Label("Quality", systemImage: "sparkles.tv")
                }
                .pickerStyle(.menu)

                Picker(selection: Binding(get: { session.speed }, set: { session.setSpeed($0) })) {
                    ForEach(PlaybackPreferences.speeds, id: \.self) { Text(formatSpeed($0)).tag($0) }
                } label: {
                    Label("Speed", systemImage: "gauge.with.dots.needle.67percent")
                    if !channelName.isEmpty { Text("Remembered for \(channelName)") }
                }
                .pickerStyle(.menu)
            }
        } label: {
            Label("Playback Options", systemImage: "slider.horizontal.3")
        }
        .disabled(session == nil)
    }
}

/// "Skipped Sponsor · Undo", floating over the bottom of the player for a few seconds.
/// It's a control over the video, so it uses glass (HIG: Liquid Glass belongs to the control layer).
struct SkipNotice: View {
    let session: PlaybackSession

    var body: some View {
        if let skip = session.lastSkip {
            HStack(spacing: 10) {
                Image(systemName: "forward.end.fill").foregroundStyle(.secondary)
                Text("Skipped \(skip.category.label)").font(.callout.weight(.semibold))
                Button("Undo") { session.undoSkip() }
                    .buttonStyle(.borderless)
                    .font(.callout.weight(.semibold))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .glassEffect(.regular, in: .capsule)
            .padding(14)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: "Undo") { session.undoSkip() }
        }
    }
}

/// Chapters as a scrolling row of cards under the player; the playing chapter is highlighted
/// and scrolled into view.
struct ChaptersRow: View {
    let session: PlaybackSession

    var body: some View {
        if !session.chapters.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Chapters").font(.headline)
                    if let current = session.currentChapter {
                        Text("· \(current.title)").foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .accessibilityAddTraits(.isHeader)
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        LazyHStack(alignment: .top, spacing: 12) {
                            ForEach(session.chapters) { chapter in
                                ChapterCard(chapter: chapter, isCurrent: chapter == session.currentChapter) {
                                    session.seek(to: chapter.start)
                                }
                                .id(chapter.start)
                            }
                        }
                        .scrollTargetLayout()
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: session.currentChapter?.start) { _, start in
                        guard let start else { return }
                        withAnimation(.smooth) { proxy.scrollTo(start, anchor: .center) }
                    }
                }
            }
        }
    }
}

private struct ChapterCard: View {
    let chapter: Chapter
    let isCurrent: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                Color.clear
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .overlay {
                        if let thumb = chapter.thumbnail, let url = URL(string: thumb) {
                            AsyncImage(url: url) { $0.resizable().aspectRatio(contentMode: .fill) } placeholder: { Rectangle().fill(.quaternary) }
                        } else {
                            Rectangle().fill(.quaternary)
                                .overlay { Image(systemName: "list.bullet.rectangle").foregroundStyle(.tertiary) }
                        }
                    }
                    .clipShape(.rect(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(isCurrent ? Color.accentColor : .clear, lineWidth: 2.5)
                    }
                Text(formatDuration(Int(chapter.start)))
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(isCurrent ? Color.accentColor : .secondary)
                Text(chapter.title)
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .frame(width: 150, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverLift()
        .accessibilityLabel("\(chapter.title), \(formatDuration(Int(chapter.start)))")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }
}

extension View {
    /// YouTube-style keys on the watch page (macOS and iPad keyboards):
    /// Space/K play-pause · J/L ∓10s · ←/→ ∓5s · Shift-. / Shift-, faster/slower · [ ] previous/next chapter.
    func playerKeyboardShortcuts(_ session: PlaybackSession?) -> some View {
        focusable()
            .focusEffectDisabled()
            .onKeyPress(phases: .down) { press in
                guard let session else { return .ignored }
                switch (press.key, press.characters) {
                case (.space, _), (_, "k"): session.togglePlayPause()
                case (_, "j"): session.skip(by: -10)
                case (_, "l"): session.skip(by: 10)
                case (.leftArrow, _): session.skip(by: -5)
                case (.rightArrow, _): session.skip(by: 5)
                case (_, ">"): session.changeSpeed(by: 1)
                case (_, "<"): session.changeSpeed(by: -1)
                case (_, "]"): session.nextChapter()
                case (_, "["): session.previousChapter()
                default: return .ignored
                }
                return .handled
            }
    }
}
#endif
