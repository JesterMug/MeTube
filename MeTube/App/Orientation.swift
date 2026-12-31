#if os(iOS)
import UIKit

/// iPhone orientation: the app is portrait, and the full-screen player turns it to
/// landscape (and back when it closes). iPad rotates freely.
@MainActor
enum Orientation {
    private(set) static var mask: UIInterfaceOrientationMask = defaultMask

    private static var defaultMask: UIInterfaceOrientationMask {
        UIDevice.current.userInterfaceIdiom == .pad ? .all : .portrait
    }

    /// Full screen on: landscape (upright for a vertical video, like a Short). Off: back to normal.
    static func setFullScreen(_ on: Bool, vertical: Bool = false) {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        mask = on ? (vertical ? .portrait : .landscape) : defaultMask
        // (On the main thread's next turn: the full-screen player asks as it goes away too, and turning the screen lays
        // everything out, which can't be done while SwiftUI is in the middle of closing something. See `TitleBarFix`.)
        Task { @MainActor in turn() }
    }

    /// Every controller in the chain re-reads what it supports, then the scene turns.
    private static func turn() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        for window in scene.windows {
            var controller = window.rootViewController
            while let current = controller {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = current.presentedViewController
            }
        }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}

final class OrientationDelegate: NSObject, UIApplicationDelegate {
    /// Downloads finished while MeTube wasn't running: hand the system's completion to the download manager.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                      completionHandler: @escaping () -> Void) {
        MainActor.assumeIsolated { DownloadManager.shared.backgroundCompletion = completionHandler }
    }

    /// SwiftUI makes the scenes; this only adds the delegate that hears about invitations to shared playlists.
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = InvitationSceneDelegate.self
        return configuration
    }

    /// iCloud saying a shared playlist changed: read again, here or in the background.
    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completionHandler: @escaping @Sendable (UIBackgroundFetchResult) -> Void) {
        if NowWatching.isAboutChanges(userInfo) {
            Task { @MainActor in completionHandler(await NowWatching.shared.refresh() ? .newData : .noData) }
            return
        }
        guard SharedPlaylists.isAboutChanges(userInfo) else {
            // The library's own syncing reads what it's told of by itself: said to bring something in.
            return completionHandler(NowWatching.isLibraryNotice(userInfo) ? .newData : .noData)
        }
        Task { @MainActor in
            await SharedPlaylists.shared.refresh(fresh: true)
            completionHandler(.newData)
        }
    }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        MainActor.assumeIsolated { Orientation.mask }
    }
}
#endif
