#if !os(tvOS)
import MediaAccessibility
import SwiftUI

/// How captions look: the style chosen in the device's own Subtitles & Captioning settings, where one
/// is chosen there, and KoTube's white on dark otherwise.
@MainActor @Observable
final class CaptionStyle {
    static let shared = CaptionStyle()

    private(set) var text = Color.white
    private(set) var background = Color.black.opacity(0.6)
    /// Times KoTube's own size.
    private(set) var scale: CGFloat = 1
    /// The words have an edge of their own: one is asked for, or there's little behind them.
    private(set) var isOutlined = false

    private init() {
        read()
        NotificationCenter.default.addObserver(forName: Notification.Name(kMACaptionAppearanceSettingsChangedNotification as String),
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { CaptionStyle.shared.read() }
        }
    }

    private func read() {
        // Each part counts where the person chose it, and the rest is up to the app. Chosen is what differs from
        // the system's own: "video override", which is on to begin with, only gives way to a video's own style,
        // and YouTube's captions have none.
        var behaviour = MACaptionAppearanceBehavior.useContentIfAvailable
        func value<T: Equatable>(_ read: (MACaptionAppearanceDomain, UnsafeMutablePointer<MACaptionAppearanceBehavior>) -> T) -> T? {
            let own = read(.default, &behaviour), theirs = read(.user, &behaviour)
            return behaviour == .useValue || theirs != own ? theirs : nil
        }
        let foreground = value { MACaptionAppearanceCopyForegroundColor($0, $1).takeRetainedValue() }
        // (Never so faint that there's nothing to read.)
        let foregroundOpacity = value { MACaptionAppearanceGetForegroundOpacity($0, $1) } ?? 1
        let textColor = (foreground.map { Color(cgColor: $0) } ?? .white).opacity(max(foregroundOpacity, 0.25))

        let behind = value { MACaptionAppearanceCopyBackgroundColor($0, $1).takeRetainedValue() }
        let backOpacity = value { MACaptionAppearanceGetBackgroundOpacity($0, $1) } ?? 0.6
        let backdrop = (behind.map { Color(cgColor: $0) } ?? .black).opacity(backOpacity)

        let times = min(max(value { MACaptionAppearanceGetRelativeCharacterSize($0, $1) } ?? 1, 0.5), 2)
        let edge = value { MACaptionAppearanceGetTextEdgeStyle($0, $1).rawValue }.flatMap(MACaptionAppearanceTextEdgeStyle.init(rawValue:))
        let outlined = backOpacity < 0.3 || (edge != nil && edge != MACaptionAppearanceTextEdgeStyle.none && edge != .undefined)

        if text != textColor { text = textColor }
        if background != backdrop { background = backdrop }
        if scale != times { scale = times }
        if isOutlined != outlined { isOutlined = outlined }
    }
}
#endif
