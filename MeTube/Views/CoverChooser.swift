#if !os(tvOS)
import SwiftUI

/// KoTube's own pictures, drawn for it: covers for playlists, and pictures for profiles.
enum CoverArt: String, CaseIterable, Identifiable {
    case cover2, cover4, cover3, cover0, cover1
    case alps, dunes, ocean, aurora, forest, planet, reef, arches
    case vinyl, keys, pottery, chess, studio, concert, city

    var id: String { rawValue }

    var name: String {
        switch self {
        case .cover0: "Red Waves"
        case .cover1: "Green Waves"
        case .cover2: "Violet Waves"
        case .cover3: "Amber Waves"
        case .cover4: "Blue Waves"
        case .alps: "Fjord"
        case .dunes: "Dunes"
        case .ocean: "Open Sea"
        case .aurora: "Northern Lights"
        case .forest: "Fog"
        case .planet: "Rings"
        case .reef: "Whale"
        case .arches: "Arches"
        case .vinyl: "Record"
        case .keys: "Piano"
        case .pottery: "Pots"
        case .chess: "King"
        case .studio: "Glass"
        case .concert: "Lights"
        case .city: "Rain"
        }
    }

    static let groups: [(name: String, art: [CoverArt])] = [
        ("Waves", [.cover2, .cover4, .cover3, .cover0, .cover1]),
        ("Places", [.alps, .dunes, .ocean, .aurora, .forest, .planet, .reef, .arches]),
        ("Things", [.vinyl, .keys, .pottery, .chess, .studio, .concert, .city]),
    ]

    /// One of the waves, the same each time for the same name.
    static func wave(for name: String) -> CoverArt {
        let waves = groups[0].art
        return waves[name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % waves.count]
    }

    var file: URL? { Bundle.main.url(forResource: "art-\(rawValue)", withExtension: "jpg") }
}

/// Choosing a cover: one of KoTube's pictures, a picture from one of the playlist's videos, or a photo. Nothing changes
/// until it's used.
struct CoverChooser: View {
    let videos: [VideoSummary]
    let current: Data?
    /// The cover chosen, or nil for the videos' own pictures.
    let use: (Data?) -> Void

    private enum Source: Hashable { case art, videos, photos }
    private enum Choice: Hashable { case none, art(CoverArt), video(String), now }

    @Environment(\.dismiss) private var dismiss
    @State private var source = Source.art
    @State private var choice: Choice
    @State private var draft: Data?
    /// A video's picture is still on its way: nothing to use yet.
    @State private var isMaking = false
    @State private var isPickingPhoto = false
    @State private var failed = false

