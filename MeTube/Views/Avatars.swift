import SwiftUI

enum CardPlace {
    /// Among others its size.
    case grid
    /// The big first one.
    case lead
    /// Beside the big one: its words beside its picture.
    case beside
}

extension EnvironmentValues {
    /// Subscribed channels' avatar URLs by channel ID, so cards can show the channel's picture.
    @Entry var channelAvatars: [String: String] = [:]
    /// Off on a channel's own page: its cards leave out the channel's picture and name (they're all
    /// that channel's, and only some of them say so).
    @Entry var showsVideoChannel = true
    /// Where in a grid a video's card is (see `LeadGrid`).
    @Entry var cardPlace = CardPlace.grid
    /// How far through each watched video you are (0...1), from one history query at the root, so
    /// grids don't each fetch the whole history.
    @Entry var watchProgress: [String: Double] = [:]
    /// Shrinks the playing video to the mini player: closes every video page in this tab at once (so you
    /// don't land on an earlier video, which would start playing again).
    @Entry var minimizeVideo: MinimizeVideoAction? = nil
    /// Shared namespace for the iPhone zoom transition from a video's thumbnail to its watch page.
    @Entry var videoTransition: Namespace.ID?
}

/// See `EnvironmentValues.minimizeVideo`. A type (not a bare closure) so SwiftUI can compare it.
struct MinimizeVideoAction: Equatable {
    let id = UUID()
    let run: () -> Void
    func callAsFunction() { run() }
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
}

/// A channel's round profile picture. While it loads (or when there's none) it shows the channel's
/// initial on a colour derived from its name, so rows never flash generic placeholders.
struct AvatarView: View {
    let url: String?
    var name: String = ""
    var size: CGFloat = 36

    var body: some View {
        RemoteImage(url: Self.normalized(url), maxPixels: size > 60 ? 400 : 160) {
            InitialCircle(name: name)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }

    static func normalized(_ url: String?) -> URL? {
        url.flatMap { URL(string: $0.hasPrefix("//") ? "https:" + $0 : $0) }
    }
}

/// What a video's picture shows until it arrives: a soft card in the channel's own colour (the one
/// its initial circle wears) with a play symbol, rather than a flat grey box.
struct ThumbnailPlaceholder: View {
    let name: String

    var body: some View {
        let tint = InitialCircle.color(for: name)
        Rectangle()
            .fill(.quaternary)
            .overlay {
                LinearGradient(colors: [tint.opacity(0.75), tint.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .overlay {
                GeometryReader { geo in
                    Image(systemName: "play.rectangle.fill")
                        .font(.system(size: min(geo.size.height * 0.26, 48), weight: .regular))
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .accessibilityHidden(true)
    }
}

struct InitialCircle: View {
    let name: String

    /// The first letter or digit: a comment's author is an @handle, and all of those start the same.
    static func initial(of name: String) -> String {
        (name.first { $0.isLetter || $0.isNumber } ?? name.first).map { String($0).uppercased() } ?? ""
    }

    var body: some View {
        GeometryReader { geo in
            Circle()
                .fill(Self.color(for: name).gradient)
                .overlay {
                    Text(Self.initial(of: name))
                        .font(.system(size: geo.size.width * 0.42, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                }
        }
    }

    /// A stable hue per name.
    static func color(for name: String) -> Color {
        let hash = name.unicodeScalars.reduce(UInt32(5381)) { ($0 << 5) &+ $0 &+ $1.value }
        return Color(hue: Double(hash % 360) / 360, saturation: 0.5, brightness: 0.62)
    }
}
