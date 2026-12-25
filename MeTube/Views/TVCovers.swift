#if os(tvOS)
import SwiftUI

/// Choosing a cover on Apple TV: whatever the remote is on is tried on at the side, and a press uses it.
struct TVCoverChooser: View {
    let name: String
    let videos: [VideoSummary]
    let current: Data?
    /// The cover chosen, or nil for the videos' own pictures.
    let use: (Data?) -> Void

    @Environment(\.dismiss) private var dismiss
    @FocusState private var on: Choice?
    @State private var tried: Choice?
    /// Chosen in place of a photo of yours: asked about first.
    @State private var replacing: Choice?

    private enum Choice: Hashable { case videos, art(CoverArt) }
    private static let side: CGFloat = 186
    private var line: String {
        switch tried {
        case nil: current == nil ? "The videos' own pictures" : "The cover now"
        case .videos: "The videos' own pictures"
        case .art(let art): art.name
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 130) {
            VStack(alignment: .leading, spacing: 10) {
                preview
                    .frame(width: 495, height: 495)
                    .id(tried)
                    .transition(.opacity)
                    .shadow(color: .black.opacity(0.5), radius: 50, y: 30)
                    .padding(.bottom, 24)
                Text(name).tvFont(51, weight: .bold, like: .title2, most: 1.3).tracking(-1).lineLimit(2)
                Text(line).font(.body).foregroundStyle(.muted).contentTransition(.opacity)
            }
            .frame(width: 495, alignment: .leading)
            .animation(.press, value: tried)
            VStack(alignment: .leading, spacing: 30) {
                Text("Choose a Cover").sectionTitle()
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.side), spacing: 32), count: 5), alignment: .leading, spacing: 32) {
                        if !videos.isEmpty {
                            tile(.videos, "The videos' own pictures", .video(videos.first?.id)) { PlaylistCover(videos: Array(videos.prefix(4)), corner: 0) }
                        }
                        ForEach(CoverArt.groups.flatMap(\.art)) { art in
                            tile(.art(art), art.name, .picture(art.file?.absoluteString)) {
                                RemoteImage(url: art.file, maxPixels: 400) { Rectangle().fill(.quaternary) }.scaledToFill()
                            }
                        }
                    }
                    .padding(.vertical, 24)
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
            }
        }
        .padding(.top, 100)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // (Where the remote starts isn't something tried on: the cover it has shows until the first move.)
        .onChange(of: on) { before, on in if before != nil, let on { tried = on } }
        .houseLights(.list(cover: current, first: videos.first?.id))
        .onExitCommand { dismiss() }
        // (A photo can't be chosen here, so one that's replaced couldn't be put back.)
        .alert("Replace the Cover Image?", isPresented: Binding(get: { replacing != nil }, set: { if !$0 { replacing = nil } }), presenting: replacing) { choice in
            Button("Replace", role: .destructive) { choose(choice) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The image it has now is removed on all your devices.")
        }
    }

    /// The cover is one of your own pictures, not one of KoTube's.
    private var hasPhoto: Bool { current.map { cover in !CoverArt.groups.flatMap(\.art).contains { $0.data == cover } } ?? false }

    private func choose(_ choice: Choice) {
        if case .art(let art) = choice { use(art.data) } else { use(nil) }
        dismiss()
    }

    @ViewBuilder private var preview: some View {
        if case .art(let art) = tried {
            RemoteImage(url: art.file, maxPixels: 990) { Rectangle().fill(.quaternary) }.scaledToFill()
                .frame(width: 495, height: 495)
                .clipShape(.rect(cornerRadius: 51, style: .continuous))
        } else {
            PlaylistCover(videos: Array(videos.prefix(4)), image: tried == nil ? current : nil, corner: 51, seed: name)
        }
    }

    private func tile<Picture: View>(_ choice: Choice, _ name: String, _ light: Light, @ViewBuilder picture: () -> Picture) -> some View {
        Button {
            if hasPhoto { replacing = choice } else { choose(choice) }
        } label: {
            Color.clear.frame(width: Self.side, height: Self.side).overlay { picture() }.clipShape(.rect(cornerRadius: 33, style: .continuous))
        }
        .buttonStyle(.tvTile)
        .focused($on, equals: choice)
        .lightsRoom(light)
        .accessibilityLabel(name)
        .accessibilityHint("Uses it as the cover")
    }
}
#endif
