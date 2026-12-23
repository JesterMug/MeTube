import Foundation

/// The next video's details, fetched near the end of the one playing so that it starts at once. On
/// Wi-Fi only, one at a time, and kept a few minutes (its stream links don't last).
@MainActor
final class NextVideo {
    static let shared = NextVideo()

    /// Whether a video KoTube's player can't have goes to YouTube's own (Apple TV has no web view for it).
    #if os(tvOS)
    static let embeds = false
    #else
    static let embeds = true
    #endif

    private var held: (id: String, details: VideoDetails, at: Date)?
    private var loading: (id: String, task: Task<Void, Never>)?

    func want(_ id: String) {
        guard held?.id != id, loading?.id != id, !Connection.shared.isMobile, !Connection.shared.isLowData,
              !ProcessInfo.processInfo.isLowPowerModeEnabled,
              // (Refused just now, it would only be refused again: it's asked for when it's opened.)
              !EngineRest.shared.isRefused() else { return }
        #if !os(tvOS)
        guard DownloadManager.shared.localPackage(for: id) == nil else { return }
        #endif
        loading?.task.cancel()
        loading = (id, Task {
            let details = try? await YouTubeEngine.shared.video(id, embeds: Self.embeds)
            guard !Task.isCancelled else { return }
            // (Without its full streams it isn't held: asked afresh when it's opened, it may have them.)
            if let details, details.playsInFull { held = (id, details, .now) }
            loading = nil
        })
    }

    func forget() {
        loading?.task.cancel()
        loading = nil
        held = nil
    }

    /// What was fetched for this video, if it's still good (once: a refused stream asks afresh).
    func take(_ id: String) async -> VideoDetails? {
        if let loading, loading.id == id { await loading.task.value }
        guard let held, held.id == id else { return nil }
        self.held = nil
        return Date.now.timeIntervalSince(held.at) < 300 ? held.details : nil
    }
}
