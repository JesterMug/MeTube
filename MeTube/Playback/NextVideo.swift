import Foundation

/// The next video's details, fetched near the end of the one playing so that it starts at once. On
/// Wi-Fi only, one at a time, and kept a few minutes (its stream links don't last).
@MainActor
final class NextVideo {
    static let shared = NextVideo()

    private var held: (id: String, details: VideoDetails, at: Date)?
    private var loading: (id: String, task: Task<Void, Never>)?

    func want(_ id: String) {
        guard held?.id != id, loading?.id != id, !Connection.shared.isMobile, !Connection.shared.isLowData,
              !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
        #if !os(tvOS)
        guard DownloadManager.shared.localPackage(for: id) == nil else { return }
        #endif
        loading?.task.cancel()
        loading = (id, Task {
            let details = try? await YouTubeEngine.shared.video(id)
            guard !Task.isCancelled else { return }
            if let details { held = (id, details, .now) }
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