    init(videos: [VideoSummary], current: Data?, use: @escaping (Data?) -> Void) {
        self.videos = videos
        self.current = current
        self.use = use
        _choice = State(initialValue: current == nil ? .none : .now)
        _draft = State(initialValue: current)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                PlaylistCover(videos: Array(videos.prefix(4)), image: draft, corner: Corner.panel)
                    .frame(width: 168, height: 168)
                    .overlay { if isMaking { ProgressView().padding(14).background(.ultraThinMaterial, in: .circle) } }
                    .shadow(color: .black.opacity(0.35), radius: 20, y: 12)
                    .id(choice)
                    .transition(.opacity)
                PillTabs([(.art, "KoTube"), (.videos, "Videos"), (.photos, "Photos")], selection: $source)
                .padding(.horizontal, 20)
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        switch source {
                        case .art:
                            ForEach(CoverArt.groups, id: \.name) { group in
                                section(group.name) {
                                    ForEach(group.art) { art in
                                        tile(art.name, .art(art)) { RemoteImage(url: art.file, maxPixels: 240) { Rectangle().fill(.quaternary) }.scaledToFill() }
                                    }
                                }
                            }
                        case .videos:
                            section("From This Playlist") {
                                tile("The videos' own pictures", .none) { PlaylistCover(videos: Array(videos.prefix(4)), corner: 0) }
                                ForEach(videos.prefix(40)) { video in
                                    tile(video.displayTitle, .video(video.id)) {
                                        RemoteImage(url: URL(string: thumbnailURL(for: video.id)), maxPixels: 320, trimsBars: true) { Rectangle().fill(.quaternary) }.scaledToFill()
                                    }
                                }
                            }
                        case .photos:
                            EmptyPage("One of Your Own", symbol: "photo.on.rectangle.angled", "Choose a photo, then move and scale it to fit.") {
                                Button("Open Photos") { isPickingPhoto = true }.actionButtonStyle(prominent: .metubeRed)
                            }
                        }
                    }
                    .padding(.horizontal, 20).padding(.vertical, 6)
                }
            }
            .padding(.top, 6)
            .animation(.press, value: choice)
            .feels(.tick, trigger: choice)
            .navigationTitle("Cover")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Use Cover") {
                        use(draft)
                        dismiss()
                    }
                    .disabled(isMaking || choice == .now || (choice == .none && current == nil))
                }
            }
        }
        #if os(macOS)
        .frame(width: 460, height: 640)
        #endif
        .photoCoverPicking(isPresented: $isPickingPhoto) { photo in
            use(photo)
            dismiss()
        }
        .alert("Couldn't Use That Picture", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check your connection, or choose another.")
        }
    }

    private func section<Content: View>(_ name: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(.muted).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 62, maximum: 96), spacing: 10)], spacing: 10, content: content)
        }
    }

    private func tile<Picture: View>(_ name: String, _ mine: Choice, @ViewBuilder picture: () -> Picture) -> some View {
        let isChosen = choice == mine
        return Button { choose(mine) } label: {
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay { picture() }
                .clipShape(.rect(cornerRadius: Corner.picture, style: .continuous))
                .scaleEffect(isChosen ? 0.9 : 1)
                .overlay {
                    RoundedRectangle(cornerRadius: Corner.picture + 1, style: .continuous).strokeBorder(Color.ink, lineWidth: isChosen ? 3 : 0)
                }
                .contentShape(.rect)
        }
        .buttonStyle(.pressable)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isChosen ? .isSelected : [])
    }

    private func choose(_ new: Choice) {
        guard new != choice else { return }
        let before = isMaking ? .now : choice
        choice = new
        isMaking = false
        switch new {
        case .none: draft = nil
        case .now: draft = current
        case .art(let art): draft = art.file.flatMap { try? Data(contentsOf: $0) }
        case .video(let id):
            isMaking = true
            Task {
                let made = await Self.square(of: id)
                // (Another was chosen while it was being made.)
                guard choice == new else { return }
                isMaking = false
                if let made { withAnimation(.press) { draft = made } } else {
                    choice = before
                    if before == .now { draft = current }
                    failed = true
                }
            }
        }
    }

    /// The middle of a video's picture, without its black bars.
    private static func square(of videoId: String) async -> Data? {
        for address in ["https://i.ytimg.com/vi/\(videoId)/hq720.jpg", thumbnailURL(for: videoId)] {
            guard let url = URL(string: address), let image = await ImageCache.shared.image(for: url, maxPixels: 1280) else { continue }
            return await Task.detached(priority: .userInitiated) {
                let picture = ImageCache.shared.trimmed(image)
                let side = CGFloat(min(picture.width, picture.height))
                return ProfilePhoto.crop(picture, to: CGRect(x: (CGFloat(picture.width) - side) / 2, y: (CGFloat(picture.height) - side) / 2, width: side, height: side))
            }.value
        }
        return nil
    }
}

extension View {
    /// The cover chooser, as a sheet over a playlist's page.
    func coverChoosing(isPresented: Binding<Bool>, videos: @autoclosure @escaping () -> [VideoSummary], current: Data?, use: @escaping (Data?) -> Void) -> some View {
        sheet(isPresented: isPresented) { CoverChooser(videos: videos(), current: current, use: use) }
    }
}
#endif
