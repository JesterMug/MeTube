import SwiftUI

extension EnvironmentValues {
    /// Subscribed channels' avatar URLs by channel ID, so cards can show the channel's picture.
    @Entry var channelAvatars: [String: String] = [:]
    /// Shared namespace for the iPhone zoom transition from a video's thumbnail to its watch page.
    @Entry var videoTransition: Namespace.ID?
}

/// A channel's round profile picture. While it loads (or when there's none) it shows the channel's
/// initial on a colour derived from its name, so rows never flash generic placeholders.
struct AvatarView: View {
    let url: String?
    var name: String = ""
    var size: CGFloat = 36

    var body: some View {
        AsyncImage(url: Self.normalized(url)) { image in
            image.resizable().aspectRatio(contentMode: .fill)
        } placeholder: {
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

private struct InitialCircle: View {
    let name: String

    var body: some View {
        GeometryReader { geo in
            Circle()
                .fill(Self.color(for: name).gradient)
                .overlay {
                    Text(name.first.map { String($0).uppercased() } ?? "")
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

#if os(macOS)
/// Sidebar rows only take a plain image, so channel avatars are downloaded once and drawn into small
/// circular images at Retina scale.
@MainActor @Observable
final class SidebarAvatars {
    static let shared = SidebarAvatars()
    private(set) var images: [String: NSImage] = [:]
    @ObservationIgnored private var requested: Set<String> = []

    func image(for url: String?) -> NSImage? {
        guard let url else { return nil }
        if let image = images[url] { return image }
        if requested.insert(url).inserted, let remote = AvatarView.normalized(url) {
            Task {
                guard let (data, _) = try? await URLSession.shared.data(from: remote), let source = NSImage(data: data) else { return }
                images[url] = Self.circular(source, side: 20)
            }
        }
        return nil
    }

    private static func circular(_ image: NSImage, side: CGFloat) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSBezierPath(ovalIn: rect).addClip()
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
    }
}
#endif
